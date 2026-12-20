package com.prodject.vbridge.android

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal data class ClientProfile(val id: String, val config: String) {
    private val json get() = JSONObject(config)
    val subscriptionId get() = json.optString("subId").takeIf { it.isNotBlank() }
    val subscriptionName get() = json.optString("subName")
    val name get() = json.optString("name", appText(R.string.client_default_name))
    val host get() = json.optString("host")
    val port get() = json.optInt("port")
    val mode get() = json.optString("mode", "csqtt").uppercase()
    val usesDION get() = json.optBoolean("useDION")
    val workers get() = json.optInt("workers", 20)
    val endpoint get() = if (host.contains(':')) "[$host]:$port" else "$host:$port"
    fun withId() = JSONObject(config).put("id", id)
}

/** Profile secrets, VK cookies and DION account tokens are encrypted with an
 * Android Keystore key. Nothing is written to external storage or backup. */
internal class ClientStore private constructor(context: Context) {
    companion object {
        @Volatile private var instance: ClientStore? = null
        fun get(context: Context): ClientStore = instance ?: synchronized(this) {
            instance ?: ClientStore(context.applicationContext).also { instance = it }
        }
    }
    private val preferences = context.getSharedPreferences("connector-private", Context.MODE_PRIVATE)
    private val alias = "vbridge.connector.profiles.v1"
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }
    @Synchronized private fun read(): JSONObject {
        val encoded = preferences.getString("vault", null) ?: return JSONObject()
        val blob = Base64.decode(encoded, Base64.NO_WRAP)
        require(blob.size >= 28) { appText(R.string.vault_corrupted) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, blob.copyOfRange(0, 12)))
        return JSONObject(String(cipher.doFinal(blob.copyOfRange(12, blob.size)), Charsets.UTF_8))
    }
    @Synchronized private fun write(value: JSONObject) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val data = cipher.iv + cipher.doFinal(value.toString().toByteArray(Charsets.UTF_8))
        check(preferences.edit().putString("vault", Base64.encodeToString(data, Base64.NO_WRAP)).commit()) { appText(R.string.client_save_failed) }
    }
    @Synchronized fun profiles(): List<ClientProfile> {
        val array = read().optJSONArray("clients") ?: return emptyList()
        return (0 until array.length()).map { val value = array.getJSONObject(it); ClientProfile(value.getString("id"), value.apply { remove("id"); remove("cookie") }.toString()) }
    }
    @Synchronized fun save(config: String, id: String = UUID.randomUUID().toString()): String {
        val vault = read()
        val previous = profiles().firstOrNull { it.id == id }
        val updated = JSONObject(config)
        if (previous?.subscriptionId != null) {
            val old = JSONObject(previous.config)
            for (field in listOf("subId", "subEntryId", "subName")) updated.put(field, old.optString(field))
        } else { updated.remove("subId"); updated.remove("subEntryId"); updated.remove("subName") }
        val clients = profiles().filterNot { it.id == id } + ClientProfile(id, updated.toString())
        vault.put("clients", JSONArray().apply { clients.forEach { put(it.withId()) } })
        vault.put("selected", id); write(vault); return id
    }
    @Synchronized fun delete(id: String) {
        val vault = read()
        val previous = profiles().firstOrNull { it.id == id }
        previous?.subscriptionId?.let { subId ->
            (vault.optJSONArray("subscriptions") ?: JSONArray()).objects().firstOrNull { it.optString("id") == subId }?.remove("etag")
        }
        val remaining = profiles().filterNot { it.id == id }
        vault.put("clients", JSONArray().apply { remaining.forEach { put(it.withId()) } })
        if (vault.optString("selected") == id) vault.put("selected", remaining.firstOrNull()?.id ?: "")
        write(vault)
    }
    @Synchronized fun subscriptions(): List<ClientSubscriptionRecord> = SubscriptionState.records(read())
    @Synchronized fun automaticSubscriptions(): Set<String> {
        val ids = read().optJSONArray("automaticSubscriptions") ?: return emptySet()
        return (0 until ids.length()).map { ids.getString(it) }.toSet()
    }
    @Synchronized fun isAutomatic(id: String): Boolean = id in automaticSubscriptions()
    @Synchronized fun setAutomatic(id: String, enabled: Boolean) {
        val vault = read()
        val ids = automaticSubscriptions().toMutableSet()
        if (enabled) ids.add(id) else ids.remove(id)
        write(vault.put("automaticSubscriptions", JSONArray(ids.sorted())))
    }
    @Synchronized fun applySubscription(result: JSONObject, imported: JSONObject?, expectedId: String? = null) {
        write(SubscriptionState.apply(read(), result, imported, expectedId))
    }
    @Synchronized fun removeSubscription(id: String) { write(SubscriptionState.remove(read(), id)) }
    @Synchronized fun selectedId(): String = read().optString("selected")
    @Synchronized fun select(id: String) { write(read().put("selected", id)) }
    @Synchronized fun selectManual(id: String) {
        val profile = profiles().firstOrNull { it.id == id } ?: error(appText(R.string.vpn_select_client))
        val vault = read().put("selected", id)
        vault.put("automaticSubscriptions", JSONArray(automaticSubscriptions().filterNot { it == profile.subscriptionId }))
        write(vault)
    }
    @Synchronized fun cookie(): String = read().optString("vkCookie")
    @Synchronized fun setCookie(value: String) { write(read().put("vkCookie", value)) }
    @Synchronized fun dion(): String = read().optString("dionAuthorization")
    @Synchronized fun setDion(value: String) { write(read().put("dionAuthorization", value)) }
    @Synchronized fun renewDion(value: String): Boolean = runCatching {
        val vault = read()
        val current = vault.optString("dionAuthorization")
        if (current.isBlank() || JSONObject(current).getString("authorization_id") != JSONObject(value).getString("authorization_id")) false
        else { write(vault.put("dionAuthorization", value)); true }
    }.getOrDefault(false)
    fun theme(): String = preferences.getString("theme", "system") ?: "system"
    fun setTheme(value: String) { preferences.edit().putString("theme", value).apply() }
}

internal enum class ConnectionPhase { IDLE, CONNECTING, CONNECTED, FAILED }
internal data class VpnState(
    val phase: ConnectionPhase = ConnectionPhase.IDLE, val clientId: String? = null,
    val message: String = appText(R.string.ready_to_connect), val up: Long = 0, val down: Long = 0,
    val workers: Int = 0, val target: Int = 0, val since: Long = 0,
)
internal data class LogEntry(val time: Long, val message: String)
internal object ConnectorState {
    val state = MutableStateFlow(VpnState())
    private val entries = MutableStateFlow<List<LogEntry>>(emptyList())
    val logs = entries.asStateFlow()
    @Synchronized fun log(message: String) { entries.value = (entries.value + LogEntry(System.currentTimeMillis(), message.take(4000))).takeLast(2000) }
    fun clearLogs() { entries.value = emptyList() }
}
