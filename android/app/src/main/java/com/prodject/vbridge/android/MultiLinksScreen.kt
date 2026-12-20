package com.prodject.vbridge.android

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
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
import java.text.DateFormat
import java.util.Date

@Composable internal fun MultiLinksScreen(subscriptions: List<ClientSubscriptionRecord>, profiles: List<ClientProfile>,
    syncing: String?, errors: Map<String, String>, onAdd: () -> Unit, onRefresh: (ClientSubscriptionRecord) -> Unit,
    onRemove: (ClientSubscriptionRecord) -> Unit, onCopy: (String) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val display = LocalConnectorDisplay.current
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = display.horizontalPadding, vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(appText(R.string.multilinks_title), fontSize = 28.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.7).sp)
                    Text(appText(R.string.multilinks_subtitle), fontSize = 13.sp, color = colors.onSurfaceVariant)
                }
                FilledIconButton(onClick = onAdd, enabled = syncing == null) { Icon(Icons.Rounded.AddLink, appText(R.string.multilink_add)) }
            }
        }
        if (subscriptions.isEmpty()) item {
            Surface(shape = RoundedCornerShape(28.dp), color = colors.secondaryContainer.copy(alpha = 0.6f)) {
                Column(Modifier.fillMaxWidth().padding(28.dp), verticalArrangement = Arrangement.spacedBy(16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(Icons.Rounded.Link, null, Modifier.size(52.dp), tint = colors.primary)
                    Text(appText(R.string.multilinks_empty_title), fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
                    Text(appText(R.string.multilinks_empty_hint), fontSize = 14.sp, color = colors.onSurfaceVariant)
                    Button(onClick = onAdd, enabled = syncing == null) { Text(appText(R.string.multilink_add)) }
                }
            }
        }
        items(subscriptions, key = { it.id }) { subscription ->
            val clients = profiles.filter { it.subscriptionId == subscription.id }
            var expanded by remember(subscription.id) { mutableStateOf(false) }
            Card(shape = RoundedCornerShape(24.dp), colors = CardDefaults.cardColors(containerColor = colors.surface)) {
                Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Surface(shape = RoundedCornerShape(15.dp), color = colors.secondaryContainer) {
                            Icon(Icons.Rounded.Link, null, Modifier.padding(12.dp).size(24.dp), tint = colors.primary)
                        }
                        Column(Modifier.weight(1f)) {
                            Text(subscription.name, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(android.net.Uri.parse(subscription.url).host.orEmpty(), fontSize = 11.sp, color = colors.onSurfaceVariant)
                            Text(appText(R.string.multilink_server_count, clients.size), fontSize = 12.sp, color = colors.onSurfaceVariant)
                        }
                        IconButton(onClick = { expanded = !expanded }) { Icon(if (expanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore, appText(R.string.multilink_details)) }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(appText(R.string.multilink_synced), fontSize = 11.sp, color = colors.onSurfaceVariant)
                            Text(DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(subscription.lastSyncAt)), fontSize = 12.sp)
                        }
                        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(appText(R.string.multilink_expires), fontSize = 11.sp, color = colors.onSurfaceVariant)
                            Text(subscription.expiresAt?.let { DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(it)) } ?: appText(R.string.multilink_unlimited), fontSize = 12.sp)
                        }
                    }
                    errors[subscription.id]?.let { Text(it, color = colors.error, fontSize = 12.sp) }
                    if (syncing == subscription.id) LinearProgressIndicator(Modifier.fillMaxWidth())
                    if (expanded) {
                        HorizontalDivider(color = colors.outlineVariant.copy(alpha = 0.5f))
                        clients.forEach { profile ->
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text(profile.name, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                                    Text(profile.endpoint, fontSize = 11.sp, color = colors.onSurfaceVariant)
                                }
                                Text(profile.mode, fontSize = 10.sp, color = colors.primary)
                            }
                        }
                    }
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        OutlinedButton(onClick = { onRefresh(subscription) }, enabled = syncing == null, shape = RoundedCornerShape(14.dp)) {
                            Icon(Icons.Rounded.Refresh, null, Modifier.size(17.dp)); Spacer(Modifier.width(6.dp)); Text(appText(R.string.multilink_refresh))
                        }
                        Spacer(Modifier.weight(1f))
                        IconButton(onClick = { onCopy(subscription.url) }) { Icon(Icons.Rounded.ContentCopy, appText(R.string.multilink_copy)) }
                        IconButton(onClick = { onRemove(subscription) }) { Icon(Icons.Rounded.DeleteOutline, appText(R.string.multilink_remove), tint = colors.onSurfaceVariant) }
                    }
                }
            }
        }
    }
}
