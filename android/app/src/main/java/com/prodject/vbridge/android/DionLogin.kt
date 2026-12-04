package com.prodject.vbridge.android

import android.annotation.SuppressLint
import android.view.View
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceResponse
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.prodject.vbridge.core.mobile.Mobile
import kotlinx.coroutines.*

// /auth/login is the password step: its email field is intentionally
// disabled and requires the identity selected on the passport's root page.
private const val DION_SIGN_IN = "https://dion.vc/auth/?referrer=https%3A%2F%2Fdion.vc%2F"
private val dionOrigins = listOf("https://dion.vc", "https://api.dion.vc", "https://api-clients.dion.vc", "https://auth.dion.vc")

// Read only DION session cookies. No JavaScript bridge, passwords or arbitrary
// localStorage scanning. The passport does not require the video client's APIs.
@SuppressLint("SetJavaScriptEnabled")
@Composable internal fun DionLogin(onDismiss: () -> Unit, onComplete: (String) -> Unit) {
    var web by remember { mutableStateOf<WebView?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    var progress by remember { mutableIntStateOf(0) }
    val browserBackground = MaterialTheme.colorScheme.background.toArgb()
    var blanked by remember { mutableStateOf<CompletableDeferred<Unit>?>(null) }
    val scope = rememberCoroutineScope()
    DisposableEffect(Unit) { onDispose { blanked?.cancel(); web?.stopLoading(); web?.destroy(); web = null } }
    Dialog(onDismissRequest = { if (!saving) onDismiss() }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    TextButton(onClick = onDismiss, enabled = !saving) { Text("Закрыть") }
                    TextButton(enabled = !saving, onClick = {
                        saving = true; error = null
                        scope.launch {
                            try {
                                val view = web ?: throw IllegalStateException("Страница входа не готова")
                                val ready = CompletableDeferred<Unit>(); blanked = ready
                                view.stopLoading(); view.loadUrl("about:blank")
                                withTimeout(5000) { ready.await() }
                                val cookies = dionOrigins.flatMap { CookieManager.getInstance().getCookie(it).orEmpty().split(';') }
                                    .map { it.trim() }.filter { it.substringBefore('=') in listOf("vc-access-token", "vc-refresh-token") }
                                    .associateBy { it.substringBefore('=') }.values.joinToString("; ")
                                val record = withContext(Dispatchers.IO) { Mobile.authorizeDION(cookies) }
                                onComplete(record)
                            } catch (e: Exception) {
                                if (e is CancellationException && e !is TimeoutCancellationException) throw e
                                // A refresh may have rotated remotely. Start a new
                                // passport login rather than replay the old cookie.
                                error = if (e is TimeoutCancellationException) "Страница входа не остановилась. Повторите вход." else e.message?.take(250) ?: "Не удалось сохранить сессию DION"
                                clearDionCookies()
                                progress = 0
                                web?.loadUrl(DION_SIGN_IN)
                            } finally { saving = false; blanked = null }
                        }
                    }) { Text(if (saving) "Сохраняем…" else "Сохранить сессию") }
                }
                Text("DION Authorization", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 20.dp))
                Text("Сначала укажите почту, затем пароль и сохраните сессию. Пароль остаётся на сайте DION.", modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
                TextButton(enabled = !saving, onClick = { error = null; progress = 0; web?.loadUrl(DION_SIGN_IN) },
                    modifier = Modifier.padding(horizontal = 12.dp)) { Text("Изменить почту / начать вход заново") }
                error?.let { message ->
                    Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
                        Text(message, color = MaterialTheme.colorScheme.error, modifier = Modifier.weight(1f))
                        TextButton(enabled = !saving, onClick = {
                            error = null; progress = 0
                            web?.loadUrl(DION_SIGN_IN)
                        }) { Text("Повторить") }
                    }
                }
                if (saving) LinearProgressIndicator(Modifier.fillMaxWidth())
                else if (progress in 0..99) LinearProgressIndicator(progress = { progress / 100f }, modifier = Modifier.fillMaxWidth())
                AndroidView(modifier = Modifier.weight(1f).fillMaxWidth(), factory = { context ->
                    WebView(context).apply {
                        web = this
                        layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                        // Use the same View-canvas rendering as the VK login:
                        // Chromium's accelerated surface can remain black inside
                        // a Compose Dialog after navigation on some devices.
                        setLayerType(View.LAYER_TYPE_SOFTWARE, null)
                        setBackgroundColor(browserBackground)
                        settings.loadsImagesAutomatically = true
                        settings.blockNetworkImage = false
                        settings.blockNetworkLoads = false
                        settings.javaScriptCanOpenWindowsAutomatically = true
                        settings.setSupportMultipleWindows(false)
                        settings.useWideViewPort = true
                        settings.loadWithOverviewMode = true
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.allowFileAccess = false
                        settings.allowContentAccess = false
                        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                        // Advertise the actual Chromium version instead of
                        // pretending that an older System WebView is Chrome 131.
                        val actualAgent = WebSettings.getDefaultUserAgent(context)
                        val chrome = Regex("Chrome/[0-9.]+").find(actualAgent)?.value
                        settings.userAgentString = if (chrome != null)
                            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) $chrome Safari/537.36"
                        else actualAgent
                        CookieManager.getInstance().setAcceptCookie(true)
                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                        webChromeClient = object : WebChromeClient() {
                            override fun onProgressChanged(view: WebView?, newProgress: Int) { progress = newProgress }
                        }
                        webViewClient = object : WebViewClient() {
                            override fun onPageFinished(view: WebView?, url: String?) {
                                if (url == "about:blank") blanked?.complete(Unit)
                                else view?.postInvalidateOnAnimation()
                            }
                            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, failure: WebResourceError?) {
                                if (request?.isForMainFrame == true) error = "Не удалось загрузить вход DION. Проверьте сеть и обновите Android System WebView / Chrome."
                                ConnectorState.log("DION: ошибка загрузки ${failure?.errorCode ?: 0} (основная страница: ${request?.isForMainFrame == true})")
                            }
                            override fun onReceivedHttpError(view: WebView?, request: WebResourceRequest?, response: WebResourceResponse?) {
                                if (request?.isForMainFrame == true) error = "DION вернул HTTP ${response?.statusCode ?: 0}. Повторите вход позже."
                            }
                            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                                if (request == null) return true
                                if (!request.isForMainFrame || request.url.toString() == "about:blank") return false
                                val url = request.url
                                // A root redirect is not proof of authorization.
                                // Stay in the passport; only native whoami during
                                // saving may confirm a non-guest account.
                                if (url.scheme == "https" && url.host == "dion.vc" && url.path == "/") {
                                    progress = 100
                                    return true
                                }
                                val allowed = url.scheme == "https" && dionOrigins.any { it == "https://${url.host}" }
                                if (!allowed) error = "Неподдерживаемый переход. Используйте вход DION в браузере."
                                return !allowed
                            }
                        }
                        loadUrl(DION_SIGN_IN)
                    }
                })
            }
        }
    }
}

internal fun clearDionCookies() {
    dionOrigins.forEach { origin ->
        listOf("vc-access-token", "vc-refresh-token").forEach { name ->
            CookieManager.getInstance().setCookie(origin, "$name=; Max-Age=0; Path=/; Secure")
            CookieManager.getInstance().setCookie(origin, "$name=; Max-Age=0; Path=/; Domain=.dion.vc; Secure")
        }
    }
}
