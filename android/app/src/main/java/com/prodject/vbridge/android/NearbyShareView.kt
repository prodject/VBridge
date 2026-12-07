package com.prodject.vbridge.android

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun NearbyShareView(share: NearbyShare, profile: ClientProfile?, onClose: () -> Unit) {
    val devices by share.devices.collectAsStateWithLifecycle()
    val message by share.message.collectAsStateWithLifecycle()
    val status by share.status.collectAsStateWithLifecycle()
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().safeDrawingPadding()) {
                TopAppBar(title = { Text("VBridge Share") }, navigationIcon = {
                    IconButton(onClick = onClose) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, appText(R.string.close_action)) }
                })
                LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    item {
                        Text(message)
                        Text(appText(R.string.share_hint),
                            style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(top = 12.dp))
                        Text(appText(R.string.share_wg_warning),
                            style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 12.dp))
                    }
                    if (profile != null) {
                        item { Text(appText(R.string.share_profile, profile.name), fontWeight = FontWeight.SemiBold) }
                        if (devices.isEmpty()) item {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                CircularProgressIndicator(Modifier.size(24.dp)); Text(appText(R.string.share_searching))
                            }
                        }
                        items(devices, key = { it.name }) { device ->
                            OutlinedButton(onClick = { share.send(profile, device) }, modifier = Modifier.fillMaxWidth(), enabled = status.id.isBlank()) {
                                Icon(Icons.Rounded.Wifi, null); Spacer(Modifier.width(12.dp)); Text(device.name)
                            }
                        }
                    } else item { Text(appText(R.string.share_receive_hint)) }
                    if (status.id.isNotBlank()) item {
                        TextButton(onClick = { share.clear() }) { Text(appText(R.string.share_cancel)) }
                    }
                }
            }
        }
    }
}

@Composable internal fun NearbyShareAlerts(share: NearbyShare) {
    val state by share.status.collectAsStateWithLifecycle()
    if (state.state == "confirm") AlertDialog(
        onDismissRequest = { share.confirm(false) }, title = { Text("VBridge Share") },
        text = { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(appText(R.string.share_confirm_profile, state.peer, state.profile))
            Text(state.code, fontSize = 32.sp, fontWeight = FontWeight.Bold)
            Text(appText(R.string.share_confirm_hint))
        } },
        confirmButton = { TextButton(onClick = { share.confirm(true) }) { Text(appText(R.string.share_codes_match)) } },
        dismissButton = { TextButton(onClick = { share.confirm(false) }) { Text(appText(R.string.cancel_action)) } },
    )
    if (state.state == "done" || state.state == "error") AlertDialog(
        onDismissRequest = { share.clear() }, title = { Text("VBridge Share") },
        text = { Text(if (state.state == "error") appText(R.string.share_incomplete)
            else if (state.direction == "receive") appText(R.string.share_received_hint)
            else appText(R.string.share_sent)) },
        confirmButton = { TextButton(onClick = { share.clear() }) { Text("OK") } },
    )
}
