package com.prodject.vbridge.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.text.format.Formatter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import androidx.core.app.NotificationCompat
import com.prodject.vbridge.core.mobile.AuthorizationStore
import com.prodject.vbridge.core.mobile.Mobile
import com.prodject.vbridge.core.mobile.Observer
import com.prodject.vbridge.core.mobile.Session
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicLong

class ConnectorVpnService : VpnService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val commands = Mutex()
    private val generation = AtomicLong()
    private var connection: Job? = null
    private val notifications get() = getSystemService(NotificationManager::class.java)

    private val notificationLogo by lazy { Bitmap.createScaledBitmap(BitmapFactory.decodeResource(resources, R.drawable.vbridge_logo), 128, 128, true) }

    override fun onCreate() {
        super.onCreate()
        notifications.createNotificationChannel(NotificationChannel(CHANNEL, appText(R.string.vpn_channel), NotificationManager.IMPORTANCE_LOW))
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val request = generation.incrementAndGet()
        connection?.cancel()
        if (intent?.action == STOP || intent == null) {
            scope.launch { commands.withLock { finish(request, startId) } }
            return START_NOT_STICKY
        }
        val id = intent.getStringExtra(CLIENT_ID)
        if (intent.action == RECONNECT) ConnectorState.log(appText(R.string.vpn_reconnecting))
        foreground(appText(R.string.vpn_preparing), id)
        connection = scope.launch { commands.withLock { connect(id, request, startId) } }
        return START_NOT_STICKY
    }
    private suspend fun connect(id: String?, request: Long, startId: Int) {
        var native: Session? = null
        var tun: ParcelFileDescriptor? = null
        var callback: ConnectivityManager.NetworkCallback? = null
        var pathJob: Job? = null
        val connectivity = getSystemService(ConnectivityManager::class.java)
        fun publish(state: VpnState) { if (generation.get() == request) ConnectorState.state.value = state }
        try {
            currentCoroutineContext().ensureActive()
            val store = ClientStore.get(this)
            val requestedProfile = store.profiles().firstOrNull { it.id == id } ?: error(appText(R.string.vpn_select_client))
            val choosing = requestedProfile.subscriptionId?.let { store.isAutomatic(it) } == true
            publish(VpnState(ConnectionPhase.CONNECTING, id, appText(if (choosing) R.string.multilink_selecting else R.string.vpn_getting_access), target = requestedProfile.workers))
            val resolvedId = MultiLinkSelection().resolve(requestedProfile, store)
            currentCoroutineContext().ensureActive()
            val profile = store.profiles().firstOrNull { it.id == resolvedId } ?: error(appText(R.string.vpn_select_client))
            publish(VpnState(ConnectionPhase.CONNECTING, profile.id, appText(R.string.vpn_getting_access), target = profile.workers))
            if (profile.usesDION) {
                check(store.dion().isNotBlank()) { appText(R.string.vpn_dion_sign_in) }
                Mobile.setDIONAuthorization(store.dion(), object : AuthorizationStore {
                    override fun saveDION(record: String?): Boolean = record != null && store.renewDion(record)
                })
            }
            val config = JSONObject(profile.config).put("cookie", store.cookie()).toString()
            ConnectorState.log(appText(R.string.vpn_connect_log, profile.name, profile.mode))
            foreground(appText(R.string.vpn_connect_profile, profile.name), profile.id)
            // Assignment is synchronous, so cancellation cannot orphan a native session.
            native = Mobile.newSession(config, object : Observer {
                override fun protect(fd: Long): Boolean = this@ConnectorVpnService.protect(fd.toInt())
                override fun onLog(message: String?) { if (generation.get() == request && !message.isNullOrBlank()) ConnectorState.log(message) }
            })
            var provision = ""
            withTimeout(95_000) {
                while (provision.isEmpty()) {
                    currentCoroutineContext().ensureActive()
                    native.error().takeIf { it.isNotBlank() }?.let { error(it) }
                    provision = native.provision()
                    if (provision.isEmpty()) delay(150)
                }
            }
            currentCoroutineContext().ensureActive()
            val settings = JSONObject(provision)
            val address = settings.getString("address").split('/')
            val builder = Builder().setSession("VBridge · ${profile.name}").setMtu(settings.optInt("mtu", 1400))
                .addAddress(address[0], address.getOrNull(1)?.toIntOrNull() ?: 32)
                .addRoute("0.0.0.0", 0)
                // Capture IPv6 too: an IPv4-only server must not leak it outside VPN.
                .addAddress("fd66:67::2", 128).addRoute("::", 0)
                // Every socket of the transport, VK bootstrap and native DNS must
                // remain outside its own tunnel, including sockets opened by Go.
                .addDisallowedApplication(packageName)
                .setBlocking(false)
            val dns = settings.optString("dns").split(',').map { it.trim() }.filter { it.isNotBlank() && !it.contains(':') }
            (dns.ifEmpty { listOf("1.1.1.1", "1.0.0.1") }).forEach { builder.addDnsServer(it) }
            builder.setConfigureIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            tun = builder.establish() ?: error(appText(R.string.vpn_interface_failed))
            native.attach(tun.fd.toLong())
            val started = System.currentTimeMillis()
            publish(VpnState(ConnectionPhase.CONNECTED, profile.id, appText(R.string.vpn_secure), target = profile.workers, since = started))
            foreground(appText(R.string.vpn_connected_profile, profile.name), profile.id, started)
            ConnectorState.log(appText(R.string.vpn_connected))
            val session = native
            callback = object : ConnectivityManager.NetworkCallback() {
                private var initial = true
                private fun changed() {
                    if (initial) { initial = false; return }
                    pathJob?.cancel()
                    pathJob = scope.launch { delay(1000); if (generation.get() == request) { session.pathChanged(); ConnectorState.log(appText(R.string.vpn_network_changed)) } }
                }
                override fun onAvailable(network: Network) = changed()
                override fun onLost(network: Network) = changed()
            }
            connectivity.registerNetworkCallback(NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build(), callback)
            var notificationTick = 0
            var lastCallUrl = ""
            while (true) {
                currentCoroutineContext().ensureActive()
                native.error().takeIf { it.isNotBlank() }?.let { error(it) }
                val stats = JSONObject(native.stats())
                val callUrl = stats.optString("call_url")
                if (callUrl.startsWith("https://dion.vc/event/") && callUrl != lastCallUrl) {
                    lastCallUrl = callUrl
                    ConnectorState.log("Using DION Call, URL Call: $callUrl")
                }
                publish(VpnState(ConnectionPhase.CONNECTED, profile.id, appText(R.string.vpn_secure), stats.optLong("up"), stats.optLong("down"),
                    stats.optInt("workers"), stats.optInt("target"), started))
                if (++notificationTick % 5 == 0 && generation.get() == request) {
                    val traffic = "↓ ${Formatter.formatShortFileSize(this, stats.optLong("down"))}  ·  ↑ ${Formatter.formatShortFileSize(this, stats.optLong("up"))}"
                    foreground(appText(R.string.vpn_connected_profile, profile.name), profile.id, started, traffic, updateOnly = true)
                }
                delay(1000)
            }
        } catch (_: TimeoutCancellationException) {
            publish(VpnState(ConnectionPhase.FAILED, id, appText(R.string.vpn_server_timeout)))
            ConnectorState.log(appText(R.string.vpn_server_timeout))
        } catch (_: CancellationException) {
            if (generation.get() == request) ConnectorState.log(appText(R.string.vpn_stopped))
        } catch (e: Exception) {
            val message = if (e is TimeoutCancellationException) appText(R.string.vpn_server_timeout) else coreMessage(e.message ?: appText(R.string.connection_failed)).take(500)
            publish(VpnState(ConnectionPhase.FAILED, id, message))
            ConnectorState.log(message)
        } finally {
            withContext(NonCancellable) {
                pathJob?.cancel()
                callback?.let { runCatching { connectivity.unregisterNetworkCallback(it) } }
                runCatching { native?.stop() }
                runCatching { tun?.close() }
                if (generation.get() == request) {
                    if (ConnectorState.state.value.phase != ConnectionPhase.FAILED) publish(VpnState())
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelfResult(startId)
                }
            }
        }
    }
    private fun finish(request: Long, startId: Int) {
        if (generation.get() != request) return
        ConnectorState.state.value = VpnState()
        ConnectorState.log(appText(R.string.vpn_disconnected))
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelfResult(startId)
    }
    private fun foreground(message: String, clientId: String?, started: Long? = null, traffic: String? = null, updateOnly: Boolean = false) {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 1, Intent(this, ConnectorVpnService::class.java).setAction(STOP), PendingIntent.FLAG_IMMUTABLE)
        // Reconnect goes through the same cancellation + mutex path as Connect,
        // so the old Go session/TUN is closed before the new one is created.
        val reconnect = PendingIntent.getForegroundService(this, 2,
            Intent(this, ConnectorVpnService::class.java).setAction(RECONNECT).putExtra(CLIENT_ID, clientId),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val details = listOfNotNull(message, traffic).joinToString("\n")
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_notification)
            .setLargeIcon(notificationLogo).setColor(Color.rgb(121, 80, 200))
            .setContentTitle(if (started == null) appText(R.string.vpn_notification_connecting) else appText(R.string.vpn_notification_connected))
            .setContentText(message).setStyle(NotificationCompat.BigTextStyle().bigText(details))
            .setSubText(traffic ?: "VBridge").setContentIntent(open).setOngoing(true)
            .setWhen(started ?: 0).setShowWhen(started != null).setUsesChronometer(started != null)
            .setOnlyAlertOnce(true).setSilent(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(0, appText(R.string.disconnect_action), stop).addAction(0, appText(R.string.reconnect_action), reconnect)
            .setCategory(NotificationCompat.CATEGORY_SERVICE).build()
        if (updateOnly) notifications.notify(NOTIFICATION, notification)
        else if (Build.VERSION.SDK_INT >= 34) startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(NOTIFICATION, notification)
    }
    override fun onRevoke() {
        onStartCommand(Intent(this, ConnectorVpnService::class.java).setAction(STOP), 0, 0)
        super.onRevoke()
    }
    override fun onDestroy() { connection?.cancel(); scope.cancel(); super.onDestroy() }
    companion object {
        const val CONNECT = "com.prodject.vbridge.CONNECT"
        const val RECONNECT = "com.prodject.vbridge.RECONNECT"
        const val STOP = "com.prodject.vbridge.STOP"
        const val CLIENT_ID = "client_id"
        private const val CHANNEL = "vbridge_vpn"
        private const val NOTIFICATION = 7
    }
}
