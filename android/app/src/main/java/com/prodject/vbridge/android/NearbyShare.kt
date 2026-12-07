package com.prodject.vbridge.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import com.prodject.vbridge.core.mobile.Mobile
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONArray
import org.json.JSONObject

internal data class ShareDevice(val name: String, val service: NsdServiceInfo)

internal data class ShareStatus(
    val id: String = "", val state: String = "idle", val peer: String = "",
    val code: String = "", val profile: String = "", val direction: String = "",
)

/** NSD runs only while the Activity is visible. The Go transport owns TLS and
 * two-sided code confirmation; account storage is never read by this class. */
internal class NearbyShare(context: Context) {
    private val context = context.applicationContext
    private val manager = this.context.getSystemService(NsdManager::class.java)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var polling: Job? = null
    private var generation = 0
    private var serviceName = ""
    private var registration: NsdManager.RegistrationListener? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private var multicast: WifiManager.MulticastLock? = null
    private var resolving = false
    private var resolveID = 0
    private val imported = mutableSetOf<String>()
    val devices = MutableStateFlow<List<ShareDevice>>(emptyList())
    val status = MutableStateFlow(ShareStatus())
    val message = MutableStateFlow("Откройте VBridge на другом устройстве в той же Wi-Fi-сети.")
    var importProfile: ((String) -> Unit)? = null

    private fun control(command: String, values: JSONObject = JSONObject()): JSONObject {
        val result = JSONObject(Mobile.shareControl(values.put("command", command).toString()))
        check(!result.has("error")) { "Не удалось выполнить VBridge Share" }
        return result
    }

    fun start() {
        if (polling != null) return
        val token = ++generation
        runCatching {
            val description = control("start", JSONObject().put("name", "Android ${Build.MODEL}"))
            serviceName = description.getString("service_name")
            val wifi = context.getSystemService(WifiManager::class.java)
            multicast = wifi?.createMulticastLock("VBridgeShare")?.apply { setReferenceCounted(false); acquire() }
            val listener = object : NsdManager.RegistrationListener {
                override fun onServiceRegistered(info: NsdServiceInfo) { val owner = this; scope.launch {
                    if (generation == token) serviceName = info.serviceName
                    else runCatching { manager.unregisterService(owner) }
                } }
                override fun onRegistrationFailed(info: NsdServiceInfo, error: Int) { scope.launch {
                    if (generation == token) message.value = "Устройство не удалось объявить в локальной сети."
                } }
                override fun onServiceUnregistered(info: NsdServiceInfo) { }
                override fun onUnregistrationFailed(info: NsdServiceInfo, error: Int) { }
            }
            registration = listener
            manager.registerService(NsdServiceInfo().apply {
                serviceName = this@NearbyShare.serviceName
                serviceType = TYPE
                port = description.getInt("port")
            }, NsdManager.PROTOCOL_DNS_SD, listener)
            val browser = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(type: String) { }
                override fun onDiscoveryStopped(type: String) { }
                override fun onStartDiscoveryFailed(type: String, error: Int) { scope.launch {
                    if (generation == token) message.value = "Поиск недоступен. Проверьте Wi-Fi и разрешения локальной сети."
                } }
                override fun onStopDiscoveryFailed(type: String, error: Int) { }
                override fun onServiceFound(info: NsdServiceInfo) { scope.launch {
                    if (generation == token && info.serviceName != serviceName && devices.value.size < 64 &&
                        devices.value.none { it.name == info.serviceName }) {
                        devices.value = devices.value + ShareDevice(info.serviceName, info)
                    }
                } }
                override fun onServiceLost(info: NsdServiceInfo) { scope.launch {
                    if (generation == token) devices.value = devices.value.filterNot { it.name == info.serviceName }
                } }
            }
            discovery = browser
            manager.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, browser)
            polling = scope.launch {
                while (isActive && token == generation) {
                    runCatching { poll() }
                    delay(400)
                }
            }
        }.onFailure { stop(); message.value = "VBridge Share недоступен. Проверьте локальную сеть." }
    }

    fun stop() {
        generation++
        resolveID++
        polling?.cancel(); polling = null
        discovery?.let { runCatching { manager.stopServiceDiscovery(it) } }; discovery = null
        registration?.let { runCatching { manager.unregisterService(it) } }; registration = null
        multicast?.let { if (it.isHeld) runCatching { it.release() } }; multicast = null
        runCatching { control("stop") }
        devices.value = emptyList(); status.value = ShareStatus(); resolving = false; imported.clear()
    }

    fun close() { stop(); scope.cancel() }

    private suspend fun poll() {
        val raw = control("status")
        val next = ShareStatus(raw.optString("id"), raw.optString("state"), raw.optString("peer"),
            raw.optString("code"), raw.optString("profile_name"), raw.optString("direction"))
        status.value = next
        if (next.state == "done") message.value = if (next.direction == "receive") "SRTP-профиль сохранён." else "SRTP-профиль передан."
        if (next.state == "error") message.value = "Передача не завершена. Проверьте Wi-Fi и повторите попытку."
        if (next.state == "received" && imported.add(next.id)) {
            val payload = raw.getString("payload")
            val saved = runCatching {
                val config = withContext(Dispatchers.IO) {
                    val config = Mobile.importProfile(payload)
                    check(JSONObject(config).optString("mode") == "srtp")
                    config
                }
                checkNotNull(importProfile).invoke(config)
            }.isSuccess
            control("complete", JSONObject().put("id", next.id).put("accepted", saved))
        }
    }

    @Suppress("DEPRECATION")
    fun send(profile: ClientProfile, device: ShareDevice) {
        if (resolving || status.value.id.isNotBlank()) return
        val token = generation
        val operation = ++resolveID
        val original = JSONObject(profile.config)
        if (original.optString("mode") != "srtp") return
        // Whitelist portable fields: never serialize the vault, cookies or tokens.
        val payload = JSONObject().put("mode", "srtp").put("name", profile.name)
            .put("host", profile.host).put("port", profile.port).put("workers", profile.workers)
            .put("wgQuickConfig", original.optString("wgQuickConfig"))
            .put("useUDP", original.optBoolean("useUDP", false)).put("useDION", profile.usesDION)
            .put("hashes", if (profile.usesDION) JSONArray() else original.optJSONArray("hashes") ?: JSONArray()).toString()
        resolving = true
        message.value = "Подключаемся к ${device.name}…"
        manager.resolveService(device.service, object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, error: Int) { scope.launch {
                if (token == generation && operation == resolveID) { resolving = false; message.value = "Устройство недоступно. Повторите поиск." }
            } }
            override fun onServiceResolved(info: NsdServiceInfo) { scope.launch {
                if (token != generation || operation != resolveID) return@launch
                resolving = false
                runCatching {
                    val host = checkNotNull(info.host).hostAddress ?: error("Missing address")
                    val address = if (host.contains(':')) "[$host]:${info.port}" else "$host:${info.port}"
                    control("send", JSONObject().put("address", address).put("profile", payload))
                }.onFailure { message.value = "Не удалось подключиться к устройству. Проверьте локальную сеть." }
            } }
        })
    }

    fun confirm(accepted: Boolean) {
        val value = status.value
        runCatching { control("confirm", JSONObject().put("id", value.id).put("code", value.code).put("accepted", accepted)) }
        message.value = if (accepted) "Ожидаем подтверждения на другом устройстве…" else "Передача отменена."
    }
    fun clear() {
        resolveID++; resolving = false
        val id = status.value.id
        runCatching { control("clear", JSONObject().put("id", id)) }
        status.value = ShareStatus(); imported.remove(id)
    }
    companion object { const val TYPE = "_vbridge-share._tcp." }
}
