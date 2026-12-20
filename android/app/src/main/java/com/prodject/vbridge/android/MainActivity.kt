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
import androidx.compose.foundation.selection.selectable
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
        super.attachBaseContext(portraitDisplayContext(AppLanguage.wrap(newBase)))
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) incoming.value = intent?.dataString
        setContent { ConnectorApp() }
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); incoming.value = intent.dataString }
    override fun onStart() { super.onStart(); nearby.start() }
    override fun onStop() { nearby.stop(); super.onStop() }
    override fun onDestroy() { nearby.close(); super.onDestroy() }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable private fun ConnectorApp() {
        val store = remember { ClientStore.get(this) }
        var profiles by remember { mutableStateOf<List<ClientProfile>>(emptyList()) }
        var subscriptions by remember { mutableStateOf<List<ClientSubscriptionRecord>>(emptyList()) }
        var subscriptionBusy by remember { mutableStateOf<String?>(null) }
        var subscriptionErrors by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
        var deleteSubscription by remember { mutableStateOf<ClientSubscriptionRecord?>(null) }
        var selected by remember { mutableStateOf("") }
        val multiLinkSelection = remember { MultiLinkSelection() }
        var automaticSubscriptions by remember { mutableStateOf<Set<String>>(emptySet()) }
        var theme by remember { mutableStateOf(store.theme()) }
        var loadError by remember { mutableStateOf<String?>(null) }
        fun reload() { runCatching { profiles = store.profiles(); selected = store.selectedId(); subscriptions = store.subscriptions(); automaticSubscriptions = store.automaticSubscriptions() }.onFailure { loadError = appText(R.string.vault_open_failed) } }
        DisposableEffect(Unit) {
            nearby.importProfile = { config -> store.save(config); reload() }
            onDispose { nearby.importProfile = null }
        }
        LaunchedEffect(Unit) {
            reload()
            for (record in runCatching { store.subscriptions() }.getOrDefault(emptyList())) {
                if (subscriptionBusy != null) break
                subscriptionBusy = record.id
                try {
                    SubscriptionClient.update(store, record.url, record.etag, record.id)
                    reload()
                    subscriptionErrors = subscriptionErrors - record.id
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    subscriptionErrors = subscriptionErrors + (record.id to SubscriptionClient.message(e))
                } finally { subscriptionBusy = null }
            }
        }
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
        LaunchedEffect(busy, state.clientId) { if (busy) multiLinkSelection.cancel(); reload() }
        fun notify(message: String) { scope.launch { snackbar.showSnackbar(message) } }
        fun checkUpdates(manual: Boolean) {
            if (checkingUpdate || downloadingUpdate) return
            checkingUpdate = true
            scope.launch {
                try {
                    val update = withContext(Dispatchers.IO) { AppUpdates.findUpdate() }
                    availableUpdate = update
                    if (manual && update == null) notify(appText(R.string.update_latest))
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    if (manual) notify(e.message?.take(180) ?: appText(R.string.update_check_failed))
                    ConnectorState.log(appText(R.string.update_github_check_failed))
                } finally { checkingUpdate = false }
            }
        }
        fun launchInstaller(path: String) {
            runCatching { startActivity(AppUpdates.installIntent(this@MainActivity, File(path))) }
                .onFailure { notify(it.message?.take(180) ?: appText(R.string.update_installer_failed)) }
        }
        val installPermission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            val path = pendingInstallPath
            pendingInstallPath = null
            if (packageManager.canRequestPackageInstalls() && path != null) launchInstaller(path)
            else notify(appText(R.string.update_permission))
        }
        LaunchedEffect(Unit) { checkUpdates(manual = false) }
        fun importText(value: String) {
            if (SubscriptionClient.isURL(value)) {
                if (subscriptionBusy != null) { notify(appText(R.string.multilink_busy)); return }
                subscriptionBusy = "import"
                scope.launch {
                    try {
                        SubscriptionClient.update(store, value)
                        reload(); importing = false; raw = ""; tab = 2
                        notify(appText(R.string.multilink_imported))
                    } catch (e: Exception) {
                        if (e is CancellationException) throw e
                        notify(SubscriptionClient.message(e))
                    } finally { subscriptionBusy = null }
                }
                return
            }
            scope.launch {
                try {
                    val parsed = withContext(Dispatchers.Default) { Mobile.importProfile(value) }
                    editor = JSONObject(parsed); editId = null; importing = false; raw = ""
                } catch (_: Exception) { notify(appText(R.string.import_failed)) }
            }
        }
        fun launchConnection(id: String) {
            val intent = Intent(this@MainActivity, ConnectorVpnService::class.java).setAction(ConnectorVpnService.CONNECT).putExtra(ConnectorVpnService.CLIENT_ID, id)
            ContextCompat.startForegroundService(this@MainActivity, intent)
        }
        val permission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            val id = pendingConnect; pendingConnect = null
            if (result.resultCode == RESULT_OK && id != null) launchConnection(id) else notify(appText(R.string.vpn_permission))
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
                } catch (_: Exception) { notify(appText(R.string.import_file_failed)) }
            }
        }
        val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
            val config = exported; exported = null
            if (uri != null && config != null) scope.launch {
                runCatching { withContext(Dispatchers.IO) { contentResolver.openOutputStream(uri)?.use { it.write(config.toByteArray()) } ?: error("Export failed") } }
                    .onSuccess { notify(appText(R.string.export_secret_notice)) }
                    .onFailure { notify(appText(R.string.file_save_failed)) }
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
                        listOf(appText(R.string.connection_tab) to Icons.Rounded.PowerSettingsNew, appText(R.string.clients_tab) to Icons.Rounded.Dns, appText(R.string.multilinks_title) to Icons.Rounded.Link, appText(R.string.logs_tab) to Icons.AutoMirrored.Rounded.Notes)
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
                            IconButton(onClick = { settings = true }, modifier = Modifier.size(if (display.largePortrait) 64.dp else 48.dp)) { Icon(Icons.Rounded.Tune, appText(R.string.settings_title)) }
                        }
                        when (tab) {
                            0 -> HomeScreen(state, current, onConnect = { if (busy) stop() else current?.let { connect(it.id) } ?: run { importing = true } },
                                onClients = { if (profiles.isEmpty()) importing = true else tab = 1 }, onAdd = { importing = true }, multiLink = {
                                    current?.takeIf { it.subscriptionId != null }?.let { profile ->
                                        MultiLinkServerPicker(profile, profiles.filter { it.subscriptionId == profile.subscriptionId },
                                            profile.subscriptionId in automaticSubscriptions, multiLinkSelection, busy,
                                            onAutomatic = { runCatching { store.setAutomatic(profile.subscriptionId!!, true); reload() }.onFailure { notify(appText(R.string.client_save_failed)) } },
                                            onSelect = { p -> runCatching { store.selectManual(p.id); reload() }.onFailure { notify(appText(R.string.client_save_failed)) } },
                                            onRefresh = { scope.launch { multiLinkSelection.refresh(profiles.filter { it.subscriptionId == profile.subscriptionId }, force = true) } })
                                    }
                                })
                            1 -> ClientsScreen(profiles, selected, state, onSelect = { id ->
                                if (busy) notify(appText(R.string.client_disconnect_first))
                                else runCatching { store.selectManual(id); reload() }
                                    .onFailure { notify(appText(R.string.client_save_failed)) }
                            }, onAdd = { importing = true },
                                onEdit = { p -> if (p.subscriptionId != null) { tab = 2; notify(appText(R.string.multilink_managed_hint)) } else if (state.clientId == p.id && busy) notify(appText(R.string.client_disconnect_first)) else { editId = p.id; editor = JSONObject(p.config) } }, onDelete = { p -> if (p.subscriptionId != null) deleteSubscription = subscriptions.firstOrNull { it.id == p.subscriptionId } else delete = p },
                                onExport = { p -> exported = p.config; export.launch("vbridge-client.json") })
                            2 -> MultiLinksScreen(subscriptions, profiles, subscriptionBusy, subscriptionErrors,
                                onAdd = { importing = true }, onRefresh = { record ->
                                    if (subscriptionBusy == null) {
                                        subscriptionBusy = record.id
                                        scope.launch {
                                            try {
                                                SubscriptionClient.update(store, record.url, record.etag, record.id)
                                                reload(); subscriptionErrors = subscriptionErrors - record.id
                                                notify(appText(R.string.multilink_updated))
                                            } catch (e: Exception) {
                                                if (e is CancellationException) throw e
                                                subscriptionErrors = subscriptionErrors + (record.id to SubscriptionClient.message(e))
                                            } finally { subscriptionBusy = null }
                                        }
                                    }
                                }, onRemove = { deleteSubscription = it }, onCopy = { url ->
                                    val clip = ClipData.newPlainText("Multi-Link", url)
                                    clip.description.extras = android.os.PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
                                    getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(clip)
                                })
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
                                        startActivity(Intent.createChooser(share, appText(R.string.logs_export_title)))
                                    } catch (e: Exception) { if (e is CancellationException) throw e; notify(appText(R.string.logs_export_failed)) }
                                }
                            })
                        }
                    }
                }
            }
            if (importing) ModalBottomSheet(onDismissRequest = { importing = false; raw = "" }, containerColor = colors.surface) {
                val clipboard = getSystemService(android.content.ClipboardManager::class.java)
                Column(Modifier.padding(horizontal = 24.dp).padding(bottom = 32.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    Text(appText(R.string.client_add), fontSize = 26.sp, fontWeight = FontWeight.Bold)
                    Text(appText(R.string.multilink_import_hint), color = colors.onSurfaceVariant)
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        ImportOption(appText(R.string.qr_code), Icons.Rounded.QrCodeScanner, Modifier.weight(1f)) { qr.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setBeepEnabled(false).setOrientationLocked(false).setPrompt(appText(R.string.qr_scan_prompt))) }
                        ImportOption(appText(R.string.import_file), Icons.Rounded.UploadFile, Modifier.weight(1f)) { file.launch(arrayOf("application/json", "text/*", "application/octet-stream")) }
                    }
                    OutlinedTextField(value = raw, onValueChange = { if (it.length <= 65536) raw = it }, label = { Text(appText(R.string.import_link_label)) }, modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(16.dp), minLines = 2, maxLines = 4)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextButton(onClick = { raw = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(this@MainActivity)?.toString()?.take(65536).orEmpty() }) { Icon(Icons.Rounded.ContentPaste, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text(appText(R.string.paste)) }
                        Button(onClick = { importText(raw) }, enabled = raw.isNotBlank() && subscriptionBusy == null) { Text(appText(R.string.continue_action)); Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(18.dp)) }
                    }
                    HorizontalDivider()
                    TextButton(onClick = { editId = null; editor = JSONObject().put("name", appText(R.string.client_default_name)).put("port", 46000).put("workers", 20); importing = false }) { Text(appText(R.string.client_add_manual)) }
                }
            }
            editor?.let { config -> ClientEditor(config, onDismiss = { editor = null }, onSave = { updated ->
                scope.launch {
                    try { val parsed = withContext(Dispatchers.Default) { Mobile.importProfile(updated.toString()) }; store.save(parsed, editId ?: java.util.UUID.randomUUID().toString()); reload(); editor = null; tab = 1; notify(appText(R.string.client_saved)) }
                    catch (e: Exception) { notify(e.message?.let(::coreMessage)?.take(180) ?: appText(R.string.client_check_data)) }
                }
            }) }
            delete?.let { p -> AlertDialog(onDismissRequest = { delete = null }, title = { Text(appText(R.string.client_delete_title)) }, text = { Text(appText(R.string.client_delete_message, p.name)) },
                confirmButton = { TextButton(onClick = { if (state.clientId == p.id && busy) stop(); store.delete(p.id); reload(); delete = null }) { Text(appText(R.string.delete_action)) } },
                dismissButton = { TextButton(onClick = { delete = null }) { Text(appText(R.string.cancel_action)) } }) }
            deleteSubscription?.let { record ->
                AlertDialog(onDismissRequest = { deleteSubscription = null },
                    title = { Text(appText(R.string.multilink_remove_title)) }, text = { Text(appText(R.string.multilink_remove_message)) },
                    confirmButton = { TextButton(onClick = {
                        runCatching { store.removeSubscription(record.id); reload(); subscriptionErrors = subscriptionErrors - record.id }
                            .onFailure { notify(appText(R.string.client_save_failed)) }
                        deleteSubscription = null
                    }) { Text(appText(R.string.delete_action)) } },
                    dismissButton = { TextButton(onClick = { deleteSubscription = null }) { Text(appText(R.string.cancel_action)) } })
            }
            if (settings) ModalBottomSheet(onDismissRequest = { settings = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = colors.surface) {
                Column(Modifier.padding(horizontal = 24.dp).padding(bottom = 36.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    Text(appText(R.string.settings_title), fontSize = 26.sp, fontWeight = FontWeight.Bold)
                    Text(appText(R.string.language_title), fontWeight = FontWeight.Medium)
                    Column {
                        listOf("system" to appText(R.string.language_system), "ru" to "Русский", "en" to "English").forEach { (value, label) ->
                            Row(Modifier.fillMaxWidth().selectable(
                                selected = AppLanguage.selection(this@MainActivity) == value,
                                role = androidx.compose.ui.semantics.Role.RadioButton,
                                onClick = {
                                    if (AppLanguage.selection(this@MainActivity) != value) {
                                        AppLanguage.set(this@MainActivity, value)
                                        recreate()
                                    }
                                }
                            ).padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                                RadioButton(selected = AppLanguage.selection(this@MainActivity) == value, onClick = null)
                                Text(label, modifier = Modifier.padding(start = 12.dp))
                            }
                        }
                    }
                    HorizontalDivider()
                    Text(appText(R.string.appearance), fontWeight = FontWeight.Medium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf("system" to appText(R.string.theme_auto), "light" to appText(R.string.theme_light), "dark" to appText(R.string.theme_dark)).forEach { (value, label) ->
                            FilterChip(selected = theme == value, onClick = { theme = value; store.setTheme(value) }, label = { Text(label) })
                        }
                    }
                    HorizontalDivider()
                    OutlinedButton(onClick = { checkUpdates(manual = true) }, enabled = !checkingUpdate && !downloadingUpdate,
                        modifier = Modifier.fillMaxWidth()) {
                        Text(if (checkingUpdate) appText(R.string.update_checking) else appText(R.string.update_check))
                    }
                    HorizontalDivider()
                    Text(appText(R.string.vk_account), fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                    Text(if (hasAccount) appText(R.string.vk_account_saved_hint) else appText(R.string.vk_account_required), color = colors.onSurfaceVariant)
                    if (hasAccount) OutlinedButton(onClick = { store.setCookie(""); CookieManager.getInstance().removeAllCookies(null); hasAccount = false }) { Text(appText(R.string.vk_sign_out)) }
                    else Button(onClick = { settings = false; login = true }) { Text(appText(R.string.vk_sign_in)) }
                    HorizontalDivider()
                    Text("DION Authorization", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                    Text(if (hasDion) appText(R.string.dion_account_saved_hint) else appText(R.string.dion_account_required), color = colors.onSurfaceVariant)
                    if (hasDion) OutlinedButton(onClick = {
                        if (busy && profiles.firstOrNull { it.id == state.clientId }?.usesDION == true) stop()
                        store.setDion(""); clearDionCookies(); hasDion = false; dionClearing = true
                        scope.launch {
                            try { withContext(Dispatchers.IO) { Mobile.clearDIONAuthorization() } }
                            finally { dionClearing = false }
                        }
                    }) { Text(appText(R.string.dion_sign_out)) }
                    else Button(onClick = { settings = false; dionLogin = true }, enabled = !busy && !dionClearing) { Text(appText(R.string.dion_sign_in)) }
                    if (busy && !hasDion) Text(appText(R.string.dion_disconnect_first), fontSize = 12.sp)
                    HorizontalDivider()
                    OutlinedButton(onClick = { settings = false; about = true }, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Rounded.Info, null, Modifier.size(20.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(appText(R.string.about_title))
                    }
                }
            }
            availableUpdate?.takeIf { !dionLogin && !login }?.let { update ->
                AlertDialog(onDismissRequest = { updateDownloadJob?.cancel(); availableUpdate = null },
                    title = { Text(appText(R.string.update_available, update.version)) },
                    text = {
                        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            Text(if (downloadingUpdate) appText(R.string.update_progress, updateProgress) else appText(R.string.update_prompt))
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
                                    notify(e.message?.take(200) ?: appText(R.string.update_download_failed))
                                } finally { downloadingUpdate = false }
                            }
                        }) { Text(if (downloadingUpdate) appText(R.string.update_downloading) else appText(R.string.update_download_install)) }
                    },
                    dismissButton = { TextButton(onClick = { updateDownloadJob?.cancel(); availableUpdate = null }) { Text(if (downloadingUpdate) appText(R.string.cancel_action) else appText(R.string.later)) } })
            }
            if (about) AboutScreen(onDismiss = { about = false })
            if (dionLogin) DionLogin(onDismiss = { dionLogin = false }, onComplete = { record ->
                store.setDion(record); hasDion = true; dionLogin = false; notify(appText(R.string.dion_account_saved))
            })
            if (login) VkLogin(onDismiss = { login = false }, onComplete = { cookie -> store.setCookie(cookie); hasAccount = true; login = false; notify(appText(R.string.vk_account_saved)) })
            if (showNearby) NearbyShareView(nearby, current?.takeIf { it.mode == "SRTP" }) { nearby.clear(); showNearby = false }
            NearbyShareAlerts(nearby)
        }
    }
}
