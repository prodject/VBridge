package com.prodject.vbridge.android

import android.app.NotificationManager
import android.content.Intent
import android.net.VpnService
import androidx.core.content.ContextCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Opt-in device integration: uses the user's selected client without exporting it. */
@RunWith(AndroidJUnit4::class)
class VpnNotificationDeviceTest {
    @Test fun reconnectAndDisconnectActionsControlTheRealTunnel() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("liveVpn") == "true")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        assertNull("VPN consent must already be granted", VpnService.prepare(context))
        val id = ClientStore.get(context).selectedId()
        assertTrue("Select a working client on the device first", id.isNotBlank())
        val manager = context.getSystemService(NotificationManager::class.java)
        fun awaitState(description: String, timeout: Long = 105_000, matches: () -> Boolean) {
            val deadline = android.os.SystemClock.elapsedRealtime() + timeout
            while (!matches()) {
                assertTrue(description, android.os.SystemClock.elapsedRealtime() < deadline)
                Thread.sleep(100)
            }
        }
        try {
            ContextCompat.startForegroundService(context, Intent(context, ConnectorVpnService::class.java)
                .setAction(ConnectorVpnService.CONNECT).putExtra(ConnectorVpnService.CLIENT_ID, id))
            awaitState("Initial VPN connection") { ConnectorState.state.value.phase == ConnectionPhase.CONNECTED }
            // Catch notifications or sessions disappearing after initial startup.
            repeat(10) {
                Thread.sleep(1000)
                assertEquals(ConnectionPhase.CONNECTED, ConnectorState.state.value.phase)
                assertTrue(manager.activeNotifications.any { it.id == 7 })
            }
            val first = ConnectorState.state.value.since
            awaitState("VPN notification") { manager.activeNotifications.any { it.id == 7 } }
            val notification = manager.activeNotifications.first { it.id == 7 }.notification
            assertTrue(notification.actions.any { it.title.toString() == appText(R.string.disconnect_action) })
            notification.actions.first { it.title.toString() == appText(R.string.reconnect_action) }.actionIntent.send()
            awaitState("A new VPN session after reconnect") {
                ConnectorState.state.value.let { it.phase == ConnectionPhase.CONNECTED && it.since > first && it.clientId == id }
            }
            manager.activeNotifications.first { it.id == 7 }.notification.actions
                .first { it.title.toString() == appText(R.string.disconnect_action) }.actionIntent.send()
            awaitState("Disconnected and notification removed", 15_000) {
                ConnectorState.state.value.phase == ConnectionPhase.IDLE && manager.activeNotifications.none { it.id == 7 }
            }
        } finally {
            context.startService(Intent(context, ConnectorVpnService::class.java).setAction(ConnectorVpnService.STOP))
        }
    }
}
