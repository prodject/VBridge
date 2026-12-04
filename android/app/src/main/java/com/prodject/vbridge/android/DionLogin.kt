package com.prodject.vbridge.android

import android.annotation.SuppressLint
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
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
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.resume

private const val DION_SIGN_IN = "https://dion.vc/auth/?referrer=https%3A%2F%2Fdion.vc%2F"
private const val RESET_TITLE = "VBridge DION storage reset"
private val dionOrigins = listOf("https://dion.vc", "https://api.dion.vc", "https://api-clients.dion.vc", "https://auth.dion.vc")
// A local document with the DION origin clears only that site's browser state.
// No passwords, token values or arbitrary page storage are read or bridged.
private const val RESET_DOCUMENT = """<!doctype html><html><head><title>VBridge DION storage reset</title>
<script>
try { localStorage.clear(); sessionStorage.clear(); } catch (_) {}
window.__vbridgeResetDone = false;
var tasks = [];
try { if (window.caches) tasks.push(caches.keys().then(keys => Promise.all(keys.map(key => caches.delete(key)))).catch(() => {})); } catch (_) {}
try { if (navigator.serviceWorker) tasks.push(navigator.serviceWorker.getRegistrations().then(items => Promise.all(items.map(item => item.unregister()))).catch(() => {})); } catch (_) {}
Promise.all(tasks).then(() => { window.__vbridgeResetDone = true; });
</script>
</head><body></body></html>"""

private fun dionCookies(): String = dionCookieLocations.flatMap {
    CookieManager.getInstance().getCookie(it).orEmpty().split(';')
}.map { it.trim() }.filter { it.substringBefore('=') in listOf("vc-access-token", "vc-refresh-token") }
    .associateBy { it.substringBefore('=') }.values.joinToString("; ")

@SuppressLint("SetJavaScriptEnabled")
@Composable internal fun DionLogin(onDismiss: () -> Unit, onComplete: (String) -> Unit) {
    var web by remember { mutableStateOf<WebView?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    var resetting by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var progress by remember { mutableIntStateOf(0) }
    var navigation by remember { mutableIntStateOf(0) }
    var rootRecoveries by remember { mutableIntStateOf(0) }
    var automaticSaveAttempted by remember { mutableStateOf(false) }
    var watchdogRetried by remember { mutableStateOf(false) }
    val browserBackground = MaterialTheme.colorScheme.background.toArgb()
    var blanked by remember { mutableStateOf<CompletableDeferred<Unit>?>(null) }
    var resetDocumentReady by remember { mutableStateOf<CompletableDeferred<Unit>?>(null) }
    val scope = rememberCoroutineScope()

    fun restartLogin(clearError: Boolean = true) {
        val view = web ?: return
        if (resetting || saving) return
        if (clearError) error = null
        resetting = true; loading = true; progress = 0
        scope.launch {
            try {
                view.stopLoading()
                // WebView persists cookies, localStorage and cached SPA chunks
                // across app restarts. Reloading the same URL is not a reset.
                view.clearCache(true)
                withTimeout(10000) { awaitDionCookieReset() }
                if (web !== view) return@launch
                val ready = CompletableDeferred<Unit>(); resetDocumentReady = ready
                view.loadDataWithBaseURL("https://dion.vc/auth/", RESET_DOCUMENT, "text/html", "UTF-8", null)
                withTimeout(5000) { ready.await() }
                // Cache/worker cleanup is best effort; never strand the native
                // reset screen if Chromium does not complete one of these APIs.
                withTimeoutOrNull(3000) {
                    while (!evaluateDionFlag(view, "window.__vbridgeResetDone === true")) delay(100)
                }
                resetting = false
                view.loadUrl(DION_SIGN_IN, mapOf("Cache-Control" to "no-cache", "Pragma" to "no-cache"))
            } catch (e: Exception) {
                if (e is CancellationException && e !is TimeoutCancellationException) throw e
                resetting = false; loading = false
                error = "Не удалось сбросить браузерную сессию DION. Нажмите «Начать вход заново»."
            } finally { resetDocumentReady = null }
        }
    }

    fun saveSession() {
        if (saving || resetting) return
        saving = true; error = null
        scope.launch {
            var restart = false
            try {
                val view = web ?: throw IllegalStateException("Страница входа не готова")
                val ready = CompletableDeferred<Unit>(); blanked = ready
                view.stopLoading(); view.loadUrl("about:blank")
                withTimeout(5000) { ready.await() }
                val cookies = dionCookies()
                val record = withContext(Dispatchers.IO) { Mobile.authorizeDION(cookies) }
                onComplete(record)
            } catch (e: Exception) {
                if (e is CancellationException && e !is TimeoutCancellationException) throw e
                error = if (e is TimeoutCancellationException) "Страница входа не остановилась. Повторите вход." else e.message?.take(250) ?: "Не удалось сохранить сессию DION"
                restart = true
            } finally { saving = false; blanked = null }
            if (restart) restartLogin(clearError = false)
        }
    }

    DisposableEffect(Unit) { onDispose { blanked?.cancel(); resetDocumentReady?.cancel(); web?.stopLoading(); web?.destroy(); web = null } }
    // Chromium's document progress reaches 100 before DION's SPA initializes.
    // Watch for an actual editable login field, not just onPageFinished.
    LaunchedEffect(web, navigation, resetting, saving) {
        val view = web ?: return@LaunchedEffect
        if (resetting || saving) return@LaunchedEffect
        val deadline = android.os.SystemClock.elapsedRealtime() + 30000
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            delay(1000)
            val ready = evaluateDionFlag(view, """(() => Array.from(document.querySelectorAll('input:not([type="hidden"])')).some(e => !e.disabled && !e.readOnly && e.getBoundingClientRect().width > 0 && e.getBoundingClientRect().height > 0))()""")
            if (ready) { loading = false; return@LaunchedEffect }
        }
        ConnectorState.log("DION: форма входа не появилась после загрузки страницы")
        if (!watchdogRetried) {
            watchdogRetried = true
            restartLogin()
        } else {
            loading = false
            error = "DION не загрузил форму входа за 30 секунд. Проверьте сеть и нажмите «Начать вход заново»."
        }
    }

    Dialog(onDismissRequest = { if (!saving) onDismiss() }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    TextButton(onClick = onDismiss, enabled = !saving) { Text("Закрыть") }
                    TextButton(enabled = !saving && !resetting, onClick = { saveSession() }) { Text(if (saving) "Сохраняем…" else "Сохранить сессию") }
                }
                Text("DION Authorization", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 20.dp))
                Text("Сначала укажите почту, затем пароль и сохраните сессию. Пароль остаётся на сайте DION.", modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
                TextButton(enabled = !saving && !resetting, onClick = {
                    rootRecoveries = 0; automaticSaveAttempted = false; watchdogRetried = false
                    restartLogin()
                }, modifier = Modifier.padding(horizontal = 12.dp)) { Text("Изменить почту / начать вход заново") }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp)) }
                if (saving || resetting || loading) LinearProgressIndicator(Modifier.fillMaxWidth())
                else if (progress in 0..99) LinearProgressIndicator(progress = { progress / 100f }, modifier = Modifier.fillMaxWidth())
                AndroidView(modifier = Modifier.weight(1f).fillMaxWidth(), factory = { context ->
                    WebView(context).apply {
                        web = this
                        layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                        setLayerType(View.LAYER_TYPE_SOFTWARE, null)
                        setBackgroundColor(browserBackground)
                        settings.cacheMode = WebSettings.LOAD_NO_CACHE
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
                            override fun onPageStarted(view: WebView?, url: String?, icon: android.graphics.Bitmap?) {
                                if (!resetting && !saving && url != "about:blank") { navigation++; loading = true }
                            }
                            override fun onPageFinished(view: WebView?, url: String?) {
                                if (url == "about:blank") { blanked?.complete(Unit); return }
                                if (resetting && view?.title == RESET_TITLE) {
                                    resetDocumentReady?.complete(Unit)
                                } else view?.postInvalidateOnAnimation()
                            }
                            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, failure: WebResourceError?) {
                                if (request?.isForMainFrame == true && !saving) { loading = false; error = "Не удалось загрузить вход DION. Проверьте сеть и начните вход заново." }
                                ConnectorState.log("DION: ошибка загрузки ${failure?.errorCode ?: 0} (основная страница: ${request?.isForMainFrame == true})")
                            }
                            override fun onReceivedHttpError(view: WebView?, request: WebResourceRequest?, response: WebResourceResponse?) {
                                if (request?.isForMainFrame == true) { loading = false; error = "DION вернул HTTP ${response?.statusCode ?: 0}. Повторите вход позже." }
                                ConnectorState.log("DION: HTTP ${response?.statusCode ?: 0} (основная страница: ${request?.isForMainFrame == true})")
                            }
                            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                                if (request == null) return true
                                if (!request.isForMainFrame || request.url.toString() == "about:blank") return false
                                val url = request.url
                                if (url.scheme == "https" && url.host == "dion.vc" && url.path == "/") {
                                    // Cancelling this redirect without completing
                                    // anything strands DION on its own spinner.
                                    if (resetting || saving) return true
                                    loading = false
                                    view?.post {
                                        if (dionCookies().contains("vc-refresh-token=")) {
                                            if (!automaticSaveAttempted) {
                                                automaticSaveAttempted = true
                                                saveSession() // native whoami must confirm a non-guest account
                                            } else error = "Завершите вход и нажмите «Сохранить сессию»."
                                        } else if (rootRecoveries < 1) {
                                            rootRecoveries++
                                            restartLogin()
                                        } else error = "DION не завершил вход. Начните вход заново."
                                    }
                                    return true
                                }
                                val allowed = url.scheme == "https" && dionOrigins.any { it == "https://${url.host}" }
                                if (!allowed) error = "DION предложил неподдерживаемый переход. Начните вход заново."
                                return !allowed
                            }
                        }
                        // Do not change Compose state synchronously inside factory.
                        post { restartLogin() }
                    }
                })
            }
        }
    }
}

private val dionCookieLocations = dionOrigins + listOf("https://dion.vc/auth/", "https://api.dion.vc/platform/v1/auth/refresh/web")

private fun deleteDionCookies(completion: (() -> Unit)?) {
    val manager = CookieManager.getInstance()
    val names = (listOf("vc-access-token", "vc-refresh-token") + dionCookieLocations.flatMap { location ->
        manager.getCookie(location).orEmpty().split(';').map { it.trim().substringBefore('=') }.filter { it.isNotEmpty() }
    }).distinct().take(64)
    val paths = listOf("/", "/auth", "/auth/", "/platform", "/platform/v1/auth", "/platform/v1/auth/refresh")
    val operations = dionOrigins.flatMap { origin ->
        val host = java.net.URI(origin).host
        val domains = listOf("", "; Domain=.dion.vc", "; Domain=.$host").distinct()
        names.flatMap { name -> paths.flatMap { path -> domains.map { domain ->
            origin to "$name=; Max-Age=0; Path=$path; Secure$domain"
        } } }
    }
    val pending = AtomicInteger(operations.size)
    operations.forEach { (origin, deletion) ->
        manager.setCookie(origin, deletion) {
            if (pending.decrementAndGet() == 0) completion?.invoke()
        }
    }
}

private suspend fun awaitDionCookieReset() = suspendCancellableCoroutine<Unit> { continuation ->
    deleteDionCookies { if (continuation.isActive) continuation.resume(Unit) }
}

internal fun clearDionCookies() { deleteDionCookies(null) }

private suspend fun evaluateDionFlag(view: WebView, script: String): Boolean = withTimeoutOrNull(1500) {
    suspendCancellableCoroutine<Boolean> { continuation ->
        view.evaluateJavascript(script) { if (continuation.isActive) continuation.resume(it == "true") }
    }
} ?: false
