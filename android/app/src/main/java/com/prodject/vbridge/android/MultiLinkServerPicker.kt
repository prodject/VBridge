package com.prodject.vbridge.android

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Native anchored dropdown on the connection screen, for managed profiles only. */
@Composable internal fun MultiLinkServerPicker(profile: ClientProfile, profiles: List<ClientProfile>,
    automatic: Boolean, selection: MultiLinkSelection, locked: Boolean,
    onAutomatic: () -> Unit, onSelect: (ClientProfile) -> Unit, onRefresh: () -> Unit) {
    var expanded by remember(profile.subscriptionId) { mutableStateOf(false) }
    val colors = MaterialTheme.colorScheme
    Box(Modifier.fillMaxWidth()) {
        Surface(onClick = { expanded = !expanded }, shape = androidx.compose.foundation.shape.RoundedCornerShape(18.dp), color = colors.surface) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Icon(Icons.Rounded.Link, null, tint = colors.primary, modifier = Modifier.size(19.dp))
                Text("Multilink", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                Spacer(Modifier.weight(1f))
                if (selection.checking) CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
                Text(if (automatic) appText(R.string.multilink_auto) else profile.name, fontSize = 12.sp, color = colors.onSurfaceVariant,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                Icon(Icons.Rounded.ExpandMore, appText(R.string.multilink_choose_server), Modifier.size(18.dp), tint = colors.onSurfaceVariant)
            }
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }, modifier = Modifier.widthIn(min = 280.dp, max = 380.dp)) {
            Text(profile.subscriptionName.ifBlank { "Multilink" }, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp), maxLines = 1, overflow = TextOverflow.Ellipsis)
            DropdownMenuItem(text = { Text(appText(R.string.multilink_auto)) }, onClick = { onAutomatic(); expanded = false },
                enabled = !locked, leadingIcon = { Icon(Icons.Rounded.Bolt, null, tint = colors.primary) },
                trailingIcon = { if (automatic) Icon(Icons.Rounded.Check, null, tint = colors.primary) })
            HorizontalDivider(Modifier.padding(horizontal = 12.dp))
            profiles.forEach { p ->
                val sample = selection.sample(p)
                DropdownMenuItem(text = {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text(p.name, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(p.mode, fontSize = 10.sp, color = colors.primary, fontWeight = FontWeight.Medium)
                    }
                }, enabled = !locked, onClick = { onSelect(p); expanded = false }, trailingIcon = {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(latencyText(sample), fontSize = 11.sp, color = colors.onSurfaceVariant)
                        if (!automatic && profile.id == p.id) Icon(Icons.Rounded.Check, null, Modifier.size(16.dp), tint = colors.primary)
                    }
                })
            }
            HorizontalDivider(Modifier.padding(horizontal = 12.dp))
            Row(Modifier.padding(start = 16.dp, end = 6.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(appText(if (locked) R.string.multilink_disconnect_change else R.string.multilink_ping_hint), fontSize = 11.sp, color = colors.onSurfaceVariant, modifier = Modifier.weight(1f))
                IconButton(onClick = onRefresh, enabled = !locked && !selection.checking) {
                    if (selection.checking) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    else Icon(Icons.Rounded.Refresh, appText(R.string.multilink_refresh_ping))
                }
            }
        }
    }
    LaunchedEffect(expanded, locked, profiles.map { it.id to it.host }) {
        if (expanded && !locked) selection.refresh(profiles)
    }
}

@Composable private fun latencyText(sample: ServerLatency?): String = when {
    sample?.status == "ok" && sample.milliseconds != null -> appText(R.string.multilink_latency, sample.milliseconds)
    sample?.status == "no_reply" -> appText(R.string.multilink_no_reply)
    sample?.status == "unavailable" -> appText(R.string.multilink_ping_unavailable)
    else -> "—"
}
