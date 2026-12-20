package com.prodject.vbridge.android

import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@Composable internal fun HomeScreen(state: VpnState, profile: ClientProfile?, onConnect: () -> Unit, onClients: () -> Unit, onAdd: () -> Unit,
    multiLink: @Composable () -> Unit = {}) {
    val colors = MaterialTheme.colorScheme
    val display = LocalConnectorDisplay.current
    val large = display.largePortrait
    val connected = state.phase == ConnectionPhase.CONNECTED
    val connecting = state.phase == ConnectionPhase.CONNECTING
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(connected) { while (connected) { now = System.currentTimeMillis(); delay(1000) } }
    val scroll = rememberScrollState()
    LaunchedEffect(connected) { scroll.scrollTo(0) }
    Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(horizontal = display.horizontalPadding).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(if (large) 24.dp else 16.dp)) {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(32.dp)).background(Brush.verticalGradient(
            if (connected) listOf(Color(0xFF49366C), Color(0xFF2C223F)) else listOf(Color(0xFF393055), Color(0xFF241C36))))
            .padding(if (large) 32.dp else 20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                Box(Modifier.size(7.dp).clip(CircleShape).background(if (connected) Color(0xFFC8B2FF) else Color(0xFFBFB2D4)))
                Text(if (connected) appText(R.string.status_secure) else if (connecting) appText(R.string.status_connecting) else appText(R.string.status_ready), fontSize = if (large) 13.sp else 10.sp, letterSpacing = 1.2.sp, color = Color(0xFFDCCFF0))
            }
            Spacer(Modifier.height(16.dp))
            val pulseScale = if (connecting) {
                val pulse = rememberInfiniteTransition(label = "connection")
                val size by pulse.animateFloat(0.94f, 1.04f, infiniteRepeatable(tween(1100), RepeatMode.Reverse), label = "pulse")
                size
            } else 1f
            Box(Modifier.size(if (large) 176.dp else 120.dp), contentAlignment = Alignment.Center) {
                Box(Modifier.size(if (large) 168.dp else 116.dp).scale(pulseScale).border(1.dp, Color(0xFF776B93), CircleShape))
                Box(Modifier.size(if (large) 144.dp else 100.dp).border(1.dp, Color(0xFF776B93), CircleShape))
                FilledIconButton(onClick = onConnect, modifier = Modifier.size(if (large) 120.dp else 84.dp), shape = CircleShape,
                    colors = IconButtonDefaults.filledIconButtonColors(containerColor = if (connected) Color(0xFFC7AEFF) else Color(0xFFE4D5FF), contentColor = Color(0xFF432C70))) {
                    if (connecting) CircularProgressIndicator(color = Color(0xFF432C70), modifier = Modifier.size(42.dp), strokeWidth = 3.dp)
                    else Icon(Icons.Rounded.PowerSettingsNew, if (connected) appText(R.string.vpn_disconnect) else if (profile == null) appText(R.string.client_add) else appText(R.string.vpn_connect), Modifier.size(if (large) 64.dp else 48.dp))
                }
            }
            Spacer(Modifier.height(12.dp))
            Text(if (connected) appText(R.string.connected) else if (connecting) state.message else appText(R.string.connect_action), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = if (large) 24.sp else 18.sp)
            Text(if (connecting) appText(R.string.connection_cancel_hint) else if (connected) duration(now - state.since) else appText(R.string.secure_tunnel_hint), color = Color(0xFFC6B6DD), fontSize = if (large) 16.sp else 12.sp, modifier = Modifier.padding(top = 7.dp))
        }
        if (state.phase == ConnectionPhase.FAILED) Card(colors = CardDefaults.cardColors(containerColor = colors.errorContainer), shape = RoundedCornerShape(20.dp)) {
            Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(Icons.Rounded.Info, null, tint = colors.onErrorContainer)
                Column { Text(appText(R.string.connection_failed), fontWeight = FontWeight.SemiBold, color = colors.onErrorContainer); Text(state.message, fontSize = 13.sp, color = colors.onErrorContainer, modifier = Modifier.padding(top = 4.dp)) }
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(appText(R.string.active_client), Modifier.weight(1f), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            TextButton(onClick = onClients) { Text(if (profile == null) appText(R.string.add_action) else appText(R.string.select_action), fontSize = 12.sp) }
        }
        Surface(onClick = onClients, shape = RoundedCornerShape(22.dp), color = colors.surface) {
            Row(Modifier.fillMaxWidth().padding(if (large) 24.dp else 18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                Box(Modifier.size(48.dp).clip(RoundedCornerShape(16.dp)).background(colors.secondaryContainer), contentAlignment = Alignment.Center) { Icon(Icons.Rounded.Dns, null, tint = colors.onSecondaryContainer) }
                Column(Modifier.weight(1f)) {
                    Text(profile?.name ?: appText(R.string.client_add_first), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(profile?.endpoint ?: appText(R.string.client_import_methods), fontSize = 12.sp, color = colors.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 3.dp))
                }
                Icon(Icons.Rounded.ChevronRight, null, tint = colors.onSurfaceVariant)
            }
        }
        multiLink()
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            StatCard(appText(R.string.traffic_downloaded), if (connected) bytes(state.down) else "—", Icons.Rounded.SouthWest, Modifier.weight(1f))
            StatCard(appText(R.string.traffic_uploaded), if (connected) bytes(state.up) else "—", Icons.Rounded.NorthEast, Modifier.weight(1f))
        }
        if (connected) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
            Icon(Icons.Rounded.Hub, null, Modifier.size(14.dp), tint = colors.primary)
            Text(appText(R.string.workers_active, state.workers, state.target), fontSize = 12.sp, color = colors.onSurfaceVariant)
        } else Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Rounded.Lock, null, Modifier.size(14.dp), tint = colors.onSurfaceVariant)
            Text(appText(R.string.clients_private), fontSize = 11.sp, color = colors.onSurfaceVariant)
        }
    }
}

@Composable private fun StatCard(label: String, value: String, icon: ImageVector, modifier: Modifier) {
    val large = LocalConnectorDisplay.current.largePortrait
    Surface(modifier, shape = RoundedCornerShape(22.dp), color = MaterialTheme.colorScheme.surface) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) { Icon(icon, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.primary); Spacer(Modifier.width(6.dp)); Text(label, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            Text(value, fontSize = if (large) 30.sp else 23.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.5).sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}
@Composable internal fun ImportOption(label: String, icon: ImageVector, modifier: Modifier, onClick: () -> Unit) {
    Surface(onClick = onClick, modifier = modifier, shape = RoundedCornerShape(18.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.padding(vertical = 19.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(icon, label, tint = MaterialTheme.colorScheme.primary); Text(label, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        }
    }
}
@Composable internal fun ClientsScreen(profiles: List<ClientProfile>, selected: String, state: VpnState, onSelect: (String) -> Unit, onAdd: () -> Unit,
    onEdit: (ClientProfile) -> Unit, onDelete: (ClientProfile) -> Unit, onExport: (ClientProfile) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val display = LocalConnectorDisplay.current
    Column(Modifier.fillMaxSize().padding(horizontal = display.horizontalPadding)) {
        Row(Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 20.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) { Text(appText(R.string.clients_tab), fontSize = 28.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.7).sp); Text(appText(R.string.clients_subtitle), fontSize = 13.sp, color = colors.onSurfaceVariant, modifier = Modifier.padding(top = 5.dp)) }
            FilledIconButton(onClick = onAdd, modifier = Modifier.size(if (display.largePortrait) 56.dp else 48.dp)) { Icon(Icons.Rounded.Add, appText(R.string.client_add)) }
        }
        if (profiles.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Box(Modifier.size(92.dp).clip(RoundedCornerShape(28.dp)).background(colors.secondaryContainer), contentAlignment = Alignment.Center) { Icon(Icons.Rounded.QrCode2, null, Modifier.size(44.dp), tint = colors.primary) }
                Text(appText(R.string.clients_empty), fontWeight = FontWeight.SemiBold, fontSize = 20.sp)
                Text(appText(R.string.clients_empty_hint), color = colors.onSurfaceVariant, fontSize = 13.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                Button(onClick = onAdd) { Icon(Icons.Rounded.Add, null, Modifier.size(18.dp)); Text(appText(R.string.client_add_spaced)) }
            }
        } else LazyColumn(verticalArrangement = Arrangement.spacedBy(12.dp), contentPadding = PaddingValues(bottom = 24.dp)) {
            items(profiles, key = { it.id }) { p ->
                var menu by remember { mutableStateOf(false) }
                val active = p.id == state.clientId && state.phase == ConnectionPhase.CONNECTED
                Surface(onClick = { onSelect(p.id) }, shape = RoundedCornerShape(22.dp), color = colors.surface,
                    border = if (p.id == selected) BorderStroke(1.5.dp, colors.primary.copy(alpha = 0.6f)) else null) {
                    Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Box(Modifier.size(46.dp).clip(RoundedCornerShape(15.dp)).background(colors.secondaryContainer), contentAlignment = Alignment.Center) { Icon(if (active) Icons.Rounded.VerifiedUser else Icons.Rounded.Dns, null, tint = colors.primary) }
                        Column(Modifier.weight(1f)) {
                            Text(p.name, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (p.subscriptionId != null) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                Icon(Icons.Rounded.Link, null, Modifier.size(11.dp), tint = colors.primary)
                                Text(p.subscriptionName.ifBlank { appText(R.string.multilinks_title) }, fontSize = 10.sp, color = colors.primary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                            Text(p.endpoint, fontSize = 11.sp, color = colors.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(if (active) appText(R.string.client_connected_mode, p.mode) else appText(R.string.client_mode_workers, p.mode, p.workers), fontSize = 10.sp, color = colors.primary, modifier = Modifier.padding(top = 5.dp))
                        }
                        Box {
                            IconButton(onClick = { menu = true }) { Icon(Icons.Rounded.MoreVert, appText(R.string.client_actions, p.name)) }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                DropdownMenuItem(text = { Text(appText(if (p.subscriptionId != null) R.string.multilink_manage else R.string.edit_action)) }, onClick = { menu = false; onEdit(p) }, leadingIcon = { Icon(Icons.Rounded.Edit, null) })
                                DropdownMenuItem(text = { Text(appText(R.string.export_json)) }, onClick = { menu = false; onExport(p) }, leadingIcon = { Icon(Icons.Rounded.IosShare, null) })
                                DropdownMenuItem(text = { Text(appText(if (p.subscriptionId != null) R.string.multilink_remove else R.string.delete_action)) }, onClick = { menu = false; onDelete(p) }, leadingIcon = { Icon(Icons.Rounded.DeleteOutline, null) })
                            }
                        }
                    }
                }
            }
        }
    }
}
@Composable internal fun LogsScreen(logs: List<LogEntry>, onClear: () -> Unit, onExport: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val uriHandler = LocalUriHandler.current
    val display = LocalConnectorDisplay.current
    Column(Modifier.fillMaxSize().padding(horizontal = display.horizontalPadding)) {
        Row(Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) { Text(appText(R.string.logs_title), fontSize = 26.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.7).sp); Text(appText(R.string.logs_subtitle), fontSize = 12.sp, color = colors.onSurfaceVariant, modifier = Modifier.padding(top = 6.dp)) }
            IconButton(onClick = onExport, enabled = logs.isNotEmpty()) { Icon(Icons.Rounded.IosShare, appText(R.string.logs_export)) }
            IconButton(onClick = onClear) { Icon(Icons.Rounded.DeleteSweep, appText(R.string.logs_clear)) }
        }
        if (logs.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Icon(Icons.AutoMirrored.Rounded.Notes, null, Modifier.size(42.dp), tint = colors.primary)
                Text(appText(R.string.logs_empty), fontSize = 19.sp, fontWeight = FontWeight.SemiBold)
                Text(appText(R.string.logs_empty_hint), fontSize = 12.sp, color = colors.onSurfaceVariant)
            }
        } else LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(bottom = 24.dp)) {
            items(logs.reversed()) { entry -> Surface(shape = RoundedCornerShape(16.dp), color = colors.surface) {
                Column(Modifier.fillMaxWidth().padding(14.dp)) {
                    Text(SimpleDateFormat("HH:mm:ss", Locale.ROOT).format(Date(entry.time)), fontSize = 10.sp, color = colors.primary, fontWeight = FontWeight.Medium)
                    SelectionContainer { Text(entry.message, fontSize = 12.sp, lineHeight = 18.sp, modifier = Modifier.padding(top = 5.dp)) }
                    Regex("https://dion\\.vc/event/[A-Za-z0-9._~%=-]+").find(entry.message)?.value?.let { call ->
                        TextButton(onClick = { runCatching { uriHandler.openUri(call) } }) { Text(appText(R.string.dion_open_call)) }
                    }
                }
            } }
        }
    }
}
internal fun bytes(count: Long): String = when { count < 1024 -> appText(R.string.bytes_value, count); count < 1024 * 1024 -> appText(R.string.kilobytes_value).format(count / 1024.0); count < 1024 * 1024 * 1024 -> appText(R.string.megabytes_value).format(count / 1048576.0); else -> appText(R.string.gigabytes_value).format(count / 1073741824.0) }
internal fun duration(ms: Long): String { val seconds = (ms.coerceAtLeast(0) / 1000); return "%02d:%02d:%02d".format(seconds / 3600, seconds / 60 % 60, seconds % 60) }
