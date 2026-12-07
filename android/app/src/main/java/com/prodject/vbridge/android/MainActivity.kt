package com.prodject.vbridge.android

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.ClipData
import androidx.core.content.FileProvider
import android.net.VpnService
import android.net.Uri
import android.provider.Settings
import android.os.Build
import android.os.Bundle
import android.webkit.CookieManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.prodject.vbridge.core.mobile.Mobile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job

class MainActivity : ComponentActivity() {
    private val incoming = MutableStateFlow<String?>(null)
    private val nearby by lazy { NearbyShare(this) }
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(portraitDisplayContext(newBase))
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        incoming.value = intent?.dataString
        setContent { ConnectorApp() }
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); incoming.value = intent.dataString }
    override fun onStart() { super.onStart(); nearby.start() }
    override fun onStop() { nearby.stop(); super.onStop() }
    override fun onDestroy() { nearby.close(); super.onDestroy() }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable private fun ConnectorApp() {
        val store = remember { ClientStore(this) }
        var profiles by remember { mutableStateOf<List<ClientProfile>>(emptyList()) }
        var selected by remember { mutableStateOf("") }
        var theme by remember { mutableStateOf(store.theme()) }
        var loadError by remember { mutableStateOf<String?>(null) }
        fun reload() { runCatching { profiles = store.profiles(); selected = store.selectedId() }.onFailure { loadError = "Не удалось открыть хранилище клиентов" } }
        DisposableEffect(Unit) {
            nearby.importProfile = { config -> store.save(config); reload() }
            onDispose { nearby.importProfile = null }
        }
        LaunchedEffect(Unit) { reload() }
        val state by ConnectorState.state.collectAsStateWithLifecycle()
        val logs by ConnectorState.logs.collectAsStateWithLifecycle()
        val link by incoming.collectAsStateWithLifecycle()
        val dark = theme == "dark" || theme == "system" && isSystemInDarkTheme()
        val scope = rememberCoroutineScope()
        val snackbar = remember { SnackbarHostState() }
        var tab by remember { mutableIntStateOf(0) }
        var importing by remember { mutableStateOf(false) }
        var raw by remember { mutableStateOf("") }
        var editor by remember { mutableStateOf<JSONObject?>(null) }
        var editId by remember { mutableStateOf<String?>(null) }
        var settings by remember { mutableStateOf(false) }
        var login by remember { mutableStateOf(false) }
        var dionLogin by remember { mutableStateOf(false) }
        var dionClearing by remember { mutableStateOf(false) }
        var hasDion by remember { mutableStateOf(runCatching { store.dion().isNotBlank() }.getOrDefault(false)) }
        var about by remember { mutableStateOf(false) }
        var showNearby by remember { mutableStateOf(false) }
        var hasAccount by remember { mutableStateOf(runCatching { store.cookie().isNotBlank() }.getOrDefault(false)) }
        var pendingConnect by remember { mutableStateOf<String?>(null) }
        var exported by remember { mutableStateOf<String?>(null) }
        var delete by remember { mutableStateOf<ClientProfile?>(null) }
        var availableUpdate by remember { mutableStateOf<AndroidUpdate?>(null) }
        var checkingUpdate by remember { mutableStateOf(false) }
        var downloadingUpdate by remember { mutableStateOf(false) }
        var updateProgress by remember { mutableIntStateOf(0) }
        var updateDownloadJob by remember { mutableStateOf<Job?>(null) }
        var pendingInstallPath by rememberSaveable { mutableStateOf<String?>(null) }
        val busy = state.phase == ConnectionPhase.CONNECTING || state.phase == ConnectionPhase.CONNECTED
        fun notify(message: String) { scope.launch { snackbar.showSnackbar(message) } }
        fun checkUpdates(manual: Boolean) {
            if (checkingUpdate || downloadingUpdate) return
            checkingUpdate = true
            scope.launch {
                try {
                    val update = withContext(Dispatchers.IO) { AppUpdates.findUpdate() }
                    availableUpdate = update
                    if (manual && update == null) notify("Установлена последняя доступная версия")
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    if (manual) notify(e.message?.take(180) ?: "Не удалось проверить обновления")
                    ConnectorState.log("Не удалось проверить обновления на GitHub")
                } finally { checkingUpdate = false }
            }
        }
        fun launchInstaller(path: String) {
            runCatching { startActivity(AppUpdates.installIntent(this@MainActivity, File(path))) }
                .onFailure { notify(it.message?.take(180) ?: "Не удалось открыть установщик APK") }
        }
        val installPermission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            val path = pendingInstallPath
            pendingInstallPath = null
            if (packageManager.canRequestPackageInstalls() && path != null) launchInstaller(path)
            else notify("Разрешите VBridge устанавливать обновления и повторите попытку")
        }
        LaunchedEffect(Unit) { checkUpdates(manual = false) }
        fun importText(value: String) {
            scope.launch {
                try {
                    val parsed = withContext(Dispatchers.Default) { Mobile.importProfile(value) }
                    editor = JSONObject(parsed); editId = null; importing = false; raw = ""
                } catch (_: Exception) { notify("Не удалось прочитать клиент. Поддерживаются ссылки SRTP (vkturnproxy://, vbridge://), CSQTT и JSON-файлы") }
            }
        }
        fun launchConnection(id: String) {
            val intent = Intent(this@MainActivity, ConnectorVpnService::class.java).setAction(ConnectorVpnService.CONNECT).putExtra(ConnectorVpnService.CLIENT_ID, id)
            ContextCompat.startForegroundService(this@MainActivity, intent)
        }
        val permission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            val id = pendingConnect; pendingConnect = null
            if (result.resultCode == RESULT_OK && id != null) launchConnection(id) else notify("Для подключения нужно разрешить VPN")
        }
        val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
        LaunchedEffect(state.phase) { if (state.phase == ConnectionPhase.CONNECTED && Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS) }
        fun connect(id: String) {
            val consent = VpnService.prepare(this@MainActivity)
            if (consent == null) launchConnection(id) else { pendingConnect = id; permission.launch(consent) }
        }
        fun stop() { startService(Intent(this@MainActivity, ConnectorVpnService::class.java).setAction(ConnectorVpnService.STOP)) }
        val file = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) scope.launch {
                try {
                    val contents = withContext(Dispatchers.IO) { contentResolver.openInputStream(uri)?.use { input ->
                        val buffer = ByteArray(65537); var size = 0
                        while (size < buffer.size) { val n = input.read(buffer, size, buffer.size - size); if (n < 0) break; size += n }
                        require(size <= 65536); buffer.copyOf(size).toString(Charsets.UTF_8)
                    } ?: error("File unavailable") }
                    importText(contents)
                } catch (_: Exception) { notify("Не удалось прочитать файл. Максимальный размер — 64 КБ") }
            }
        }
        val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
            val config = exported; exported = null
            if (uri != null && config != null) scope.launch {
                runCatching { withContext(Dispatchers.IO) { contentResolver.openOutputStream(uri)?.use { it.write(config.toByteArray()) } ?: error("Export failed") } }
                    .onSuccess { notify("Клиент сохранён. Файл содержит пароль — храните его приватно") }
                    .onFailure { notify("Не удалось сохранить файл") }
            }
        }
        val qr = rememberLauncherForActivityResult(ScanContract()) { result -> result.contents?.let { importText(it) } }
        LaunchedEffect(link) { link?.let { importText(it); incoming.value = null } }
        LaunchedEffect(loadError) { loadError?.let { snackbar.showSnackbar(it) } }
        val current = profiles.firstOrNull { it.id == (if (busy) state.clientId else selected) } ?: profiles.firstOrNull()
        val colors = if (dark) darkColorScheme(primary = Color(0xFFBFA8FF), onPrimary = Color(0xFF352454),
            background = Color(0xFF121118), surface = Color(0xFF1E1C27), surfaceContainer = Color(0xFF292532), onSurface = Color(0xFFEAE3F3),
            secondaryContainer = Color(0xFF352C48), onSecondaryContainer = Color(0xFFE2D4FF))
        else lightColorScheme(primary = Color(0xFF7950C8), onPrimary = Color.White, background = Color(0xFFF7F5FB),
            surface = Color.White, surfaceContainer = Color(0xFFEFEAF7), onSurface = Color(0xFF241E30),
            secondaryContainer = Color(0xFFE9DDFB), onSecondaryContainer = Color(0xFF4F3379))
        SideEffect {
            WindowCompat.getInsetsController(window, window.decorView).apply {
                isAppearanceLightStatusBars = !dark
                isAppearanceLightNavigationBars = !dark
            }
        }
        MaterialTheme(colorScheme = colors, typography = Typography()) {
            PortraitDisplay {
                val display = LocalConnectorDisplay.current
                Scaffold(containerColor = colors.background, contentWindowInsets = WindowInsets.safeDrawing,
                    snackbarHost = { SnackbarHost(snackbar) }, bottomBar = {
                    NavigationBar(containerColor = colors.surface, tonalElevation = 0.dp,
                        modifier = Modifier.heightIn(min = if (display.largePortrait) 88.dp else 80.dp)) {
                        listOf("Подключение" to Icons.Rounded.PowerSettingsNew, "Клиенты" to Icons.Rounded.Dns, "Журнал" to Icons.AutoMirrored.Rounded.Notes)
                            .forEachIndexed { index, item -> NavigationBarItem(selected = tab == index, onClick = { tab = index },
                                icon = { Icon(item.second, item.first, Modifier.size(if (display.largePortrait) 28.dp else 24.dp)) },
                                label = { Text(item.first, fontSize = if (display.largePortrait) 13.sp else 11.sp, maxLines = 1) }) }
                    }
                }) { padding ->
                    Column(Modifier.fillMaxSize().padding(padding)) {
                        Row(Modifier.fillMaxWidth().padding(horizontal = display.horizontalPadding, vertical = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                            Image(painterResource(R.drawable.vbridge_logo), null, Modifier.size(42.dp).clip(RoundedCornerShape(12.dp)))
                            Column(Modifier.padding(start = 11.dp).weight(1f)) {
                                Text("VBridge", fontSize = 20.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.5).sp)
                                Text("C O N N E C T O R", fontSize = 9.sp, color = colors.onSurfaceVariant)
                            }
                            IconButton(onClick = { showNearby = true }, modifier = Modifier.size(if (display.largePortrait) 64.dp else 48.dp)) { Icon(Icons.Rounded.Wifi, "VBridge Share") }
                            IconButton(onClick = { settings = true }, modifier = Modifier.size(if (display.largePortrait) 64.dp else 48.dp)) { Icon(Icons.Rounded.Tune, "Настройки") }
                        }
                        when (tab) {
                            0 -> HomeScreen(state, current, onConnect = { if (busy) stop() else current?.let { connect(it.id) } ?: run { importing = true } },
                                onClients = { if (profiles.isEmpty()) importing = true else tab = 1 }, onAdd = { importing = true })
                            1 -> ClientsScreen(profiles, selected, state, onSelect = { id -> store.select(id); reload() }, onAdd = { importing = true },
                                onEdit = { p -> if (state.clientId == p.id && busy) notify("Сначала отключите этого клиента") else { editId = p.id; editor = JSONObject(p.config) } }, onDelete = { delete = it },
                                onExport = { p -> exported = p.config; export.launch("vbridge-client.json") })
                            else -> LogsScreen(logs, onClear = ConnectorState::clearLogs, onExport = {
                                val snapshot = logs.toList()
                                scope.launch {
                                    try {
                                        val file = withContext(Dispatchers.IO) {
                                            val directory = File(cacheDir, "logs").apply { check(mkdirs() || isDirectory) }
                                            File(directory, "vbridge-${BuildConfig.VERSION_NAME}-${System.currentTimeMillis()}-logs.txt").apply {
                                                writeText(buildString {
                                                    appendLine("VBridge Android ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
                                                    appendLine("Android ${Build.VERSION.RELEASE}, SDK ${Build.VERSION.SDK_INT}; ${Build.MANUFACTURER} ${Build.MODEL}")
                                                    appendLine("Timezone: ${java.util.TimeZone.getDefault().id}")
                                                    snapshot.forEach { appendLine("[${SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.ROOT).format(Date(it.time))}] ${it.message}") }
                                                })
                                            }
                                        }
                                        val uri = FileProvider.getUriForFile(this@MainActivity, "$packageName.updates", file)
                                        val share = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, uri)
                                            .apply { clipData = ClipData.newRawUri("VBridge logs", uri); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                                        startActivity(Intent.createChooser(share, "Экспорт журнала VBridge"))
                                    } catch (e: Exception) { if (e is CancellationException) throw e; notify("Не удалось экспортировать журнал") }
                                }
                            })
                        }
                    }
                }
            }
            if (importing) ModalBottomSheet(onDismissRequest = { importing = false; raw = "" }, containerColor = colors.surface) {
                val clipboard = getSystemService(android.content.ClipboardManager::class.java)
                Column(Modifier.padding(horizontal = 24.dp).padding(bottom = 32.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    Text("Добавить клиента", fontSize = 26.sp, fontWeight = FontWeight.Bold)
                    Text("Отсканируйте QR-код или вставьте ссылку, которую вам прислал владелец сервера.", color = colors.onSurfaceVariant)
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        ImportOption("QR-код", Icons.Rounded.QrCodeScanner, Modifier.weight(1f)) { qr.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setBeepEnabled(false).setOrientationLocked(false).setPrompt("QR-код клиента SRTP / CSQTT")) }
                        ImportOption("Из файла", Icons.Rounded.UploadFile, Modifier.weight(1f)) { file.launch(arrayOf("application/json", "text/*", "application/octet-stream")) }
                    }
                    OutlinedTextField(value = raw, onValueChange = { if (it.length <= 65536) raw = it }, label = { Text("Ссылка SRTP / CSQTT или JSON") }, modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(16.dp), minLines = 2, maxLines = 4)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextButton(onClick = { raw = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(this@MainActivity)?.toString()?.take(65536).orEmpty() }) { Icon(Icons.Rounded.ContentPaste, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Вставить") }
                        Button(onClick = { importText(raw) }, enabled = raw.isNotBlank()) { Text("Продолжить"); Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(18.dp)) }
                    }
                    HorizontalDivider()
                    TextButton(onClick = { editId = null; editor = JSONObject().put("name", "Мой клиент").put("port", 46000).put("workers", 20); importing = false }) { Text("Добавить вручную") }
                }
            }
            editor?.let { config -> ClientEditor(config, onDismiss = { editor = null }, onSave = { updated ->
                scope.launch {
                    try { val parsed = withContext(Dispatchers.Default) { Mobile.importProfile(updated.toString()) }; store.save(parsed, editId ?: java.util.UUID.randomUUID().toString()); reload(); editor = null; tab = 1; notify("Клиент сохранён") }
                    catch (e: Exception) { notify(e.message?.take(180) ?: "Проверьте данные клиента") }
                }
            }) }
            delete?.let { p -> AlertDialog(onDismissRequest = { delete = null }, title = { Text("Удалить клиента?") }, text = { Text("${p.name} будет удалён с этого устройства.") },
                confirmButton = { TextButton(onClick = { if (state.clientId == p.id && busy) stop(); store.delete(p.id); reload(); delete = null }) { Text("Удалить") } },
                dismissButton = { TextButton(onClick = { delete = null }) { Text("Отмена") } }) }
            if (settings) ModalBottomSheet(onDismissRequest = { settings = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = colors.surface) {
                Column(Modifier.padding(horizontal = 24.dp).padding(bottom = 36.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    Text("Настройки", fontSize = 26.sp, fontWeight = FontWeight.Bold)
                    Text("Оформление", fontWeight = FontWeight.Medium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf("system" to "Авто", "light" to "Светлое", "dark" to "Тёмное").forEach { (value, label) ->
                            FilterChip(selected = theme == value, onClick = { theme = value; store.setTheme(value) }, label = { Text(label) })
                        }
                    }
                    HorizontalDivider()
                    OutlinedButton(onClick = { checkUpdates(manual = true) }, enabled = !checkingUpdate && !downloadingUpdate,
                        modifier = Modifier.fillMaxWidth()) {
                        Text(if (checkingUpdate) "Проверяем обновления…" else "Проверить обновления")
                    }
                    HorizontalDivider()
                    Text("Аккаунт VK", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                    Text(if (hasAccount) "Аккаунт сохранён на этом устройстве." else "Вход нужен, если владелец звонка запретил анонимные подключения.", color = colors.onSurfaceVariant)
                    if (hasAccount) OutlinedButton(onClick = { store.setCookie(""); CookieManager.getInstance().removeAllCookies(null); hasAccount = false }) { Text("Выйти из VK") }
                    else Button(onClick = { settings = false; login = true }) { Text("Войти в VK") }
                    HorizontalDivider()
                    Text("DION Authorization", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                    Text(if (hasDion) "Аккаунт DION сохранён на этом устройстве." else "Войдите для создания звонков. VPN присоединяется отдельным гостем.", color = colors.onSurfaceVariant)
                    if (hasDion) OutlinedButton(onClick = {
                        if (busy && profiles.firstOrNull { it.id == state.clientId }?.usesDION == true) stop()
                        store.setDion(""); clearDionCookies(); hasDion = false; dionClearing = true
                        scope.launch {
                            try { withContext(Dispatchers.IO) { Mobile.clearDIONAuthorization() } }
                            finally { dionClearing = false }
                        }
                    }) { Text("Выйти из DION") }
                    else Button(onClick = { settings = false; dionLogin = true }, enabled = !busy && !dionClearing) { Text("Войти в DION") }
                    if (busy && !hasDion) Text("Отключите VPN перед авторизацией DION", fontSize = 12.sp)
                    HorizontalDivider()
                    OutlinedButton(onClick = { settings = false; about = true }, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Rounded.Info, null, Modifier.size(20.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("О приложении")
                    }
                }
            }
            availableUpdate?.takeIf { !dionLogin && !login }?.let { update ->
                AlertDialog(onDismissRequest = { updateDownloadJob?.cancel(); availableUpdate = null },
                    title = { Text("Доступна VBridge ${update.version}") },
                    text = {
                        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            Text(if (downloadingUpdate) "Скачивание обновления: $updateProgress%" else "Скачать новый APK с GitHub и обновить приложение?")
                            if (downloadingUpdate) LinearProgressIndicator(progress = { updateProgress / 100f }, modifier = Modifier.fillMaxWidth())
                        }
                    },
                    confirmButton = {
                        TextButton(enabled = !downloadingUpdate, onClick = {
                            downloadingUpdate = true; updateProgress = 0; pendingInstallPath = null
                            updateDownloadJob = scope.launch {
                                try {
                                    val apk = withContext(Dispatchers.IO) {
                                        AppUpdates.download(this@MainActivity, update) { value ->
                                            withContext(Dispatchers.Main) { updateProgress = value }
                                        }
                                    }
                                    availableUpdate = null
                                    if (packageManager.canRequestPackageInstalls()) launchInstaller(apk.absolutePath)
                                    else {
                                        pendingInstallPath = apk.absolutePath
                                        installPermission.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                                    }
                                } catch (e: Exception) {
                                    if (e is CancellationException) throw e
                                    pendingInstallPath = null
                                    notify(e.message?.take(200) ?: "Не удалось скачать обновление")
                                } finally { downloadingUpdate = false }
                            }
                        }) { Text(if (downloadingUpdate) "Скачиваем…" else "Скачать и обновить") }
                    },
                    dismissButton = { TextButton(onClick = { updateDownloadJob?.cancel(); availableUpdate = null }) { Text(if (downloadingUpdate) "Отмена" else "Позже") } })
            }
            if (about) AboutScreen(onDismiss = { about = false })
            if (dionLogin) DionLogin(onDismiss = { dionLogin = false }, onComplete = { record ->
                store.setDion(record); hasDion = true; dionLogin = false; notify("Аккаунт DION сохранён")
            })
            if (login) VkLogin(onDismiss = { login = false }, onComplete = { cookie -> store.setCookie(cookie); hasAccount = true; login = false; notify("Аккаунт VK сохранён") })
            if (showNearby) NearbyShareView(nearby, current?.takeIf { it.mode == "SRTP" }) { nearby.clear(); showNearby = false }
            NearbyShareAlerts(nearby)
        }
    }
}
