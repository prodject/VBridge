package com.prodject.vbridge.android

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun AboutScreen(onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                TopAppBar(title = { Text(appText(R.string.about_title)) }, navigationIcon = {
                    IconButton(onClick = onDismiss) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, appText(R.string.back_action)) }
                })
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 32.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Column(Modifier.fillMaxWidth().padding(vertical = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Image(painterResource(R.drawable.vbridge_logo), appText(R.string.app_icon), Modifier.size(112.dp).clip(RoundedCornerShape(26.dp)))
                        Text("VBridge", fontSize = 26.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 16.dp))
                        Text(appText(R.string.app_version, BuildConfig.VERSION_NAME), color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 6.dp))
                    }
                    AboutLink(appText(R.string.github_repository), "https://github.com/prodject/VBridge", Icons.Rounded.Code)
                    AboutLink("@prodject", "https://t.me/prodject", Icons.AutoMirrored.Rounded.Send)
                    Text(appText(R.string.acknowledgements), fontSize = 20.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 20.dp, bottom = 4.dp))
                    listOf("nullcstring / turnbridge" to "https://github.com/nullcstring/turnbridge",
                        "samosvalishe / turn-proxy-android" to "https://github.com/samosvalishe/turn-proxy-android",
                        "WINGS-N / WINGSV" to "https://github.com/WINGS-N/WINGSV",
                        "Ivan4537 / WDTT-Plus" to "https://github.com/Ivan4537/WDTT-Plus").forEach { (title, url) ->
                        AboutLink(title, url, Icons.Rounded.FavoriteBorder)
                    }
                    Text("CSQTT · Go core · GPLv3", color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 12.sp, modifier = Modifier.padding(top = 16.dp))
                }
            }
        }
    }
}

@Composable private fun AboutLink(title: String, url: String, icon: ImageVector) {
    val uriHandler = LocalUriHandler.current
    val snackbar = androidx.compose.runtime.remember { SnackbarHostState() }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    Column {
        Surface(onClick = { runCatching { uriHandler.openUri(url) }.onFailure {
            scope.launch { snackbar.showSnackbar(appText(R.string.link_open_failed)) }
        } }, shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
            Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(22.dp))
                Text(title, modifier = Modifier.weight(1f), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                Icon(Icons.Rounded.NorthEast, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
            }
        }
        SnackbarHost(snackbar)
    }
}
