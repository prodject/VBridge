package com.prodject.vbridge.android

import android.annotation.SuppressLint
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceResponse
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import org.json.JSONArray
import org.json.JSONObject

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun ClientEditor(config: JSONObject, onDismiss: () -> Unit, onSave: (JSONObject) -> Unit) {
    var mode by remember(config) { mutableStateOf(config.optString("mode", "csqtt")) }
    var wgConfig by remember(config) { mutableStateOf(config.optString("wgQuickConfig")) }
    var name by remember(config) { mutableStateOf(config.optString("name", "Мой клиент")) }
    var host by remember(config) { mutableStateOf(config.optString("host")) }
    var port by remember(config) { mutableStateOf(config.optInt("port", 46000).toString()) }
    var password by remember(config) { mutableStateOf(config.optString("password")) }
    var showPassword by remember { mutableStateOf(false) }
    var hashes by remember(config) { mutableStateOf((config.optJSONArray("hashes") ?: JSONArray()).let { (0 until it.length()).joinToString("\n") { i -> it.getString(i) } }) }
    var workers by remember(config) { mutableFloatStateOf(config.optInt("workers", 20).toFloat()) }
    var useDION by remember(config) { mutableStateOf(config.optBoolean("useDION")) }
    val token = config.optString("token")
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState, modifier = Modifier.fillMaxHeight(0.94f)) {
        // A stable panel height keeps its drag anchors independent of the
        // scrollable form and keyboard. Only expanded/dismissed anchors exist.
        Column(Modifier.fillMaxWidth().fillMaxHeight().imePadding().verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp).padding(bottom = 28.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("Настройки клиента", fontSize = 25.sp, fontWeight = FontWeight.Bold)
            Text("Данные клиента ${mode.uppercase()}", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                listOf("csqtt", "srtp").forEach { value ->
                    FilterChip(selected = mode == value, onClick = {
                        if (port == "46000" || port == "57000") port = if (value == "srtp") "57000" else "46000"
                        mode = value
                    }, label = { Text(value.uppercase()) })
                }
            }
            OutlinedTextField(name, { name = it.take(64) }, label = { Text("Название клиента") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(host, { host = it.trim().take(253) }, label = { Text("Адрес сервера") }, modifier = Modifier.weight(1f), singleLine = true)
                OutlinedTextField(port, { port = it.filter(Char::isDigit).take(5) }, label = { Text("Порт") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.width(95.dp), singleLine = true)
            }
            if (mode == "srtp") OutlinedTextField(wgConfig, { if (it.length <= 32768) wgConfig = it },
                label = { Text("Конфигурация WireGuard") }, supportingText = { Text("[Interface] и один [Peer] из SRTP-профиля сервера. Стандартный WireGuard без Amnezia-параметров.") },
                modifier = Modifier.fillMaxWidth(), minLines = 6, maxLines = 12)
            else OutlinedTextField(password, { password = it.take(128) }, label = { Text("Пароль клиента") }, modifier = Modifier.fillMaxWidth(), singleLine = true,
                visualTransformation = if (showPassword) androidx.compose.ui.text.input.VisualTransformation.None else PasswordVisualTransformation(),
                trailingIcon = { IconButton(onClick = { showPassword = !showPassword }) { Icon(if (showPassword) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility, "Показать или скрыть пароль") } })
            if (token.isNotEmpty()) Surface(color = MaterialTheme.colorScheme.secondaryContainer, shape = MaterialTheme.shapes.medium) {
                Text(if (useDION) "Токен VK сохранён для обратного переключения. Сейчас используется DION." else "У клиента есть токен VK. Звонок будет подготовлен автоматически.", Modifier.padding(14.dp), fontSize = 12.sp)
            } else OutlinedTextField(hashes, { if (it.length <= 6144) hashes = it }, label = { Text("Ссылка на звонок VK или хеш") },
                supportingText = { Text(if (useDION) "Сохранены для режима VK. Для DION ссылка не нужна." else "Несколько звонков — по одному на строку. Если ссылки пока нет, добавьте её перед подключением.") }, modifier = Modifier.fillMaxWidth(), maxLines = 4)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("DION call")
                Switch(checked = useDION, onCheckedChange = { useDION = it })
            }
            if (useDION) Text("После входа в DION в настройках аккаунт создаёт звонок, а VPN подключается отдельным гостем со случайным именем. VPN переподключается с новым звонком до истечения гостевой сессии, не позднее чем через 55 минут. Ссылка не нужна.",
                fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            HorizontalDivider()
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) { Text("Параллельные потоки", fontSize = 14.sp); Text(workers.toInt().toString(), fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.primary) }
            val minimumWorkers = if (mode == "srtp") 1f else 3f
            Slider(value = workers.coerceIn(minimumWorkers, 100f), onValueChange = { workers = it.toInt().toFloat() },
                valueRange = minimumWorkers..100f, steps = if (mode == "srtp") 98 else 96)
            Text("Сервер может уменьшить число потоков. Дополнительные потоки требуют свободной TURN-квоты и не всегда повышают скорость.", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Button(onClick = {
                val result = JSONObject().put("name", name).put("host", host).put("port", port.toIntOrNull() ?: 0).put("password", password).put("workers", workers.toInt())
                result.put("useDION", useDION).put("mode", mode).put("wgQuickConfig", wgConfig)
                if (config.has("useUDP")) result.put("useUDP", config.getBoolean("useUDP"))
                if (token.isNotEmpty()) result.put("token", token)
                else result.put("hashes", JSONArray(hashes.split(Regex("[\\s,]+" )).map { it.trim() }.filter { it.isNotBlank() }))
                onSave(result)
            }, enabled = name.isNotBlank() && host.isNotBlank() && (if (mode == "srtp") wgConfig.isNotBlank() else password.isNotBlank()) && port.isNotBlank(), modifier = Modifier.fillMaxWidth().height(52.dp)) {
                Icon(Icons.Rounded.Check, null, Modifier.size(18.dp)); Text("  Сохранить клиента")
            }
        }
    }
}

// VK login requires JavaScript. No JS bridge or local file access is enabled.
@SuppressLint("SetJavaScriptEnabled")
@Composable internal fun VkLogin(onDismiss: () -> Unit, onComplete: (String) -> Unit) {
    var web by remember { mutableStateOf<WebView?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var progress by remember { mutableIntStateOf(0) }
    DisposableEffect(Unit) { onDispose { web?.stopLoading(); web?.destroy(); web = null } }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    TextButton(onClick = onDismiss) { Text("Закрыть") }
                    TextButton(onClick = {
                        val cookies = listOf("https://vk.ru", "https://login.vk.ru", "https://id.vk.ru", "https://m.vk.ru", "https://vk.com", "https://login.vk.com", "https://id.vk.com", "https://m.vk.com")
                            .flatMap { CookieManager.getInstance().getCookie(it).orEmpty().split(';') }.map { it.trim() }.filter { it.contains('=') }
                            .associateBy { it.substringBefore('=') }.values.joinToString("; ")
                        if (!cookies.contains("remixsid=") && !cookies.contains("remixsid6=")) error = "Сначала завершите вход в VK" else onComplete(cookies)
                    }) { Text("Продолжить") }
                }
                Text("Вход в VK", fontSize = 22.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 20.dp))
                Text("Авторизация проходит на сайте VK. Пароль не сохраняется в Connector.", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 20.dp, vertical = 10.dp))
                error?.let {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
                        Text(it, color = MaterialTheme.colorScheme.error, fontSize = 12.sp, modifier = Modifier.weight(1f))
                        TextButton(onClick = { error = null; web?.loadUrl("https://vk.ru/") }) { Text("Повторить") }
                    }
                }
                if (progress in 0..99) LinearProgressIndicator(progress = { progress / 100f }, modifier = Modifier.fillMaxWidth())
                AndroidView(modifier = Modifier.fillMaxWidth().weight(1f), factory = { context ->
                    WebView(context).apply {
                        web = this
                        layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                        // Keep the authentication page on the View canvas. Some
                        // WebView/Compose dialog combinations leave Chromium's
                        // accelerated surface stale after VK ID navigation.
                        setLayerType(View.LAYER_TYPE_SOFTWARE, null)
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.mediaPlaybackRequiresUserGesture = false
                        settings.loadsImagesAutomatically = true
                        settings.blockNetworkImage = false
                        settings.blockNetworkLoads = false
                        settings.javaScriptCanOpenWindowsAutomatically = true
                        settings.setSupportMultipleWindows(false)
                        settings.useWideViewPort = true
                        settings.loadWithOverviewMode = true
                        settings.allowFileAccess = false
                        settings.allowContentAccess = false
                        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                        CookieManager.getInstance().setAcceptCookie(true)
                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                        // VK ID and its CAPTCHA use cross-site cookies and nested
                        // frames. Restrict top-level navigation, not those frames.
                        webChromeClient = object : WebChromeClient() {
                            override fun onProgressChanged(view: WebView?, newProgress: Int) { progress = newProgress }
                        }
                        webViewClient = object : WebViewClient() {
                            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                                if (request == null) return true
                                if (!request.isForMainFrame) return false
                                val uri = request.url
                                if (uri.toString() == "about:blank") return false
                                val host = uri.host.orEmpty().lowercase()
                                val allowed = uri.scheme == "https" && (host == "vk.ru" || host.endsWith(".vk.ru") || host == "vk.com" || host.endsWith(".vk.com"))
                                if (!allowed) {
                                    error = "VK предложил неподдерживаемый переход. Выберите вход через браузер или повторите попытку."
                                    ConnectorState.log("VK: переход заблокирован (протокол ${uri.scheme ?: "unknown"})")
                                }
                                return !allowed
                            }
                            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, failure: WebResourceError?) {
                                if (request?.isForMainFrame == true) error = "Не удалось загрузить страницу VK. Проверьте подключение и повторите вход."
                                ConnectorState.log("VK: ошибка загрузки ${failure?.errorCode ?: 0} (основная страница: ${request?.isForMainFrame == true})")
                            }
                            override fun onReceivedHttpError(view: WebView?, request: WebResourceRequest?, response: WebResourceResponse?) {
                                if (request?.isForMainFrame == true) error = "VK вернул HTTP ${response?.statusCode ?: 0}. Повторите вход позже."
                            }
                            // Do not synchronously flush the Chromium cookie store
                            // from its navigation callbacks; login/CAPTCHA may still
                            // be mutating that store. Continue reads current cookies.

                        }
                        loadUrl("https://vk.ru/")
                    }
                })
            }
        }
    }
}
