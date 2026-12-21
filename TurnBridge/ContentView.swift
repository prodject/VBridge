import SwiftUI
import NetworkExtension
import UniformTypeIdentifiers
import WebKit
import WireGuardKitGo
#if canImport(WidgetKit)
import WidgetKit
#endif

struct SettingsSheet: Identifiable {
    let id = UUID()
    let profileID: UUID
    let isNew: Bool
}

private struct CSQTTAuthorizationRequest: Identifiable {
    let id = UUID()
    let profileID: UUID
    var requiresLinkToken = false
}

private struct ConnectionPingSample: Equatable {
    let name: String
    let latencyMs: Int?

    init(name: String, latencyMs: Int?) {
        self.name = name
        self.latencyMs = latencyMs
    }

    init(shared sample: VBridgePingSample) {
        self.name = sample.name
        self.latencyMs = sample.latencyMs
    }

    var dotColor: Color {
        guard let latencyMs else { return .gray.opacity(0.45) }
        switch latencyMs {
        case ..<30:
            return .green
        case ..<60:
            return .mint
        case ..<100:
            return .yellow
        case ..<150:
            return .orange
        default:
            return .red
        }
    }

    var dotCount: Int {
        guard let latencyMs else { return 0 }
        switch latencyMs {
        case ..<30:
            return 5
        case ..<60:
            return 4
        case ..<100:
            return 3
        case ..<150:
            return 2
        default:
            return 1
        }
    }

    var compactLatencyText: String {
        guard let latencyMs else { return "--" }
        return "\(latencyMs)ms"
    }

    var badgeText: String {
        switch name {
        case "Cloudflare":
            return "CF"
        case "Google":
            return "GO"
        case "Yandex":
            return "YN"
        default:
            return String(name.prefix(2)).uppercased()
        }
    }

    var sharedRepresentation: VBridgePingSample {
        VBridgePingSample(name: name, latencyMs: latencyMs)
    }

    static let targets: [(String, URL)] = [
        ("Cloudflare", URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!),
        ("Google", URL(string: "https://www.google.com/generate_204")!),
        ("Yandex", URL(string: "https://ya.ru")!)
    ]

    static let placeholderSamples: [ConnectionPingSample] = [
        ConnectionPingSample(name: "Cloudflare", latencyMs: 24),
        ConnectionPingSample(name: "Google", latencyMs: 41),
        ConnectionPingSample(name: "Yandex", latencyMs: 69)
    ]

    static func loadAll() async -> [ConnectionPingSample] {
        async let cloudflare = pingLatency(for: targets[0].1)
        async let google = pingLatency(for: targets[1].1)
        async let yandex = pingLatency(for: targets[2].1)

        return [
            ConnectionPingSample(name: targets[0].0, latencyMs: await cloudflare),
            ConnectionPingSample(name: targets[1].0, latencyMs: await google),
            ConnectionPingSample(name: targets[2].0, latencyMs: await yandex)
        ]
    }

    private static func pingLatency(for url: URL) async -> Int? {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)

        let start = DispatchTime.now()
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else {
                return nil
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            return Int(elapsed / 1_000_000)
        } catch {
            return nil
        }
    }
}

private struct WDTTDeployStatusRequest: Encodable, Sendable {
    var deployKind: String
    var action: String
    var host: String
    var user: String
    var password: String
    var port: Int
    var deployScriptPath: String
    var serverBinaryPath: String
    var mainPassword: String
    var adminId: String
    var botToken: String
    var dtlsPort: Int
    var wgPort: Int
    var dns1: String
    var dns2: String
    var maxPasswords: Int
    var maxWorkersPerAccess: Int
    var maxHandshakes: Int
    var handshakeRate: Int
    var maxClientMbps: Int
    var wdttExistingTunEnabled: Bool
    var wdttExistingTunName: String
    var stateArchiveBase64: String
}

private struct WDTTDeployStatusResponse: Decodable, Sendable {
    var ok: Bool
    var status: String
    var message: String
    var output: String
    var serverConnected: Bool?
    var wdttInstalled: Bool?
    var readyToConnect: Bool?
    var serverVersion: String?
}

private struct PreBootstrapCaptchaView: View {
    let url: String
    let onToken: (String) -> Void
    let onLimit: () -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let targetURL = URL(string: url) {
                    PreBootstrapCaptchaWebView(
                        url: targetURL,
                        onToken: { token in
                            onToken(token)
                            dismiss()
                        },
                        onLimit: onLimit
                    )
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 36, weight: .semibold))
                        Text("Invalid captcha URL")
                            .font(.headline)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Captcha")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct PreBootstrapCaptchaWebView: UIViewRepresentable {
    let url: URL
    let onToken: (String) -> Void
    let onLimit: () -> Void

    private struct CapturedBrowserProfile: Codable {
        let device: String
        let browser_fp: String
        let user_agent: String
        let captured_at: TimeInterval
    }

    private static func persistCapturedBrowserProfile(device: String, browserFP: String, userAgent: String) {
        let trimmedDevice = device.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBrowserFP = browserFP.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUserAgent = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDevice.isEmpty, !trimmedBrowserFP.isEmpty else { return }
        guard let groupID = SharedLogger.appGroupID,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            SharedLogger.warning("Captcha profile capture skipped: App Group container unavailable")
            return
        }
        let payload = CapturedBrowserProfile(
            device: trimmedDevice,
            browser_fp: trimmedBrowserFP,
            user_agent: trimmedUserAgent,
            captured_at: Date().timeIntervalSince1970
        )
        do {
            let data = try JSONEncoder().encode(payload)
            try data.write(to: container.appendingPathComponent("vk_profile.json"), options: .atomic)
            SharedLogger.info("Saved captcha browser profile for automatic solver warmup")
        } catch {
            SharedLogger.error("Failed to save captcha browser profile: \(error.localizedDescription)")
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onToken: onToken, onLimit: onLimit)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()

        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "captchaToken")
        contentController.addUserScript(WKUserScript(
            source: Self.captureScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let onToken: (String) -> Void
        private let onLimit: () -> Void
        private var didResolve = false

        init(onToken: @escaping (String) -> Void, onLimit: @escaping () -> Void) {
            self.onToken = onToken
            self.onLimit = onLimit
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? String else { return }
            if body.hasPrefix("token:"), !didResolve {
                didResolve = true
                onToken(String(body.dropFirst("token:".count)))
            } else if body.hasPrefix("profile:") {
                let json = String(body.dropFirst("profile:".count))
                guard let data = json.data(using: .utf8),
                      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return
                }
                let device = payload["device"] as? String ?? ""
                let browserFP = payload["browser_fp"] as? String ?? ""
                let userAgent = payload["user_agent"] as? String ?? ""
                PreBootstrapCaptchaWebView.persistCapturedBrowserProfile(
                    device: device,
                    browserFP: browserFP,
                    userAgent: userAgent
                )
            } else if body.hasPrefix("state:limit") {
                onLimit()
            }
        }
    }

    private static let captureScript = """
    (function() {
        var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.captchaToken;
        if (!h) return;

        function inspect(data) {
            try {
                if (data && data.response && data.response.success_token) {
                    h.postMessage('token:' + data.response.success_token);
                } else if (data && data.response && data.response.status === 'ERROR_LIMIT') {
                    h.postMessage('state:limit:api_error_limit');
                }
            } catch (e) {}
        }

        function parseFormEncoded(body) {
            try {
                var params = new URLSearchParams(String(body || ''));
                var browserFp = params.get('browser_fp') || '';
                var device = params.get('device') || '';
                if (browserFp && device) {
                    h.postMessage('profile:' + JSON.stringify({
                        browser_fp: browserFp,
                        device: device,
                        user_agent: navigator.userAgent || ''
                    }));
                }
            } catch (e) {}
        }

        var origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function() {
                var url = arguments[0];
                if (typeof url === 'object' && url.url) url = url.url;
                var init = arguments.length > 1 ? arguments[1] : null;
                var urlStr = String(url || '');
                if (urlStr.indexOf('captchaNotRobot.componentDone') !== -1 && init && typeof init.body !== 'undefined') {
                    parseFormEncoded(init.body);
                }
                var p = origFetch.apply(this, arguments);
                if (urlStr.indexOf('captchaNotRobot.check') !== -1) {
                    p.then(function(response) {
                        return response.clone().json();
                    }).then(inspect).catch(function() {});
                }
                return p;
            };
        }

        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
            this._vbridgeURL = String(url || '');
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function(body) {
            var xhr = this;
            if ((xhr._vbridgeURL || '').indexOf('captchaNotRobot.componentDone') !== -1) {
                parseFormEncoded(body);
            }
            if ((xhr._vbridgeURL || '').indexOf('captchaNotRobot.check') !== -1) {
                xhr.addEventListener('load', function() {
                    try { inspect(JSON.parse(xhr.responseText)); } catch(e) {}
                });
            }
            return origSend.apply(this, arguments);
        };
    })();
    """
}

private struct SpeedMeasurementResult {
    var downloadMbps: Double?
    var uploadMbps: Double?
    var ispName: String?
    var ipAddress: String?
}

private struct CaptchaRecoveryRequest: Codable, Equatable {
    let id: String
    let reason: String
    let createdAt: TimeInterval
}

private struct PreBootstrapCaptchaChallenge: Identifiable, Equatable {
    let id = UUID()
    let url: String
}

private enum PreBootstrapCaptchaResult {
    case solved(String)
    case refresh
    case dismissed
}

private enum PreBootstrapProbeResult {
    case ok(SeededTURNCredentials)
    case captcha(url: String, sid: String, ts: Double, attempt: Double, token1: String, clientID: String, isRateLimit: Bool)
    case callUnavailable(code: Int, message: String)
    case error(String)
}

struct ContentView: View {
    var app: VBridge
    @ObservedObject private var tunnelManagerStore = VBridgeTunnelManagerStore.shared

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("autoUpdateEnabled") private var autoUpdateEnabled = true
    @AppStorage("tetherProxyEnabled") private var tetherProxyEnabled = false
    @AppStorage("tetherProxyPort") private var tetherProxyPort = 9000
    @State private var vpnStatus: NEVPNStatus = .disconnected
    @StateObject private var store = ProfileStore()
    @StateObject private var clientSubscriptions = ClientSubscriptionController()
    @StateObject private var multiLinkSelection = MultiLinkSelectionController()
    @State private var multiLinkSelectionTask: Task<Void, Never>?
    @State private var showClientSubscriptions = false

    @State private var showImportModal = false
    @State private var showNearbyShare = false
    @State private var showConnectionQRScanner = false
    @State private var showFileImporter = false
    @State private var showingAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var connectWatchdogTask: Task<Void, Never>?
    @State private var isPreparingTunnelStart = false
    @State private var connectionPreparationTask: Task<Void, Never>?
    @State private var connectionPreparationGate = ConnectionPreparationGate()
    @State private var csqttAuthorizationProfileID: UUID?
    @State private var showCSQTTAuthorizationAlert = false
    @State private var authorizationNeedsLinkToken = false
    @State private var csqttAuthorizationRequest: CSQTTAuthorizationRequest?
    @State private var csqttReconnectAfterAuthorization: UUID?
    @State private var csqttAuthorizationSaveError: String?
    @State private var settingsSheet: SettingsSheet?
    @State private var showSplitTunnelSheet = false
    @State private var showDeploySheet = false
    @State private var serverAdminDestination: ServerAdminView.Destination?
    @State private var showWDTTServerUpdatePrompt = false
    @StateObject private var captchaBridge = CaptchaBridge()
    @State private var didCheckForUpdates = false
    @State private var isDownloadingUpdate = false
    @State private var isCheckingUpdate = false
    @State private var isUserInitiatedDisconnect = false
    @State private var hasLoadedInitialStatus = false
    @State private var connectionProgressText: String?
    @State private var downloadSpeedMbps: Double?
    @State private var uploadSpeedMbps: Double?
    @State private var speedTestISPName: String?
    @State private var speedTestIPAddress: String?
    @State private var connectionStartedAt: Date?
    @State private var lastWidgetRefreshSignature = ""
    @State private var logMonitoringTask: Task<Void, Never>?
    @State private var tunnelHealthTask: Task<Void, Never>?
    @State private var tunnelHealthProbeFailures = 0
    @State private var tunnelReconnectTask: Task<Void, Never>?
    @State private var tunnelReconnectAttempts = 0
    @State private var runtimeTelemetryRequestID: UUID?
    @State private var lastDIONCallURL: String?
    @State private var speedTestTask: Task<Void, Never>?
    @State private var speedTestDebounceTask: Task<Void, Never>?
    @State private var lastSpeedMeasurementActiveConnections: Int?
    @State private var speedTestNeedsRerun = false
    @State private var speedTestRerunProfileName: String?
    @State private var currentConnectivityPings: [ConnectionPingSample] = ConnectionPingSample.placeholderSamples
    @State private var pendingShortcutActionTask: Task<Void, Never>?
    @State private var sceneActivationRefreshTask: Task<Void, Never>?
    @State private var captchaRecoveryRestartCount = 0
    @State private var lastHandledCaptchaRecoveryID: String?
    @State private var preBootstrapCaptcha: PreBootstrapCaptchaChallenge?
    @State private var preBootstrapCaptchaContinuation: CheckedContinuation<PreBootstrapCaptchaResult, Never>?
    @State private var settingsProfileSnapshot: VPNProfile?
    @State private var splitTunnelSnapshot = SplitTunnelStorage.load(profileID: SplitTunnelStorage.currentProfileID())
    @State private var pendingTunnelRestartProfile: VPNProfile?
    @State private var pendingTunnelRestartReason = ""
    @AppStorage("deploy.launchAction") private var deployLaunchActionRaw = ""
    @AppStorage("deploy.lastPromptedWDTTUpdateKey") private var lastPromptedWDTTUpdateKey = ""

    private let bundledWDTTServerVersion = 15

    // PacketTunnelProvider may spend up to 120s in VK/TURN bootstrap and
    // another 30s waiting for WDTT provisioning. Keep the UI watchdog beyond
    // the provider's own bounded startup sequence instead of terminating a
    // legitimate .connecting session early.
    private let connectWatchdogTimeout: UInt64 = 160
    private let tunnelStartStatusGraceInterval: TimeInterval = 3
    private static let amneziaConfType = UTType(filenameExtension: "conf", conformingTo: .data)
    private static let vbridgeType = UTType(filenameExtension: "vbridge", conformingTo: .data)
    private static let importFileTypes: [UTType] = [
        Self.amneziaConfType,
        Self.vbridgeType
    ].compactMap { $0 }

    var body: some View {
        NavigationStack {
            rootContent
            .overlay {
                if showImportModal {
                    importModalView
                }
            }
            .toolbar {
                contentToolbar
            }
            .sheet(item: $settingsSheet) { sheet in
                NavigationStack {
                    SettingsView(
                        store: store,
                        profileID: sheet.profileID,
                        isNewProfile: sheet.isNew,
                        onCommit: { profile, changed in
                            handleProfileSettingsCommit(profile: profile, changed: changed)
                        },
                        onAutodetectWDTTMtu: { profileID in
                            try await autodetectWDTTMtu(for: profileID)
                        }
                    )
                }
            }
            .sheet(isPresented: $showSplitTunnelSheet) {
                NavigationStack {
                    SplitTunnelSettingsView(profileID: store.selectedProfileID, showsDoneButton: true) { _ in
                        handleSplitTunnelSettingsCommit()
                    }
                }
            }
            .sheet(isPresented: $showClientSubscriptions) {
                NavigationStack {
                    ClientSubscriptionsView(store: store, controller: clientSubscriptions)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showClientSubscriptions = false }
                            }
                        }
                }
            }
            .task {
                await clientSubscriptions.refreshAtLaunch(in: store, validate: ClientSubscriptionValidation.validate)
            }
            .sheet(isPresented: $showDeploySheet) {
                NavigationStack {
                    DeployView()
                }
            }
            .sheet(item: $serverAdminDestination) { destination in
                ServerAdminView(destination: destination)
            }
            .sheet(item: $captchaBridge.activeRequest, onDismiss: {
                captchaBridge.clear()
            }) { request in
                CaptchaSolverView(request: request) {
                    captchaBridge.clear()
                }
            }
            .sheet(item: $preBootstrapCaptcha, onDismiss: {
                completePreBootstrapCaptcha(.dismissed)
            }) { challenge in
                PreBootstrapCaptchaView(
                    url: challenge.url,
                    onToken: { token in
                        completePreBootstrapCaptcha(.solved(token))
                    },
                    onLimit: {
                        completePreBootstrapCaptcha(.refresh)
                    },
                    onCancel: {
                        completePreBootstrapCaptcha(.dismissed)
                    }
                )
            }
            .sheet(item: $csqttAuthorizationRequest, onDismiss: resumeAfterCSQTTAuthorization) { request in
                CSQTTAuthorizationView(onToken: { token in
                    saveCSQTTAuthorization(token: token, request: request)
                }, onCancel: {
                    csqttReconnectAfterAuthorization = nil
                    csqttAuthorizationRequest = nil
                }, requiresLinkToken: request.requiresLinkToken, onSession: {
                    guard csqttAuthorizationRequest?.id == request.id else { return }
                    csqttReconnectAfterAuthorization = request.profileID
                    csqttAuthorizationRequest = nil
                })
            }
            .sheet(isPresented: $showConnectionQRScanner) {
                NavigationStack {
                    WireGuardQRScannerView(onCode: { code in
                        showConnectionQRScanner = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            importConfigurationText(code)
                        }
                    }, onError: { message in
                        showConnectionQRScanner = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            showAlert(title: "Import Error", message: message)
                        }
                    })
                    .ignoresSafeArea()
                    .navigationTitle("Scan Configuration")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showConnectionQRScanner = false }
                        }
                    }
                }
            }
            .sheet(isPresented: $showFileImporter) {
                DocumentPicker(
                    contentTypes: Self.importFileTypes,
                    onPick: { url in
                        showFileImporter = false
                        importFromFile(url)
                    },
                    onCancel: {
                        showFileImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showNearbyShare) {
                VBridgeShareView(profile: store.selectedProfile.flatMap { try? VBridgeShareProfile($0) })
            }
            .onOpenURL { url in
                if handleDeploySettingsURL(url) {
                    return
                }
                if handleWidgetURL(url) {
                    return
                }
                if handleConnectionURL(url) {
                    return
                }
                guard url.isFileURL else { return }
                importFromFile(url)
            }
            .onAppear(perform: checkInitialStatus)
            .onAppear {
                VBridgeShare.shared.start { profile in store.addProfile(profile) }
                Task { await checkWDTTServerUpdatePrompt() }
                if !didCheckForUpdates {
                    didCheckForUpdates = true
                    Task { await checkForUpdates(manual: false) }
                }
                lastWidgetRefreshSignature = widgetRefreshSignature()
                startLogMonitoring()
                refreshConnectionProgress()
                schedulePendingShortcutActionConsumption()
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    VBridgeShare.shared.start { profile in store.addProfile(profile) }
                    refreshVBridgeStatus()
                    Task { await checkWDTTServerUpdatePrompt() }
                    scheduleSceneActivationRecoveryRefreshes()
                    schedulePendingShortcutActionConsumption()
                } else {
                    if newPhase == .background { VBridgeShare.shared.stop() }
                    sceneActivationRefreshTask?.cancel()
                    sceneActivationRefreshTask = nil
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .pendingShortcutActionDidChange)) { _ in
                schedulePendingShortcutActionConsumption()
            }
            .onDisappear {
                stopLogMonitoring()
                pendingShortcutActionTask?.cancel()
                pendingShortcutActionTask = nil
                sceneActivationRefreshTask?.cancel()
                sceneActivationRefreshTask = nil
            }
            .onReceive(tunnelManagerStore.$status) { status in
                // The store observes only its retained manager's connection,
                // so unrelated and stale system VPN notifications are ignored.
#if targetEnvironment(macCatalyst)
                _ = status
#else
                if isPreparingTunnelStart,
                   vpnStatus == .connecting,
                   status == .disconnected || status == .invalid {
                    SharedLogger.debug("Ignoring disconnected manager status while preparing tunnel startup")
                    return
                }
                applyVPNStatus(status)
#endif
            }
            .alert(alertTitle, isPresented: $showingAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(alertMessage)
            }
            .alert("VK Authorization Required", isPresented: $showCSQTTAuthorizationAlert) {
                Button("Sign in to VK") {
                    guard let id = csqttAuthorizationProfileID,
                          store.selectedProfileID == id,
                          store.profiles.contains(where: { $0.id == id }) else { return }
                    csqttAuthorizationRequest = CSQTTAuthorizationRequest(profileID: id, requiresLinkToken: authorizationNeedsLinkToken)
                }
                Button("Cancel", role: .cancel) { csqttAuthorizationProfileID = nil }
            } message: {
                Text(authorizationNeedsLinkToken ? CSQTTAuthorizationError.required.localizedDescription : VKAccountAuthorizationError.required.localizedDescription)
            }
            .alert("Update Server Available", isPresented: $showWDTTServerUpdatePrompt) {
                Button("Update With Safe Data") {
                    deployLaunchActionRaw = "update_preserve"
                    showDeploySheet = true
                }
                Button("Clean Reinstall", role: .destructive) {
                    deployLaunchActionRaw = "reinstall"
                    showDeploySheet = true
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("VBridge was updated and your WDTT server may need a matching server update. You can apply a safe update with data preservation or reinstall the server cleanly.")
            }
        }
    }

    private var rootContent: some View {
        ZStack {
            backgroundGradient

            VStack(spacing: 20) {
                headerSection
                profilePickerSection
                Spacer(minLength: 0)
                actionCardSection
                Spacer()
            }
        }
    }

    private var backgroundGradient: some View {
        ZStack {
            LinearGradient(
                colors: backgroundGradientColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if colorScheme == .dark {
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.035),
                        Color.clear,
                        Color(red: 0.59, green: 0.41, blue: 0.98).opacity(0.08)
                    ],
                    startPoint: .top,
                    endPoint: .bottomTrailing
                )
            }
        }
        .ignoresSafeArea()
    }

    private var backgroundGradientColors: [Color] {
        if colorScheme == .dark {
            return [
                Color(red: 0.08, green: 0.09, blue: 0.13),
                Color(red: 0.12, green: 0.11, blue: 0.18),
                Color(red: 0.18, green: 0.14, blue: 0.30)
            ]
        }

        return [
            Color(red: 0.94, green: 0.93, blue: 0.97).opacity(0.96),
            Color(red: 0.86, green: 0.82, blue: 0.96).opacity(0.92),
            Color(red: 0.66, green: 0.54, blue: 0.97).opacity(0.86)
        ]
    }

    private var headerSection: some View {
        VStack(spacing: 4) {
            Text("VBridge")
                .font(.system(size: 44, weight: .bold, design: .default))
                .foregroundStyle(titleGradient)
                .shadow(color: Color(red: 0.53, green: 0.37, blue: 0.98).opacity(0.22), radius: 10, x: 0, y: 5)

            Text(appVersionText)
                .font(.system(size: 14, weight: .semibold, design: .default))
                .foregroundColor(mainSecondaryForegroundColor)

            connectionTelemetrySection()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10)
        .padding(.top, 16)
    }

    private var titleGradient: LinearGradient {
        LinearGradient(
            colors: titleGradientColors,
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var titleGradientColors: [Color] {
        if colorScheme == .dark {
            return [
                .white,
                .white.opacity(0.96),
                .white.opacity(0.90)
            ]
        }

        return [
            Color(red: 0.32, green: 0.30, blue: 0.40),
            Color(red: 0.53, green: 0.37, blue: 0.98),
            Color(red: 0.40, green: 0.48, blue: 0.96)
        ]
    }

    private var appVersionText: String {
        "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
    }

    @ViewBuilder
    private var profilePickerSection: some View {
        if let error = store.persistenceError {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).font(.footnote).foregroundStyle(.orange)
                Button("Retry Secure Storage") { store.reload() }
            }
            .padding(.horizontal, 16)
        }
        if !store.profiles.isEmpty {
            VStack(spacing: 8) {
                profilePicker.disabled(vpnStatus != .disconnected)
                if store.selectedProfile?.subId != nil {
                    Divider()
                    MultiLinkServerPicker(store: store, selection: multiLinkSelection, locked: vpnStatus != .disconnected)
                }
            }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(cardBorderColor, lineWidth: 1)
                )
                .padding(.horizontal, 20)
        } else {
            Button { showNearbyShare = true } label: {
                Label("Принять SRTP-профиль", systemImage: "antenna.radiowaves.left.and.right")
            }
            .padding(.horizontal, 20)
        }
    }

    private var actionCardSection: some View {
        VStack(spacing: 22) {
            tunnelStatusIcon
            updateButton
            connectButton
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(cardBorderColor, lineWidth: 1)
        )
        .padding(.horizontal, 20)
    }

    private var cardBorderColor: Color {
        if colorScheme == .dark {
            return Color.white.opacity(0.12)
        }
        return Color(red: 0.53, green: 0.37, blue: 0.98).opacity(0.16)
    }

    private var mainForegroundColor: Color {
        colorScheme == .dark ? .white : .primary
    }

    private var mainSecondaryForegroundColor: Color {
        colorScheme == .dark ? .white.opacity(0.72) : .secondary
    }

    private func toolbarForegroundColor(isEnabled: Bool = true) -> Color {
        if colorScheme == .dark {
            return isEnabled ? .white : .white.opacity(0.45)
        }
        return isEnabled ? .primary : .secondary
    }

    private var tunnelStatusIcon: some View {
        Image(systemName: vpnStatus == .connected ? "lock.shield.fill" : "lock.shield")
            .resizable()
            .scaledToFit()
            .frame(width: 112, height: 112)
            .foregroundColor(iconColor)
            .shadow(color: iconColor.opacity(0.4), radius: vpnStatus == .connected ? 20 : 0)
            .scaleEffect(vpnStatus == .connecting ? 1.08 : 1.0)
            .animation(vpnStatus == .connecting ? .easeInOut(duration: 1).repeatForever() : .default, value: vpnStatus)
    }

    private var updateButton: some View {
        Button(action: {
            Task { await checkForUpdates(manual: true) }
        }) {
            HStack(spacing: 8) {
                if isCheckingUpdate || isDownloadingUpdate {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(Color(red: 0.53, green: 0.37, blue: 0.98))
                        .scaleEffect(0.8)
                }

                Text(updateButtonText)
                    .font(.system(size: 15, weight: .semibold, design: .default))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(updateButtonBackground)
            .foregroundColor(updateButtonForeground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(updateButtonBorder, lineWidth: 1)
            )
        }
        .disabled(isCheckingUpdate || isDownloadingUpdate)
    }

    private var updateButtonText: String {
        if isDownloadingUpdate {
            return "Downloading update..."
        }
        if isCheckingUpdate {
            return "Checking..."
        }
        return "Check update"
    }

    private var connectButton: some View {
        Button(action: { toggleTunnel() }) {
            Text(buttonText)
                .font(.title3.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(buttonColor)
                .foregroundColor(.white)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: buttonColor.opacity(0.35), radius: 8, x: 0, y: 5)
        }
        .disabled(isConnectButtonDisabled)
    }

    @ToolbarContentBuilder
    private var contentToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button(action: {
                if vpnStatus == .disconnected {
                    withAnimation { showImportModal = true }
                }
            }) {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(toolbarForegroundColor(isEnabled: vpnStatus == .disconnected))
            }
        }

        ToolbarItemGroup(placement: .navigationBarTrailing) {
            let canEditProfile = store.selectedProfile != nil

            Button(action: {
                guard let id = store.selectedProfileID else { return }
                settingsProfileSnapshot = store.selectedProfile
                settingsSheet = SettingsSheet(profileID: id, isNew: false)
            }) {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3)
                    .foregroundColor(toolbarForegroundColor(isEnabled: canEditProfile))
            }

            Button(action: {
                splitTunnelSnapshot = SplitTunnelStorage.load(profileID: store.selectedProfileID)
                showSplitTunnelSheet = true
            }) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.title3)
                    .foregroundColor(toolbarForegroundColor())
            }

            Menu {
                Button {
                    serverAdminDestination = .management
                } label: {
                    Label("Management", systemImage: "server.rack")
                }
                Button {
                    serverAdminDestination = .multiLink
                } label: {
                    Label("Multi-Link", systemImage: "link")
                }
            } label: {
                Image(systemName: "server.rack")
                    .font(.title3)
                    .foregroundColor(toolbarForegroundColor())
            }
            .accessibilityLabel("Server")

            NavigationLink(destination: GlobalSettingsView()) {
                Image(systemName: "gearshape.fill")
                    .font(.title3)
                    .foregroundColor(toolbarForegroundColor())
            }
        }
    }
    
    private var profilePicker: some View {
        Menu {
            ForEach(store.profiles.filter { $0.subId == nil }) { profile in
                profileMenuRow(profile)
            }
            ForEach(store.subscriptions) { subscription in
                Section(subscription.name) {
                    ForEach(store.profiles.filter { $0.subId == subscription.id }) { profile in
                        profileMenuRow(profile)
                    }
                }
            }
            Button { showClientSubscriptions = true } label: {
                Label("Multi-Links", systemImage: "link")
            }
            Divider()
            Button { showNearbyShare = true } label: { Label("VBridge Share", systemImage: "antenna.radiowaves.left.and.right") }
        } label: {
            HStack {
                Text(store.selectedProfile?.name ?? "Select Profile")
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                if store.selectedProfile?.subId != nil {
                    Image(systemName: "link").accessibilityLabel("Multi-Link")
                }
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundColor(mainForegroundColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.22) : Color.secondary.opacity(0.4), lineWidth: 1)
            )
        }
    }

    private func profileMenuRow(_ profile: VPNProfile) -> some View {
        Button {
            store.selectedProfileID = profile.id
            store.save()
            if let subID = profile.subId, store.persistenceError == nil { multiLinkSelection.setAutomatic(false, for: subID) }
        } label: {
            if profile.id == store.selectedProfileID {
                Label(profile.name, systemImage: "checkmark")
            } else if profile.subId != nil {
                Label(profile.name, systemImage: "link")
            } else {
                Text(profile.name)
            }
        }
    }

    private var importModalView: some View {
        ZStack {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation { showImportModal = false }
                }

            VStack(spacing: 16) {
                Text("Add Configuration")
                    .font(.headline)

                Button(action: importFromClipboard) {
                    HStack {
                        Image(systemName: "doc.on.clipboard")
                        Text("Paste from Clipboard")
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color(red: 0.53, green: 0.37, blue: 0.98))
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }

                Button {
                    withAnimation { showImportModal = false }
                    showConnectionQRScanner = true
                } label: {
                    Label("Scan QR", systemImage: "qrcode.viewfinder")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }

                Button {
                    withAnimation { showImportModal = false }
                    showClientSubscriptions = true
                } label: {
                    Label("Multi-Link URL", systemImage: "link")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.teal)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }

                Button(action: importFromFilePicker) {
                    HStack {
                        Image(systemName: "doc.badge.plus")
                        Text("Import from File")
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.indigo)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }

                Button(action: addManualProfile) {
                    HStack {
                        Image(systemName: "square.and.pencil")
                        Text("Add Manually")
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.green)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }

                Button(action: {
                    withAnimation { showImportModal = false }
                }) {
                    Text("Cancel")
                        .fontWeight(.medium)
                        .foregroundColor(.gray)
                }
            }
            .padding(24)
            .frame(width: 300)
            .background(.regularMaterial)
            .cornerRadius(24)
            .shadow(color: .black.opacity(0.15), radius: 20, x: 0, y: 10)
            .transition(.scale(scale: 0.95).combined(with: .opacity))
        }
    }

    private var buttonText: String {
        switch vpnStatus {
        case .connected: return "Disconnect"
        case .connecting, .reasserting: return "Stop"
        case .disconnecting: return "Stopping..."
        default: return "Connect"
        }
    }

    private var buttonColor: Color {
        switch vpnStatus {
        case .connected: return .red
        case .connecting, .disconnecting: return .orange
        default: return Color(red: 0.53, green: 0.37, blue: 0.98)
        }
    }

    private var isConnectButtonDisabled: Bool {
        switch vpnStatus {
        case .disconnecting:
            return true
        case .disconnected, .invalid:
            return store.selectedProfile == nil
        default:
            return false
        }
    }

    private var iconColor: Color {
        if colorScheme == .dark {
            return .white
        }

        switch vpnStatus {
        case .connected: return .green
        case .connecting, .disconnecting: return .orange
        default: return Color(red: 0.53, green: 0.37, blue: 0.98)
        }
    }

    private var updateButtonBackground: Color {
        if colorScheme == .dark {
            return Color(red: 0.38, green: 0.28, blue: 0.72).opacity(0.58)
        }
        return Color(red: 0.53, green: 0.37, blue: 0.98).opacity(0.14)
    }

    private var updateButtonForeground: Color {
        colorScheme == .dark ? .white : Color(red: 0.53, green: 0.37, blue: 0.98)
    }

    private var updateButtonBorder: Color {
        colorScheme == .dark
            ? .white.opacity(0.14)
            : Color(red: 0.53, green: 0.37, blue: 0.98).opacity(0.18)
    }

    private func validateConfig(_ profile: VPNProfile) -> String? {
        if !profile.useDION, profile.vkLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !(profile.transportMode == .csqtt && profile.csqttHasAccessToken) {
            return "Please provide a valid VK call URL or hash."
        }
        if profile.peerAddr.isEmpty {
            return "Please provide a valid Peer Address."
        }
        if profile.transportMode != .wdtt && profile.transportMode != .csqtt, profile.listenAddr.isEmpty {
            return "Please provide a valid Listen Address."
        }
        if profile.transportMode != .wdtt && profile.transportMode != .csqtt, profile.wgQuickConfig.isEmpty {
            return "Please provide a valid WireGuard configuration."
        }
        if profile.transportMode == .srtpCommunity, profile.wrapKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Please provide a valid SRTP-Community WRAP key."
        }
        if profile.transportMode == .wdtt, profile.wdttPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Please provide a valid WDTT password."
        }
        if profile.transportMode == .csqtt, profile.csqttPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Please provide a valid CSQTT password."
        }
        return nil
    }

    private func toggleTunnel(resetCaptchaRecoveryState: Bool = true) {
        if vpnStatus == .connected || vpnStatus == .connecting || vpnStatus == .reasserting {
            SharedLogger.info("User requested stop (status: \(vpnStatus.rawValue))")
            let wasPreparing = isPreparingTunnelStart
            multiLinkSelectionTask?.cancel()
            multiLinkSelectionTask = nil
            multiLinkSelection.cancel()
            connectionPreparationTask?.cancel()
            connectionPreparationTask = nil
            connectionPreparationGate.cancel()
            completePreBootstrapCaptcha(.dismissed)
            isPreparingTunnelStart = false
            isUserInitiatedDisconnect = true
            cancelConnectWatchdog()
            resetSpeedTelemetry()
            UserNotificationDispatcher.shared.clearConnectionIssueNotification()
            let currentProgress = latestConnectionProgressFromLogs()
            syncLiveActivityState(
                profileName: store.selectedProfile?.name ?? "VBridge",
                phase: .disconnecting,
                activeConnections: currentProgress?.active,
                totalConnections: currentProgress?.total,
                relayIP: latestRelayIPFromLogs()
            )
            app.turnOffTunnel()
            // Do not leave the system Live Activity waiting for a delayed
            // NEVPNStatus callback after the app has moved to the background.
            // The user has explicitly requested a stop, so end it immediately;
            // the status observer still performs the normal tunnel cleanup.
            endLiveActivity(immediate: true)
#if targetEnvironment(macCatalyst)
            applyVPNStatus(.disconnected)
#else
            if wasPreparing {
                applyVPNStatus(.disconnected)
            } else {
                vpnStatus = .disconnecting
            }
#endif
        } else {
            guard let profile = store.selectedProfile else { return }
            connectTunnel(using: profile, resetCaptchaRecoveryState: resetCaptchaRecoveryState)
        }
    }

    private func connectTunnel(using profile: VPNProfile, resetCaptchaRecoveryState: Bool) {
        guard profile.subId != nil, multiLinkSelection.isAutomatic(profile.subId) else {
            multiLinkSelection.cancel()
            connectResolvedTunnel(using: profile, resetCaptchaRecoveryState: resetCaptchaRecoveryState)
            return
        }
        multiLinkSelectionTask?.cancel()
        vpnStatus = .connecting
        isPreparingTunnelStart = true
        connectionProgressText = "Selecting the fastest server…"
        multiLinkSelectionTask = Task { @MainActor in
            do {
                let resolved = try await multiLinkSelection.resolve(profile, in: store)
                try Task.checkCancellation()
                multiLinkSelectionTask = nil
                connectResolvedTunnel(using: resolved, resetCaptchaRecoveryState: resetCaptchaRecoveryState)
            } catch {
                guard !Task.isCancelled else { return }
                multiLinkSelectionTask = nil
                isPreparingTunnelStart = false
                vpnStatus = .disconnected
                if !(error is CancellationError) { showAlert(title: "Connection Failed", message: error.localizedDescription) }
            }
        }
    }

    private func connectResolvedTunnel(using profile: VPNProfile, resetCaptchaRecoveryState: Bool) {
        if resetCaptchaRecoveryState {
            captchaRecoveryRestartCount = 0
            clearCaptchaRecoveryRequest()
        }
        if let errorMessage = validateConfig(profile) {
            SharedLogger.warning("Config validation failed: \(errorMessage)")
            showAlert(title: "Configuration Required", message: errorMessage)
            return
        }

        SharedLogger.info("User requested connect with profile \"\(profile.name)\"")
        isUserInitiatedDisconnect = false
        UserNotificationDispatcher.shared.clearConnectionIssueNotification()
        resetSpeedTelemetry()
        let configuredThreadCount = effectiveConnectionTarget(for: profile)
        vpnStatus = .connecting
        isPreparingTunnelStart = true
        connectionStartedAt = Date()
        refreshConnectionProgress()
        beginLiveActivity(for: profile, targetWorkers: configuredThreadCount)
        let effectiveListenAddr = resolvedListenAddress(from: profile.listenAddr)
        tetherProxyPort = extractPort(from: effectiveListenAddr) ?? 9000
        SharedLogger.info("Proxy listen mode: \(tetherProxyEnabled ? "tether" : "local"), addr=\(effectiveListenAddr)")
        connectionPreparationTask?.cancel()
        let attemptID = connectionPreparationGate.begin()
        connectionPreparationTask = Task { @MainActor in
            do {
                if profile.useDION && DIONAuthorizationStore.load() == nil {
                    throw NSError(domain: "DIONAuthorization", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Settings → DION Authorization and sign in before connecting."])
                }
                let preparedProfile = try await CSQTTConnectionPreparation.prepare(
                    profile, loadToken: { try CSQTTTokenStore.load(for: $0) },
                    createCall: { try await VKCallsStartAPI.createCall(accessToken: $0) }
                )
                try Task.checkCancellation()
                let seededTURN = try await prepareSeededTURNIfNeeded(for: preparedProfile)
                try Task.checkCancellation()
                guard connectionPreparationGate.contains(attemptID), vpnStatus == .connecting else { return }
                connectionPreparationTask = nil
                // Keep the attempt active through save/reload/policy settle.
                // The manager still describes the previous disconnected session.
                startConfiguredTunnel(
                    attemptID: attemptID,
                    profile: preparedProfile,
                    listenAddr: effectiveListenAddr,
                    configuredThreadCount: configuredThreadCount,
                    seededTURN: seededTURN
                )
            } catch {
                guard connectionPreparationGate.contains(attemptID) else { return }
                connectionPreparationTask = nil
                connectionPreparationGate.cancel()
                isPreparingTunnelStart = false
                cancelConnectWatchdog()
                resetSpeedTelemetry()
                vpnStatus = .disconnected
                SharedLogger.error("Pre-bootstrap failed: \(error.localizedDescription)")
                endLiveActivity(profileName: profile.name, immediate: true)
                if error is CSQTTAuthorizationError || error is VKAccountAuthorizationError {
                    authorizationNeedsLinkToken = error is CSQTTAuthorizationError
                    csqttAuthorizationProfileID = profile.id
                    showCSQTTAuthorizationAlert = true
                } else if !(error is CancellationError) {
                    presentConnectionIssue(title: "Connection Failed", message: error.localizedDescription)
                }
                refreshWidgetTimelines()
            }
        }
    }

    private func saveCSQTTAuthorization(token: String, request: CSQTTAuthorizationRequest) {
        let profileID = request.profileID
        guard csqttAuthorizationRequest?.id == request.id else { return }
        guard store.selectedProfileID == profileID,
              store.profiles.contains(where: { $0.id == profileID && $0.transportMode == .csqtt && $0.csqttHasAccessToken }) else {
            csqttAuthorizationRequest = nil
            return
        }
        do {
            try CSQTTTokenStore.save(token, for: profileID)
            csqttReconnectAfterAuthorization = profileID
        } catch {
            csqttAuthorizationSaveError = error.localizedDescription
        }
        csqttAuthorizationRequest = nil
    }

    private func resumeAfterCSQTTAuthorization() {
        if let message = csqttAuthorizationSaveError {
            csqttAuthorizationSaveError = nil
            csqttReconnectAfterAuthorization = nil
            showAlert(title: "VK Authorization Failed", message: message)
            return
        }
        guard let id = csqttReconnectAfterAuthorization else { return }
        csqttReconnectAfterAuthorization = nil
        guard store.selectedProfileID == id, let profile = store.selectedProfile,
              vpnStatus == .disconnected || vpnStatus == .invalid else { return }
        connectTunnel(using: profile, resetCaptchaRecoveryState: true)
    }

    private func queueActiveTunnelRestart(using profile: VPNProfile, reason: String) {
        pendingTunnelRestartProfile = profile
        pendingTunnelRestartReason = reason

        switch vpnStatus {
        case .connected, .connecting, .reasserting:
            SharedLogger.info("Queued active tunnel restart: \(reason)")
            toggleTunnel(resetCaptchaRecoveryState: false)
        case .disconnected, .invalid:
            SharedLogger.info("Applying tunnel configuration immediately: \(reason)")
            connectTunnel(using: profile, resetCaptchaRecoveryState: false)
            pendingTunnelRestartProfile = nil
            pendingTunnelRestartReason = ""
        default:
            SharedLogger.info("Waiting for current tunnel transition before restart: \(reason)")
        }
    }

    private func handleProfileSettingsCommit(profile: VPNProfile, changed: Bool) {
        defer { settingsProfileSnapshot = nil }
        guard changed else { return }
        guard store.selectedProfileID == profile.id else { return }
        guard vpnStatus == .connected || vpnStatus == .connecting || vpnStatus == .reasserting else { return }

        if let previousProfile = settingsProfileSnapshot,
           dnsSettingsChanged(from: previousProfile, to: profile),
           profilesMatchOutsideDNS(previousProfile, profile) {
            Task {
                let applied = await applyLiveDNSUpdate(profile: profile)
                if !applied {
                    await MainActor.run {
                        queueActiveTunnelRestart(using: profile, reason: "profile DNS settings changed")
                    }
                }
            }
            return
        }

        queueActiveTunnelRestart(using: profile, reason: "profile settings changed")
    }

    private func handleSplitTunnelSettingsCommit() {
        let current = SplitTunnelStorage.load(profileID: store.selectedProfileID)
        guard current != splitTunnelSnapshot else { return }
        guard let profile = store.selectedProfile else { return }
        guard vpnStatus == .connected || vpnStatus == .connecting || vpnStatus == .reasserting else { return }
        queueActiveTunnelRestart(using: profile, reason: "split tunneling settings changed")
    }

    private func startConfiguredTunnel(
        attemptID: UUID,
        profile: VPNProfile,
        listenAddr: String,
        configuredThreadCount: Int,
        seededTURN: SeededTURNCredentials?
    ) {
        startConnectWatchdog()
        app.turnOnTunnel(
            profileID: profile.id,
            vkLink: profile.effectiveCallLink,
            peerAddr: profile.peerAddr,
            listenAddr: listenAddr,
            nValue: configuredThreadCount,
            credsGroupSize: max(profile.credsGroupSize, 1),
            wgQuickConfig: profile.wgQuickConfig,
            turnHost: profile.turnHost,
            turnPort: profile.turnPort,
            useUdp: profile.useUdp,
            transportMode: profile.transportMode,
            wrapKeyHex: profile.wrapKeyHex,
            wdttPassword: profile.wdttPassword,
            wdttClientKey: profile.wdttClientKey,
            wdttServerKey: profile.wdttServerKey,
            wdttFingerprint: profile.wdttFingerprint,
            wdttClientIDMode: profile.wdttClientIDMode,
            wdttUseVKCallsPreflight: profile.wdttUseVKCallsPreflight,
            wdttTunnelMTU: profile.wdttTunnelMTU,
            dnsMode: profile.dnsMode,
            dnsPrimary: profile.dnsPrimary,
            dnsSecondary: profile.dnsSecondary,
            csqttPassword: profile.csqttPassword,
            csqttWebPort: profile.csqttWebPort,
            csqttClientTag: profile.csqttClientTag,
            csqttDeviceID: profile.csqttDeviceID,
            csqttExtraThreads: profile.csqttExtraThreads,
            csqttUseMasking: profile.csqttUseMasking,
            seededTURN: seededTURN
        ) { isSuccess in
            guard connectionPreparationGate.contains(attemptID) else { return }
            connectionPreparationGate.cancel()
            isPreparingTunnelStart = false
            if isSuccess {
                // The stale-status grace starts at the VPN request, after VK
                // authorization and asynchronous preference setup have finished.
                let requestedAt = Date()
                connectionStartedAt = requestedAt
                DispatchQueue.main.asyncAfter(deadline: .now() + tunnelStartStatusGraceInterval + 0.1) {
                    guard self.connectionStartedAt == requestedAt,
                          self.vpnStatus == .connecting,
                          !self.isPreparingTunnelStart else { return }
                    self.refreshVBridgeStatus()
                }
#if targetEnvironment(macCatalyst)
                applyVPNStatus(.connected)
#endif
            } else {
                cancelConnectWatchdog()
                resetSpeedTelemetry()
                vpnStatus = .disconnected
                SharedLogger.error("Tunnel start failed")
                endLiveActivity(profileName: profile.name, immediate: true)
                presentConnectionIssue(
                    title: "Connection Failed",
                    message: connectionFailureMessage(for: profile.transportMode)
                )
            }
            refreshWidgetTimelines()
        }
    }

    private func connectionFailureMessage(for mode: VPNTransportMode) -> String {
        switch mode {
        case .wdtt:
            return "Unable to start the tunnel. Check Logs and the captcha flow, then try again."
        case .csqtt:
            return "Unable to start the CSQTT connection. Check Logs, verify the CSQTT password and imported client parameters, then try again."
        default:
            return "Unable to start the tunnel. Check Logs and the profile configuration, then try again."
        }
    }

    @MainActor
    private func prepareSeededTURNIfNeeded(for profile: VPNProfile) async throws -> SeededTURNCredentials? {
        // DION bootstrap belongs to the provider-specific Go connector. Never
        // reuse a VK credential or require VK login for a DION connection.
        guard !profile.useDION else { return nil }
        guard profile.transportMode == .wdtt ||
                profile.transportMode == .csqtt ||
                profile.transportMode == .srtp ||
                profile.transportMode == .srtpCommunity else { return nil }

        let transportName: String
        switch profile.transportMode {
        case .csqtt: transportName = "CSQTT"
        case .srtp: transportName = "SRTP"
        case .srtpCommunity: transportName = "SRTP-Community"
        default: transportName = "WDTT"
        }

        let useAccount = VKCookieStore.accountAuthEnabled
        let header = useAccount ? VKCookieStore.validHeader() : ""
        guard let header else { throw VKAccountAuthorizationError.required }
#if targetEnvironment(macCatalyst)
        if profile.transportMode == .wdtt {
            SharedLogger.info("\(transportName) pre-bootstrap: skipped on macOS; privileged helper performs VK/TURN bootstrap")
            return nil
        }
#endif
        configureGoRuntimeForPreBootstrap()
        let links = profile.vkLink.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))).filter { !$0.isEmpty }
        let linksJSON = String(data: try JSONEncoder().encode(links), encoding: .utf8) ?? "[]"
        header.withCString { cookie in
            linksJSON.withCString { VBridgeWGSetVKCookieAuth(useAccount ? 1 : 0, cookie, $0) }
        }

        if !useAccount, let cached = CredCache.loadValidCred() {
            SharedLogger.info("\(transportName) pre-bootstrap: using cached TURN cred addr=\(cached.address)")
            return cached
        }

        SharedLogger.info("\(transportName) pre-bootstrap: no usable cached TURN cred, probing VK before VPN start")

        var savedSID = ""
        var savedKey = ""
        var savedToken1 = ""
        var savedClientID = ""
        var savedTs: Double = 0
        var savedAttempt: Double = 0
        let linkID = vkLinkID(from: profile.vkLink)

        for attempt in 1...5 {
            try Task.checkCancellation()
            SharedLogger.info("\(transportName) pre-bootstrap probe attempt \(attempt)/5")
            let result = await probeVKCreds(
                linkID: linkID,
                savedSID: savedSID,
                savedKey: savedKey,
                savedToken1: savedToken1,
                savedClientID: savedClientID,
                savedTs: savedTs,
                savedAttempt: savedAttempt
            )

            try Task.checkCancellation()
            switch result {
            case .ok(let creds):
                if !profile.turnHost.isEmpty, !profile.turnPort.isEmpty {
                    let override = SeededTURNCredentials(
                        address: "\(profile.turnHost):\(profile.turnPort)",
                        username: creds.username,
                        password: creds.password,
                        quotaKey: creds.quotaKey,
                        refreshAfter: creds.refreshAfter
                    )
                    SharedLogger.info("\(transportName) pre-bootstrap: TURN override active, using \(override.address)")
                    return override
                }
                SharedLogger.info("\(transportName) pre-bootstrap: TURN creds acquired addr=\(creds.address)")
                return creds

            case .captcha(let url, let sid, let ts, let captchaAttempt, let token1, let clientID, let isRateLimit):
                if isRateLimit {
                    throw preBootstrapError("VK temporarily rate-limited captcha. Try again in a minute.")
                }
                SharedLogger.warning("\(transportName) pre-bootstrap: captcha required before VPN start")
                switch await awaitPreBootstrapCaptcha(url: url) {
                case .solved(let token):
                    savedSID = sid
                    savedKey = token
                    savedToken1 = token1
                    savedClientID = clientID
                    savedTs = ts
                    savedAttempt = captchaAttempt
                case .refresh:
                    savedSID = ""
                    savedKey = ""
                    savedToken1 = ""
                    savedClientID = ""
                    savedTs = 0
                    savedAttempt = 0
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                case .dismissed:
                    throw preBootstrapError("Captcha was dismissed before \(transportName) pre-bootstrap completed.")
                }

            case .callUnavailable(let code, let message):
                if code == 9005 || code == 960 { throw VKAccountAuthorizationError.required }
                SharedLogger.error("\(transportName) pre-bootstrap: VK call unavailable code=\(code): \(message)")
                throw preBootstrapError("VK returns error: \(message)")

            case .error(let message):
                throw preBootstrapError("\(transportName) pre-bootstrap probe failed: \(message)")
            }
        }

        throw preBootstrapError("\(transportName) pre-bootstrap exhausted 5 attempts without TURN credentials.")
    }

    private func configureGoRuntimeForPreBootstrap() {
        VBridgeWGSetTimezoneOffset(Int32(TimeZone.current.secondsFromGMT()))
        if let logPath = SharedLogger.logFileURL?.path {
            logPath.withCString {
                VBridgeWGSetLogFilePath($0)
            }
        }
    }

    private func vkLinkID(from value: String) -> String {
        let trimmed = value.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            .first(where: { !$0.isEmpty }) ?? ""
        if let url = URL(string: trimmed), let last = url.pathComponents.last, !last.isEmpty, last != "/" {
            return last
        }
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    private func probeVKCreds(
        linkID: String,
        savedSID: String,
        savedKey: String,
        savedToken1: String,
        savedClientID: String,
        savedTs: Double,
        savedAttempt: Double
    ) async -> PreBootstrapProbeResult {
        await Task.detached(priority: .userInitiated) {
            let cResult = linkID.withCString { linkPtr in
                "".withCString { hostIPsPtr in
                    savedSID.withCString { sidPtr in
                        savedKey.withCString { keyPtr in
                            savedToken1.withCString { tokenPtr in
                                savedClientID.withCString { clientIDPtr in
                                    VBridgeWGProbeVKCreds(
                                        linkPtr,
                                        hostIPsPtr,
                                        sidPtr,
                                        keyPtr,
                                        tokenPtr,
                                        clientIDPtr,
                                        savedTs,
                                        savedAttempt
                                    )
                                }
                            }
                        }
                    }
                }
            }

            guard let cResult else {
                return .error("VBridgeWGProbeVKCreds returned NULL")
            }
            defer { free(UnsafeMutableRawPointer(cResult)) }

            let json = String(cString: cResult)
            guard let data = json.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .error("invalid probe JSON: \(String(json.prefix(200)))")
            }

            switch dict["status"] as? String {
            case "ok":
                let creds = SeededTURNCredentials(
                    address: dict["turn_address"] as? String ?? "",
                    username: dict["turn_username"] as? String ?? "",
                    password: dict["turn_password"] as? String ?? "",
                    addresses: dict["turn_addresses"] as? [String],
                    quotaKey: dict["quota_key"] as? String,
                    refreshAfter: dict["refresh_after"] as? Double
                )
                guard !creds.address.isEmpty, !creds.username.isEmpty, !creds.password.isEmpty else {
                    return .error("probe returned empty TURN credentials")
                }
                return .ok(creds)
            case "captcha":
                return .captcha(
                    url: dict["captcha_url"] as? String ?? "",
                    sid: dict["sid"] as? String ?? "",
                    ts: dict["ts"] as? Double ?? 0,
                    attempt: dict["attempt"] as? Double ?? 0,
                    token1: dict["token1"] as? String ?? "",
                    clientID: dict["client_id"] as? String ?? "",
                    isRateLimit: dict["is_rate_limit"] as? Bool ?? false
                )
            default:
                if (dict["auth_required"] as? Bool) == true { return .callUnavailable(code: 9005, message: "VK sign-in required") }
                if (dict["call_unavailable"] as? Bool) == true {
                    return .callUnavailable(
                        code: dict["code"] as? Int ?? 0,
                        message: dict["message"] as? String ?? "Call is unavailable"
                    )
                }
                return .error(dict["message"] as? String ?? "unknown probe error")
            }
        }.value
    }

    @MainActor
    private func awaitPreBootstrapCaptcha(url: String) async -> PreBootstrapCaptchaResult {
        return await withCheckedContinuation { continuation in
            preBootstrapCaptchaContinuation = continuation
            preBootstrapCaptcha = PreBootstrapCaptchaChallenge(url: url)
        }
    }

    @MainActor
    private func completePreBootstrapCaptcha(_ result: PreBootstrapCaptchaResult) {
        guard let continuation = preBootstrapCaptchaContinuation else { return }
        preBootstrapCaptchaContinuation = nil
        preBootstrapCaptcha = nil
        continuation.resume(returning: result)
    }

    private func preBootstrapError(_ message: String) -> NSError {
        NSError(domain: "VBridge.WDTTPreBootstrap", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func handleCaptchaRecoveryIfNeeded() {
        guard !isUserInitiatedDisconnect else { return }
        guard let request = loadCaptchaRecoveryRequest() else { return }
        guard request.id != lastHandledCaptchaRecoveryID else { return }

        captchaBridge.clear()
        clearCaptchaRecoveryRequest()
        lastHandledCaptchaRecoveryID = request.id

        guard captchaRecoveryRestartCount < 1 else {
            SharedLogger.error("Captcha recovery restart already attempted for current cycle; not retrying automatically")
            presentConnectionIssue(
                title: "Captcha Recovery Failed",
                message: "The tunnel was reset after a captcha failure, but the next start also failed. Try again manually."
            )
            return
        }

        guard store.selectedProfile != nil else {
            SharedLogger.warning("Captcha recovery requested, but no profile is selected")
            return
        }

        captchaRecoveryRestartCount += 1
        SharedLogger.warning("Captcha session failed; clearing local state and restarting tunnel from scratch")
        resetSpeedTelemetry()
        endLiveActivity(immediate: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard self.vpnStatus == .disconnected || self.vpnStatus == .invalid else { return }
            self.restartAfterCaptchaFailure()
        }
    }

    private func restartAfterCaptchaFailure() {
        guard vpnStatus == .disconnected || vpnStatus == .invalid else { return }
        SharedLogger.info("Restarting tunnel after captcha recovery reset")
        toggleTunnel(resetCaptchaRecoveryState: false)
    }

    private func checkInitialStatus() {
        refreshVBridgeStatus(markInitialLoadComplete: true)
    }

    private func refreshVBridgeStatus(markInitialLoadComplete: Bool = false) {
#if targetEnvironment(macCatalyst)
        let shouldCompleteInitialLoad = markInitialLoadComplete || !hasLoadedInitialStatus
        MacPrivilegedHelperTunnelBackend.fetchStatus { helperStatus in
            let resolvedStatus = helperStatus ?? self.vpnStatus
            if self.isPreparingTunnelStart, self.vpnStatus == .connecting,
               resolvedStatus == .disconnected || resolvedStatus == .invalid {
                return
            }
            self.reconcileLiveActivityIfNeeded(for: resolvedStatus)
            self.applyVPNStatus(resolvedStatus)
            if shouldCompleteInitialLoad {
                self.hasLoadedInitialStatus = true
                self.refreshConnectionProgress()
                self.refreshWidgetTimelines()
                self.lastWidgetRefreshSignature = self.widgetRefreshSignature()
                self.schedulePendingShortcutActionConsumption()
            }
        }
#else
        let shouldCompleteInitialLoad = markInitialLoadComplete || !hasLoadedInitialStatus
        tunnelManagerStore.load { _ in
            DispatchQueue.main.async {
                let currentStatus = self.tunnelManagerStore.status
                if self.isPreparingTunnelStart,
                   self.vpnStatus == .connecting,
                   currentStatus == .disconnected || currentStatus == .invalid {
                    SharedLogger.debug("Ignoring disconnected manager status while preparing tunnel startup")
                    return
                }
                let selectedProfileName = self.store.selectedProfile?.name ?? "VBridge"
                self.reconcileLiveActivityIfNeeded(for: currentStatus)
                self.applyVPNStatus(currentStatus)
                if currentStatus == .connected, let snapshot = VBridgeLiveActivityStore.load() {
                    self.downloadSpeedMbps = snapshot.content.downloadSpeedMbps
                    self.uploadSpeedMbps = snapshot.content.uploadSpeedMbps
                    if let pingSamples = snapshot.content.pingSamples {
                        self.currentConnectivityPings = pingSamples.map(ConnectionPingSample.init(shared:))
                    }
                }
                if shouldCompleteInitialLoad {
                    self.syncLiveActivityState(
                        profileName: selectedProfileName,
                        phase: self.liveActivityPhase(for: currentStatus)
                    )
                    self.hasLoadedInitialStatus = true
                    self.refreshConnectionProgress()
                    self.refreshWidgetTimelines()
                    self.lastWidgetRefreshSignature = self.widgetRefreshSignature()
                    self.schedulePendingShortcutActionConsumption()
                }
            }
        }
#endif
    }

    private func scheduleSceneActivationRecoveryRefreshes() {
        sceneActivationRefreshTask?.cancel()
        sceneActivationRefreshTask = Task {
            let delays: [UInt64] = [1, 3, 7]
            for delay in delays {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    refreshVBridgeStatus()
                }
            }
        }
    }

    private func reconcileLiveActivityIfNeeded(for status: NEVPNStatus) {
#if !targetEnvironment(macCatalyst)
        guard #available(iOS 16.1, *) else { return }
        guard status == .disconnected || status == .invalid else { return }
        // The saved manager can still report the previous disconnected session
        // while TURN bootstrap and startVPNTunnel are being prepared.
        if !isUserInitiatedDisconnect, vpnStatus == .connecting {
            if isPreparingTunnelStart { return }
            if let connectionStartedAt,
               Date().timeIntervalSince(connectionStartedAt) < tunnelStartStatusGraceInterval { return }
        }

        guard let snapshot = VBridgeLiveActivityStore.load(),
              snapshot.content.phase.isActiveSession || snapshot.content.phase == .unknown else {
            return
        }

        SharedLogger.info(
            "Ending stale Live Activity during status refresh: vpnStatus=\(status.rawValue), activityPhase=\(snapshot.content.phase.rawValue)"
        )
        endLiveActivity(profileName: snapshot.profileName, immediate: true)
#endif
    }

    private func applyVPNStatus(_ newStatus: NEVPNStatus) {
        let previousStatus = vpnStatus
        guard previousStatus != newStatus else { return }

        if newStatus == .disconnected || newStatus == .invalid || newStatus == .disconnecting,
           previousStatus == .connecting,
           !isUserInitiatedDisconnect,
           isPreparingTunnelStart {
            SharedLogger.debug("Ignoring disconnected status until tunnel start has been requested")
            return
        }

        if newStatus == .disconnected || newStatus == .invalid,
           previousStatus == .connecting,
           !isUserInitiatedDisconnect,
           let connectionStartedAt {
            let elapsed = Date().timeIntervalSince(connectionStartedAt)
            if elapsed < tunnelStartStatusGraceInterval {
                let retryDelay = tunnelStartStatusGraceInterval - elapsed + 0.1
                SharedLogger.debug("Ignoring stale disconnected status during tunnel startup")
                DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) {
                    guard self.vpnStatus == .connecting else { return }
                    self.refreshVBridgeStatus()
                }
                return
            }
        }

        let statusName: String = {
            switch newStatus {
            case .connected:     return "Connected"
            case .connecting:    return "Connecting"
            case .disconnected:  return "Disconnected"
            case .disconnecting: return "Disconnecting"
            case .reasserting:   return "Reasserting"
            case .invalid:       return "Invalid"
            @unknown default:    return "Unknown"
            }
        }()
        SharedLogger.info("VPN status: \(statusName)")
        runtimeTelemetryRequestID = nil
        if newStatus == .disconnected || newStatus == .invalid { lastDIONCallURL = nil }
        withAnimation { vpnStatus = newStatus }
        refreshConnectionProgress()
        syncLiveActivityState(for: newStatus)
        refreshWidgetTimelines()

        if newStatus == .connected {
            refreshRuntimeTelemetry()
            isUserInitiatedDisconnect = false
            captchaRecoveryRestartCount = 0
            tunnelReconnectAttempts = 0
            clearCaptchaRecoveryRequest()
            UserNotificationDispatcher.shared.clearConnectionIssueNotification()
            pendingTunnelRestartProfile = nil
            pendingTunnelRestartReason = ""
            cancelTunnelReconnect()
            startTunnelHealthMonitoringIfNeeded()
        } else if newStatus == .disconnected, isUserInitiatedDisconnect {
            isUserInitiatedDisconnect = false
            captchaRecoveryRestartCount = 0
            tunnelReconnectAttempts = 0
            clearCaptchaRecoveryRequest()
            UserNotificationDispatcher.shared.clearConnectionIssueNotification()
            endLiveActivity(immediate: true)
            stopTunnelHealthMonitoring()
            cancelTunnelReconnect()
            if let profile = pendingTunnelRestartProfile {
                let reason = pendingTunnelRestartReason
                pendingTunnelRestartProfile = nil
                pendingTunnelRestartReason = ""
                SharedLogger.info("Restarting active tunnel after settings change: \(reason)")
                connectTunnel(using: profile, resetCaptchaRecoveryState: false)
                return
            }
        } else if newStatus == .disconnected, BypassTunnelControl.isReconnecting {
            // Live Activity controls restart the saved manager directly.
            // Do not race that restart with the UI's crash recovery path.
            stopTunnelHealthMonitoring()
            cancelTunnelReconnect()
        } else if newStatus == .disconnected,
                  previousStatus == .connecting || previousStatus == .reasserting || previousStatus == .connected {
            handleCaptchaRecoveryIfNeeded()
            stopTunnelHealthMonitoring()
            requestTunnelSoftReconnect()
        } else if newStatus == .invalid || newStatus == .disconnecting {
            stopTunnelHealthMonitoring()
            cancelTunnelReconnect()
        }
        if newStatus != .connecting && newStatus != .reasserting {
            cancelConnectWatchdog()
        }
    }

    private func startLogMonitoring() {
        stopLogMonitoring()
        logMonitoringTask = Task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
#if targetEnvironment(macCatalyst)
                    await MainActor.run {
                        refreshConnectionProgress()
                    }
                    await MainActor.run {
                        refreshVBridgeStatus()
                    }
#else
                    await MainActor.run {
                        let signature = widgetRefreshSignature()
                        if signature != lastWidgetRefreshSignature {
                            lastWidgetRefreshSignature = signature
                            refreshWidgetTimelines()
                        }
                        refreshRuntimeTelemetry()
                        refreshConnectionProgress()
                    }
#endif
                } catch {
                    break
                }
            }
        }
    }

    private func stopLogMonitoring() {
        logMonitoringTask?.cancel()
        logMonitoringTask = nil
    }

    private func startTunnelHealthMonitoringIfNeeded() {
        guard tunnelHealthTask == nil else { return }
        tunnelHealthProbeFailures = 0
        tunnelHealthTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled else { return }

                let shouldContinue = await MainActor.run { vpnStatus == .connected || vpnStatus == .reasserting }
                guard shouldContinue else {
                    await MainActor.run { stopTunnelHealthMonitoring() }
                    return
                }

                let probeOk = await probeTunnelProviderHealth()
                guard !Task.isCancelled else { return }
                if probeOk {
                    await MainActor.run {
                        tunnelHealthProbeFailures = 0
                    }
                    continue
                }

                let shouldReconnect = await MainActor.run {
                    tunnelHealthProbeFailures += 1
                    return tunnelHealthProbeFailures >= 2
                }
                if shouldReconnect {
                    await MainActor.run {
                        SharedLogger.warning("Tunnel health probe failed twice; requesting reconnect")
                        stopTunnelHealthMonitoring()
                        reconnectTunnel()
                    }
                    return
                }
            }
        }
    }

    private func stopTunnelHealthMonitoring() {
        tunnelHealthTask?.cancel()
        tunnelHealthTask = nil
        tunnelHealthProbeFailures = 0
    }

    private func requestTunnelSoftReconnect() {
        guard !isUserInitiatedDisconnect else { return }
        guard let profile = store.selectedProfile else { return }
        guard tunnelReconnectTask == nil else { return }
        guard tunnelReconnectAttempts < 1 else {
            SharedLogger.warning("Unexpected disconnect already retried once; not reconnecting automatically")
            return
        }

        tunnelReconnectAttempts += 1
        SharedLogger.warning("Unexpected tunnel disconnect detected; requesting provider reconnect")
        tunnelReconnectTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard tunnelReconnectTask != nil else { return }
            tunnelReconnectTask = nil
            guard vpnStatus == .disconnected || vpnStatus == .invalid else { return }
            guard !isUserInitiatedDisconnect else { return }
            let softReconnectSucceeded = await requestProviderSoftReconnect()
            if softReconnectSucceeded {
                SharedLogger.info("Provider reconnect requested successfully")
                return
            }
            SharedLogger.warning("Provider reconnect unavailable; falling back to full tunnel restart")
            connectTunnel(using: profile, resetCaptchaRecoveryState: false)
        }
    }

    private func cancelTunnelReconnect() {
        tunnelReconnectTask?.cancel()
        tunnelReconnectTask = nil
    }

    private func requestProviderSoftReconnect() async -> Bool {
        guard SharedLogger.hasAppGroupContainer else {
            SharedLogger.info("Provider soft reconnect unavailable: App Group IPC disabled in this build")
            return false
        }

        return await withCheckedContinuation { continuation in
            guard let manager = tunnelManagerStore.manager,
                  let session = manager.connection as? NETunnelProviderSession else {
                continuation.resume(returning: false)
                return
            }

            do {
                try session.sendProviderMessage(Data("vbridge_provider_reconnect".utf8)) { response in
                    guard let response,
                          let text = String(data: response, encoding: .utf8) else {
                        continuation.resume(returning: false)
                        return
                    }
                    continuation.resume(returning: text == "ok")
                }
            } catch {
                SharedLogger.warning("Provider soft reconnect send failed: \(error.localizedDescription)")
                continuation.resume(returning: false)
            }
        }
    }

    private func probeTunnelProviderHealth() async -> Bool {
        guard SharedLogger.hasAppGroupContainer else {
            return true
        }

        return await withCheckedContinuation { continuation in
            guard let manager = tunnelManagerStore.manager,
                  let session = manager.connection as? NETunnelProviderSession,
                  session.status == .connected || session.status == .reasserting else {
                continuation.resume(returning: false)
                return
            }

            do {
                try session.sendProviderMessage(Data("vbridge_provider_probe".utf8)) { response in
                    guard let response,
                          let text = String(data: response, encoding: .utf8),
                          text.contains("alive handle=") else {
                        continuation.resume(returning: false)
                        return
                    }
                    continuation.resume(returning: true)
                }
            } catch {
                SharedLogger.warning("Tunnel health probe send failed: \(error.localizedDescription)")
                continuation.resume(returning: false)
            }
        }
    }

    @MainActor
    private func refreshRuntimeTelemetry() {
        guard runtimeTelemetryRequestID == nil,
              vpnStatus == .connected || vpnStatus == .reasserting,
              let manager = tunnelManagerStore.manager,
              let session = manager.connection as? NETunnelProviderSession,
              let configuration = (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration,
              let data = try? JSONSerialization.data(withJSONObject: ["command": "get_runtime_status"]) else { return }
        let requestID = UUID()
        runtimeTelemetryRequestID = requestID
        // Fall back to the authenticated loopback channel if system messaging
        // is unavailable in this re-signed build. Neither needs an App Group.
        ProviderControlChannel.send(data, session: session, configuration: configuration) { response in
            guard runtimeTelemetryRequestID == requestID else { return }
            runtimeTelemetryRequestID = nil
            guard vpnStatus == .connected || vpnStatus == .reasserting,
                  session.status == .connected || session.status == .reasserting,
                  let response,
                  let stats = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any],
                  let active = (stats["active_workers"] ?? stats["active_conns"]) as? Int else { return }
            let target = (stats["target_workers"] as? Int).flatMap { $0 > 0 ? $0 : nil }
                ?? store.selectedProfile.map(effectiveConnectionTarget(for:)) ?? 1
            VBridgeLiveActivityStore.publishConnectionTelemetry(active: max(active, 0), total: target)
            VBridgeLiveActivityStore.update(bypassEnabled: stats["bypass_enabled"] as? Bool,
                                           trustedWiFiActive: stats["trusted_wifi_active"] as? Bool)
            if let callURL = stats["call_url"] as? String, callURL != lastDIONCallURL,
               let url = URL(string: callURL), url.scheme == "https", url.host == "dion.vc", url.path.hasPrefix("/event/") {
                lastDIONCallURL = callURL
                SharedLogger.info("Using DION Call, URL Call: \(callURL)")
            }
            refreshConnectionProgress()
        }
    }

    private func refreshConnectionProgress() {
        let profile = store.selectedProfile
        let profileName = profile?.name ?? "VBridge"
        let target = profile.map(effectiveConnectionTarget(for:))

        guard vpnStatus == .connecting || vpnStatus == .connected || vpnStatus == .reasserting else {
            if let target {
                let fallbackProgress = vpnStatus == .connected ? target : 0
                connectionProgressText = "\(fallbackProgress)/\(target)"
                let remaining = estimatedRemainingSeconds(activeConnections: fallbackProgress, totalConnections: target)
                syncLiveActivityState(
                    profileName: profileName,
                    phase: liveActivityPhase(for: vpnStatus),
                    activeConnections: fallbackProgress,
                    totalConnections: target,
                    relayIP: latestRelayIPFromLogs(),
                    estimatedRemainingSeconds: remaining
                )
            } else {
                connectionProgressText = "0/0"
                syncLiveActivityState(profileName: profileName, phase: liveActivityPhase(for: vpnStatus))
            }
            return
        }

        if let progress = latestConnectionProgressFromLogs() {
            let progressText = "\(progress.active)/\(progress.total)"
            connectionProgressText = progressText
            let estimatedRemainingSeconds = estimatedRemainingSeconds(
                activeConnections: progress.active,
                totalConnections: progress.total
            )
            syncLiveActivityState(
                profileName: profileName,
                phase: liveActivityPhase(for: vpnStatus),
                activeConnections: progress.active,
                totalConnections: progress.total,
                relayIP: latestRelayIPFromLogs(),
                estimatedRemainingSeconds: estimatedRemainingSeconds
            )
        } else if let target {
            let fallbackProgress = vpnStatus == .connected ? target : 0
            connectionProgressText = "\(fallbackProgress)/\(target)"
            syncLiveActivityState(
                profileName: profileName,
                phase: liveActivityPhase(for: vpnStatus),
                activeConnections: fallbackProgress,
                totalConnections: target,
                relayIP: latestRelayIPFromLogs(),
                estimatedRemainingSeconds: estimatedRemainingSeconds(activeConnections: fallbackProgress, totalConnections: target)
            )
        } else {
            connectionProgressText = "0/0"
            syncLiveActivityState(profileName: profileName, phase: liveActivityPhase(for: vpnStatus))
        }

        if vpnStatus == .connected {
            let currentActiveConnections = latestConnectionProgressFromLogs()?.active ?? 0
            if lastSpeedMeasurementActiveConnections == nil || currentActiveConnections > (lastSpeedMeasurementActiveConnections ?? -1) {
                requestSpeedMeasurement(profileName: profileName, activeConnections: currentActiveConnections)
            }
        } else {
            cancelSpeedTest()
        }
    }

    private func handleWidgetURL(_ url: URL) -> Bool {
        guard url.scheme == "vbridge" else {
            return false
        }

        switch url.host?.lowercased() {
        case "refresh":
            refreshWidgetTimelines()
        case "toggle":
            Task { @MainActor in PendingShortcutActionStore.store(.toggle) }
        case "connect":
            Task { @MainActor in PendingShortcutActionStore.store(.connect) }
        case "disconnect":
            Task { @MainActor in PendingShortcutActionStore.store(.disconnect) }
        case "reconnect":
            Task { @MainActor in PendingShortcutActionStore.store(.reconnect) }
        default:
            return false
        }

        schedulePendingShortcutActionConsumption()
        return true
    }

    private func handleDeploySettingsURL(_ url: URL) -> Bool {
        guard url.absoluteString.lowercased().hasPrefix(ConfigParser.deploySettingsScheme) else {
            return false
        }
        do {
            try applyDeploySettings(try ConfigParser.parseDeploySettings(from: url.absoluteString))
            SharedLogger.info("Server deploy settings imported from URL")
            showAlert(title: "Server Imported", message: "Deploy server settings were saved.")
        } catch {
            SharedLogger.error("Server settings URL import failed: \(error.localizedDescription)")
            showAlert(title: "Import Error", message: error.localizedDescription)
        }
        return true
    }

    private func handleConnectionURL(_ url: URL) -> Bool {
        let raw = url.absoluteString
        let lowered = raw.lowercased()
        guard lowered.hasPrefix(ConfigParser.wdttScheme) || lowered.hasPrefix(ConfigParser.csqttScheme) else {
            return false
        }

        do {
            let importedProfile: VPNProfile
            if lowered.hasPrefix(ConfigParser.csqttScheme) {
                importedProfile = try profile(fromCSQTT: try ConfigParser.parseCSQTT(from: raw), fallbackName: "CSQTT")
            } else {
                importedProfile = profile(fromWDTT: try ConfigParser.parseWDTT(from: raw), fallbackName: "WDTT")
            }
            guard store.addProfile(importedProfile) else {
                throw ClientSubscriptionFailure(code: "storage", message: store.persistenceError ?? "Unable to save profile.")
            }
            SharedLogger.info("Profile \"\(store.selectedProfile?.name ?? "")\" imported from URL")
            showAlert(title: "Success", message: "Profile \"\(store.selectedProfile?.name ?? "")\" imported.")
        } catch {
            SharedLogger.error("URL import failed: \(error.localizedDescription)")
            showAlert(title: "Import Error", message: error.localizedDescription)
        }
        return true
    }

    private func refreshWidgetTimelines() {
#if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: "VBridgeWidget")
#if !targetEnvironment(macCatalyst)
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadControls(ofKind: VBridgeControlKind.connect)
        }
#endif
#endif
    }

    private func widgetRefreshSignature() -> String {
        guard let snapshot = VBridgeLiveActivityStore.load() else {
            return ""
        }

        let content = snapshot.content
        return [
            snapshot.profileName,
            content.phase.rawValue,
            content.progressText ?? "",
            content.relayIP ?? "",
            content.estimatedRemainingSeconds.map(String.init) ?? ""
        ].joined(separator: "|")
    }

    private func schedulePendingShortcutActionConsumption() {
        pendingShortcutActionTask?.cancel()
        pendingShortcutActionTask = Task {
            if await MainActor.run(body: consumePendingShortcutActionIfReady) {
                return
            }

            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                if await MainActor.run(body: consumePendingShortcutActionIfReady) {
                    return
                }
            }
        }
    }

    @discardableResult
    private func consumePendingShortcutActionIfReady() -> Bool {
        guard hasLoadedInitialStatus else {
            return false
        }
        guard let action = PendingShortcutActionStore.consume() else {
            return false
        }

        switch action {
        case .toggle:
            toggleTunnel()
        case .connect:
            if vpnStatus == .disconnected || vpnStatus == .invalid {
                toggleTunnel()
            }
        case .disconnect:
            if vpnStatus == .connected || vpnStatus == .connecting || vpnStatus == .reasserting {
                toggleTunnel()
            }
        case .reconnect:
            reconnectTunnel()
        }
        return true
    }

    private func reconnectTunnel() {
        guard let profile = store.selectedProfile else { return }

        switch vpnStatus {
        case .connected, .connecting, .reasserting:
            pendingTunnelRestartProfile = profile
            pendingTunnelRestartReason = "Reconnect requested from Live Activity"
            SharedLogger.info("Queued tunnel reconnect from Live Activity")
            toggleTunnel(resetCaptchaRecoveryState: false)
        case .disconnected, .invalid:
            SharedLogger.info("Starting tunnel reconnect from disconnected state")
            connectTunnel(using: profile, resetCaptchaRecoveryState: false)
        default:
            SharedLogger.info("Reconnect requested while tunnel is transitioning; waiting for disconnect")
            pendingTunnelRestartProfile = profile
            pendingTunnelRestartReason = "Reconnect requested from Live Activity"
        }
    }

    private enum MTUDetectionError: LocalizedError {
        case profileNotFound
        case notWDTT
        case connectFailed(Int)
        case speedTestFailed(Int)

        var errorDescription: String? {
            switch self {
            case .profileNotFound:
                return "The selected profile was not found."
            case .notWDTT:
                return "Autodetect MTU is available only for WDTT profiles."
            case .connectFailed(let mtu):
                return "Failed to reconnect the tunnel with MTU \(mtu)."
            case .speedTestFailed(let mtu):
                return "Speed test failed for MTU \(mtu)."
            }
        }
    }

    private func autodetectWDTTMtu(for profileID: UUID) async throws -> Int {
        let candidates = [1280, 1320, 1360, 1420, 1440]
        let originalSelection = await MainActor.run { store.selectedProfileID }

        guard var profile = await MainActor.run(body: {
            store.profiles.first(where: { $0.id == profileID })
        }) else {
            throw MTUDetectionError.profileNotFound
        }
        guard profile.transportMode == .wdtt else {
            throw MTUDetectionError.notWDTT
        }

        var bestMTU = profile.wdttTunnelMTU ?? candidates[0]
        var bestDownload = -1.0
        var bestUpload = -1.0

        for mtu in candidates {
            profile.wdttTunnelMTU = mtu
            await MainActor.run {
                if let idx = store.profiles.firstIndex(where: { $0.id == profile.id }) {
                    store.profiles[idx] = profile
                    store.selectedProfileID = profile.id
                    store.save()
                }
            }

            try await applyAutodetectProfile(profile)
            let connected = try await waitForTunnelConnected(timeoutSeconds: 150)
            guard connected else {
                throw MTUDetectionError.connectFailed(mtu)
            }

            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let result = await runSpeedTest()
            guard result.downloadMbps != nil || result.uploadMbps != nil else {
                throw MTUDetectionError.speedTestFailed(mtu)
            }

            let download = result.downloadMbps ?? 0
            let upload = result.uploadMbps ?? 0
            if download > bestDownload || (download == bestDownload && upload > bestUpload) {
                bestDownload = download
                bestUpload = upload
                bestMTU = mtu
            }
        }

        profile.wdttTunnelMTU = bestMTU
        await MainActor.run {
            if let idx = store.profiles.firstIndex(where: { $0.id == profile.id }) {
                store.profiles[idx] = profile
                if let originalSelection {
                    store.selectedProfileID = originalSelection
                }
                store.save()
            }
        }
        try await applyAutodetectProfile(profile)
        _ = try await waitForTunnelConnected(timeoutSeconds: 150)
        return bestMTU
    }

    private func applyAutodetectProfile(_ profile: VPNProfile) async throws {
        await MainActor.run {
            switch vpnStatus {
            case .connected, .connecting, .reasserting:
                queueActiveTunnelRestart(using: profile, reason: "WDTT MTU autodetect")
            case .disconnected, .invalid:
                connectTunnel(using: profile, resetCaptchaRecoveryState: false)
            default:
                queueActiveTunnelRestart(using: profile, reason: "WDTT MTU autodetect")
            }
        }
    }

    private func waitForTunnelConnected(timeoutSeconds: Int) async throws -> Bool {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while Date() < deadline {
            let status = await MainActor.run { vpnStatus }
            switch status {
            case .connected:
                return true
            case .invalid:
                return false
            default:
                break
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    private func latestConnectionProgressFromLogs() -> (active: Int, total: Int)? {
        if let telemetry = VBridgeLiveActivityStore.connectionTelemetry() {
            return telemetry
        }
        guard let content = VBridgeLiveActivityStore.load()?.content,
              let active = content.activeConnections,
              let total = content.totalConnections else { return nil }
        return (active, total)
    }

    private func latestRelayIPFromLogs() -> String? {
        VBridgeLiveActivityStore.load()?.content.relayIP
    }

    private func estimatedRemainingSeconds(
        activeConnections: Int,
        totalConnections: Int,
    ) -> Int? {
        guard let connectionStartedAt else { return nil }
        guard totalConnections > 0 else { return nil }
        guard activeConnections >= 0 else { return nil }

        let fraction = Double(activeConnections) / Double(totalConnections)
        guard fraction > 0, fraction < 1 else { return nil }

        let elapsed = Date().timeIntervalSince(connectionStartedAt)
        guard elapsed > 0 else { return nil }

        let estimatedTotal = elapsed / fraction
        let remaining = max(Int((estimatedTotal - elapsed).rounded(.up)), 0)
        return remaining
    }

    private func liveActivityPhase(for status: NEVPNStatus) -> VBridgeLiveActivityPhase {
        switch status {
        case .connected:
            return .connected
        case .connecting, .reasserting:
            return .connecting
        case .disconnecting:
            return .disconnecting
        case .disconnected, .invalid:
            return .disconnected
        @unknown default:
            return .unknown
        }
    }

    @MainActor
    private func beginLiveActivity(for profile: VPNProfile, targetWorkers: Int) {
        guard #available(iOS 16.1, *) else { return }
        VBridgeLiveActivityCoordinator.shared.sync(
            profileName: profile.name,
            phase: .connecting,
            activeConnections: 0,
            totalConnections: targetWorkers,
            relayIP: nil,
            estimatedRemainingSeconds: nil
        )
    }

    private func resetSpeedTelemetry() {
        speedTestTask?.cancel()
        speedTestTask = nil
        speedTestDebounceTask?.cancel()
        speedTestDebounceTask = nil
        downloadSpeedMbps = nil
        uploadSpeedMbps = nil
        speedTestISPName = nil
        speedTestIPAddress = nil
        lastSpeedMeasurementActiveConnections = nil
        speedTestNeedsRerun = false
        speedTestRerunProfileName = nil
        currentConnectivityPings = ConnectionPingSample.placeholderSamples
    }

    private func requestSpeedMeasurement(profileName: String, activeConnections: Int? = nil) {
        guard #available(iOS 16.1, *) else { return }
        guard vpnStatus == .connected else { return }

        if let activeConnections {
            lastSpeedMeasurementActiveConnections = activeConnections
        } else if lastSpeedMeasurementActiveConnections == nil {
            lastSpeedMeasurementActiveConnections = latestConnectionProgressFromLogs()?.active ?? 0
        }

        if speedTestTask != nil {
            speedTestNeedsRerun = true
            speedTestRerunProfileName = profileName
            SharedLogger.info("Speed test already running; queued rerun")
            return
        }

        speedTestNeedsRerun = false
        speedTestRerunProfileName = nil
        speedTestTask = Task(priority: .utility) { [profileName] in
            async let pingSamples = ConnectionPingSample.loadAll()
            let result = await runSpeedTest()
            let resolvedPingSamples = await pingSamples
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self.speedTestTask = nil
                guard self.vpnStatus == .connected else { return }
                self.downloadSpeedMbps = result.downloadMbps
                self.uploadSpeedMbps = result.uploadMbps
                self.speedTestISPName = result.ispName
                self.speedTestIPAddress = result.ipAddress
                self.currentConnectivityPings = resolvedPingSamples

                let progress = self.latestConnectionProgressFromLogs()
                self.syncLiveActivityState(
                    profileName: profileName,
                    phase: .connected,
                    activeConnections: progress?.active,
                    totalConnections: progress?.total,
                    relayIP: self.latestRelayIPFromLogs(),
                    estimatedRemainingSeconds: nil,
                    downloadSpeedMbps: result.downloadMbps,
                    uploadSpeedMbps: result.uploadMbps,
                    ispName: result.ispName,
                    ipAddress: result.ipAddress,
                    pingSamples: resolvedPingSamples.map(\.sharedRepresentation)
                )
                self.refreshWidgetTimelines()

                SharedLogger.info(
                    String(
                        format: "Speed telemetry: download=%@ upload=%@ isp=%@ ip=%@",
                        self.formattedSpeed(result.downloadMbps),
                        self.formattedSpeed(result.uploadMbps),
                        result.ispName ?? "unknown",
                        result.ipAddress ?? "unknown"
                    )
                )

                let shouldRerun = self.speedTestNeedsRerun && self.vpnStatus == .connected
                let rerunProfileName = self.speedTestRerunProfileName ?? profileName
                self.speedTestNeedsRerun = false
                self.speedTestRerunProfileName = nil

                if shouldRerun {
                    let rerunActiveConnections = self.latestConnectionProgressFromLogs()?.active
                    self.requestSpeedMeasurement(
                        profileName: rerunProfileName,
                        activeConnections: rerunActiveConnections
                    )
                }
            }
        }
    }

    @MainActor
    private func syncLiveActivityState(
        profileName: String,
        phase: VBridgeLiveActivityPhase,
        activeConnections: Int? = nil,
        totalConnections: Int? = nil,
        relayIP: String? = nil,
        estimatedRemainingSeconds: Int? = nil,
        downloadSpeedMbps: Double? = nil,
        uploadSpeedMbps: Double? = nil,
        ispName: String? = nil,
        ipAddress: String? = nil,
        pingSamples: [VBridgePingSample]? = nil
    ) {
        guard #available(iOS 16.1, *) else { return }
        VBridgeLiveActivityCoordinator.shared.sync(
            profileName: profileName,
            phase: phase,
            activeConnections: activeConnections,
            totalConnections: totalConnections,
            relayIP: relayIP,
            estimatedRemainingSeconds: estimatedRemainingSeconds,
            downloadSpeedMbps: downloadSpeedMbps,
            uploadSpeedMbps: uploadSpeedMbps,
            ispName: ispName,
            ipAddress: ipAddress,
            pingSamples: pingSamples
        )
    }

    private func syncLiveActivityState(for status: NEVPNStatus) {
        let profileName = store.selectedProfile?.name ?? "VBridge"
        let phase = liveActivityPhase(for: status)
        let progress = latestConnectionProgressFromLogs()

        if phase == .disconnected {
            cancelSpeedTest()
            resetSpeedTelemetry()
            endLiveActivity(profileName: profileName, immediate: true)
            return
        }

        syncLiveActivityState(
            profileName: profileName,
            phase: phase,
            activeConnections: progress?.active,
            totalConnections: progress?.total,
            relayIP: latestRelayIPFromLogs(),
            estimatedRemainingSeconds: progress.flatMap {
                estimatedRemainingSeconds(activeConnections: $0.active, totalConnections: $0.total)
            }
        )

        if phase != .connected {
            cancelSpeedTest()
            resetSpeedTelemetry()
        }
    }

    @MainActor
    private func endLiveActivity(profileName: String? = nil, immediate: Bool) {
        guard #available(iOS 16.1, *) else { return }
        let resolvedProfileName = profileName ?? store.selectedProfile?.name ?? "VBridge"
        resetSpeedTelemetry()
        VBridgeLiveActivityCoordinator.shared.end(
            profileName: resolvedProfileName,
            finalPhase: .disconnected,
            immediate: immediate
        )
    }

    private func cancelSpeedTest() {
        speedTestTask?.cancel()
        speedTestTask = nil
    }

    private func runSpeedTest() async -> SpeedMeasurementResult {
        SharedLogger.info("Speed test started")
        async let publicIPInfo = PublicIPInfoService().fetch()

        let downloadMbps = await measureCloudflareDownloadSpeed()
        if Task.isCancelled {
            return SpeedMeasurementResult(downloadMbps: nil, uploadMbps: nil, ispName: nil, ipAddress: nil)
        }
        SharedLogger.info("Speed test download result: \(formattedSpeed(downloadMbps))")

        let uploadMbps = await measureCloudflareUploadSpeed()
        if Task.isCancelled {
            return SpeedMeasurementResult(downloadMbps: nil, uploadMbps: nil, ispName: nil, ipAddress: nil)
        }
        SharedLogger.info("Speed test upload result: \(formattedSpeed(uploadMbps))")

        let resolvedPublicIPInfo = await publicIPInfo

        if downloadMbps != nil || uploadMbps != nil {
            return SpeedMeasurementResult(
                downloadMbps: downloadMbps,
                uploadMbps: uploadMbps,
                ispName: resolvedPublicIPInfo?.ispName,
                ipAddress: resolvedPublicIPInfo?.ipAddress
            )
        }

        SharedLogger.warning("Cloudflare speed test returned no usable result, falling back to runtime byte sampling")
        let runtimeResult = await measureRuntimeSpeedFallback()
        return SpeedMeasurementResult(
            downloadMbps: runtimeResult.downloadMbps,
            uploadMbps: runtimeResult.uploadMbps,
            ispName: resolvedPublicIPInfo?.ispName ?? runtimeResult.ispName,
            ipAddress: resolvedPublicIPInfo?.ipAddress ?? runtimeResult.ipAddress
        )
    }

    private func measureCloudflareDownloadSpeed() async -> Double? {
        let candidateSizes = [250_000, 1_000_000, 5_000_000, 10_000_000]
        var lastMbps: Double?
        for size in candidateSizes {
            guard !Task.isCancelled else { return nil }
            SharedLogger.info("Speed test download attempt bytes=\(size)")
            if let sample = await measureCloudflareDownloadSample(byteCount: size) {
                lastMbps = sample.mbps
                SharedLogger.info(
                    String(
                        format: "Speed test download sample bytes=%d elapsed=%.3fs rate=%@",
                        size,
                        sample.elapsed,
                        formattedSpeed(sample.mbps)
                    )
                )
                if sample.elapsed >= 1.25 {
                    return sample.mbps
                }
            } else {
                SharedLogger.warning("Speed test download sample failed for bytes=\(size)")
            }
        }
        return lastMbps
    }

    private func measureCloudflareUploadSpeed() async -> Double? {
        let candidateSizes = [1_000_000, 5_000_000, 10_000_000, 25_000_000]
        var lastMbps: Double?
        for size in candidateSizes {
            guard !Task.isCancelled else { return nil }
            SharedLogger.info("Speed test upload attempt bytes=\(size)")
            if let sample = await measureCloudflareUploadSample(byteCount: size) {
                lastMbps = sample.mbps
                SharedLogger.info(
                    String(
                        format: "Speed test upload sample bytes=%d elapsed=%.3fs rate=%@",
                        size,
                        sample.elapsed,
                        formattedSpeed(sample.mbps)
                    )
                )
                if sample.elapsed >= 1.25 {
                    return sample.mbps
                }
            } else {
                SharedLogger.warning("Speed test upload sample failed for bytes=\(size)")
            }
        }
        return lastMbps
    }

    private func measureCloudflareDownloadSample(byteCount: Int) async -> (mbps: Double, elapsed: TimeInterval)? {
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=\(byteCount)") else {
            return nil
        }

        let expectedTransferSeconds = Double(byteCount) * 8.0 / 250_000.0
        let requestTimeout = min(max(expectedTransferSeconds * 1.5, 20), 90)
        let resourceTimeout = min(requestTimeout + 15, 120)

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        let session = URLSession(configuration: config)

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: requestTimeout
        )
        request.httpMethod = "GET"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")

        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled else { return nil }
            guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else {
                if let http = response as? HTTPURLResponse {
                    SharedLogger.warning("Speed test download HTTP status=\(http.statusCode) bytes=\(byteCount)")
                } else {
                    SharedLogger.warning("Speed test download returned non-HTTP response for bytes=\(byteCount)")
                }
                return nil
            }
            let elapsed = max(Date().timeIntervalSince(start), 0.001)
            let effectiveBytes = max(data.count, byteCount)
            let mbps = Double(effectiveBytes) * 8.0 / elapsed / 1_000_000.0
            return (mbps, elapsed)
        } catch {
            let nsError = error as NSError
            SharedLogger.warning(
                "Speed test download request failed for bytes=\(byteCount) code=\(nsError.code): \(error.localizedDescription)"
            )
            return nil
        }
    }

    private func measureCloudflareUploadSample(byteCount: Int) async -> (mbps: Double, elapsed: TimeInterval)? {
        guard let url = URL(string: "https://speed.cloudflare.com/__up") else {
            return nil
        }

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.httpBody = Data(repeating: 0, count: byteCount)

        let start = Date()
        do {
            let (_, response) = try await session.data(for: request)
            guard !Task.isCancelled else { return nil }
            guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else {
                if let http = response as? HTTPURLResponse {
                    SharedLogger.warning("Speed test upload HTTP status=\(http.statusCode) bytes=\(byteCount)")
                } else {
                    SharedLogger.warning("Speed test upload returned non-HTTP response for bytes=\(byteCount)")
                }
                return nil
            }
            let elapsed = max(Date().timeIntervalSince(start), 0.001)
            let mbps = Double(byteCount) * 8.0 / elapsed / 1_000_000.0
            return (mbps, elapsed)
        } catch {
            SharedLogger.warning("Speed test upload request failed for bytes=\(byteCount): \(error.localizedDescription)")
            return nil
        }
    }

    private func measureRuntimeSpeedFallback() async -> SpeedMeasurementResult {
        SharedLogger.info("Speed test runtime fallback started")
        guard let firstSample = await sampleRuntimeTransferBytes() else {
            SharedLogger.warning("Speed test runtime fallback failed: could not read first runtime sample")
            return SpeedMeasurementResult(downloadMbps: nil, uploadMbps: nil, ispName: nil, ipAddress: nil)
        }

        let start = Date()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard !Task.isCancelled else {
            return SpeedMeasurementResult(downloadMbps: nil, uploadMbps: nil, ispName: nil, ipAddress: nil)
        }

        guard let secondSample = await sampleRuntimeTransferBytes() else {
            SharedLogger.warning("Speed test runtime fallback failed: could not read second runtime sample")
            return SpeedMeasurementResult(downloadMbps: nil, uploadMbps: nil, ispName: nil, ipAddress: nil)
        }

        let elapsed = max(Date().timeIntervalSince(start), 0.001)
        let downloadDelta = secondSample.downloadBytes >= firstSample.downloadBytes
            ? secondSample.downloadBytes - firstSample.downloadBytes
            : 0
        let uploadDelta = secondSample.uploadBytes >= firstSample.uploadBytes
            ? secondSample.uploadBytes - firstSample.uploadBytes
            : 0

        let downloadMbps = Double(downloadDelta) * 8.0 / elapsed / 1_000_000.0
        let uploadMbps = Double(uploadDelta) * 8.0 / elapsed / 1_000_000.0
        SharedLogger.info(
            String(
                format: "Speed test runtime fallback result: download=%@ upload=%@",
                formattedSpeed(downloadMbps),
                formattedSpeed(uploadMbps)
            )
        )
        return SpeedMeasurementResult(
            downloadMbps: downloadMbps,
            uploadMbps: uploadMbps,
            ispName: nil,
            ipAddress: nil
        )
    }

    private func telemetryBadge(title: String, value: String, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? .white.opacity(0.84) : .black.opacity(0.72))

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(colorScheme == .dark ? .white.opacity(0.66) : .black.opacity(0.58))
                Text(value)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(colorScheme == .dark ? .white : .black)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    private func pingBadge(_ sample: ConnectionPingSample) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(verbatim: sample.badgeText)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(colorScheme == .dark ? .white : .black)
                Circle()
                    .fill(sample.dotColor)
                    .frame(width: 5, height: 5)
                Spacer(minLength: 0)
                Text(verbatim: sample.compactLatencyText)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(colorScheme == .dark ? .white.opacity(0.74) : .black.opacity(0.74))
            }

            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(sample.dotCount > index ? sample.dotColor : (colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08)))
                        .frame(width: 8, height: 3)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func connectionTelemetrySection() -> some View {
        let statusLabel: String = {
            switch vpnStatus {
            case .connected:
                return "Connected"
            case .connecting, .reasserting:
                return "Connecting"
            default:
                return "Offline"
            }
        }()

        let progressLabel: String = {
            if let connectionProgressText {
                return connectionProgressText
            }
            return "0/0"
        }()

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(progressLabel)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(colorScheme == .dark ? .white.opacity(0.82) : .black.opacity(0.78))

                Spacer(minLength: 0)

                Text(statusLabel)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(colorScheme == .dark ? .white.opacity(0.66) : .black.opacity(0.54))
            }

            HStack(spacing: 8) {
                telemetryBadge(
                    title: "Download",
                    value: formattedSpeed(downloadSpeedMbps),
                    systemImage: "arrow.down.circle.fill"
                )

                telemetryBadge(
                    title: "Upload",
                    value: formattedSpeed(uploadSpeedMbps),
                    systemImage: "arrow.up.circle.fill"
                )
            }

            telemetryBadge(
                title: "ISP",
                value: speedTestISPName ?? "--",
                systemImage: "network"
            )

            telemetryBadge(
                title: "IP",
                value: speedTestIPAddress ?? "--",
                systemImage: "location.fill"
            )

            HStack(spacing: 8) {
                ForEach(currentConnectivityPings, id: \.name) { sample in
                    pingBadge(sample)
                }
            }
        }
        .padding(.top, 4)
    }

    private func sampleRuntimeTransferBytes() async -> (downloadBytes: UInt64, uploadBytes: UInt64)? {
        return await withCheckedContinuation { continuation in
            guard let manager = tunnelManagerStore.manager,
                  let session = manager.connection as? NETunnelProviderSession,
                  session.status == .connected else {
                continuation.resume(returning: nil)
                return
            }

            guard (try? session.sendProviderMessage(Data([0]), responseHandler: { response in
                guard let response,
                      let settings = String(data: response, encoding: .utf8),
                      let totals = runtimeTransferBytes(from: settings) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: totals)
            })) != nil else {
                continuation.resume(returning: nil)
                return
            }
        }
    }

    private func runtimeTransferBytes(from settings: String) -> (downloadBytes: UInt64, uploadBytes: UInt64)? {
        var totalDownloadBytes: UInt64 = 0
        var totalUploadBytes: UInt64 = 0
        var currentDownloadBytes: UInt64?
        var currentUploadBytes: UInt64?
        var inPeerSection = false
        var sawPeer = false
        var currentPeerStarted = false

        func finalizePeer() {
            guard currentPeerStarted else { return }
            sawPeer = true
            totalDownloadBytes &+= currentDownloadBytes ?? 0
            totalUploadBytes &+= currentUploadBytes ?? 0
            currentDownloadBytes = nil
            currentUploadBytes = nil
            currentPeerStarted = false
        }

        for rawLine in settings.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                if inPeerSection {
                    finalizePeer()
                }
                inPeerSection = false
                continue
            }

            guard let equalsIndex = line.firstIndex(of: "=") else { continue }
            let key = line[..<equalsIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = line[line.index(after: equalsIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)

            if key == "public_key" {
                if inPeerSection {
                    finalizePeer()
                }
                inPeerSection = true
                currentPeerStarted = true
                continue
            }

            guard inPeerSection else { continue }

            if key == "rx_bytes" {
                currentDownloadBytes = UInt64(value)
            } else if key == "tx_bytes" {
                currentUploadBytes = UInt64(value)
            }
        }

        if inPeerSection {
            finalizePeer()
        }

        return sawPeer ? (totalDownloadBytes, totalUploadBytes) : nil
    }

    private func dnsSettingsChanged(from previous: VPNProfile, to current: VPNProfile) -> Bool {
        previous.dnsMode != current.dnsMode
            || previous.dnsPrimary != current.dnsPrimary
            || previous.dnsSecondary != current.dnsSecondary
    }

    private func profilesMatchOutsideDNS(_ lhs: VPNProfile, _ rhs: VPNProfile) -> Bool {
        var lhsCopy = lhs
        var rhsCopy = rhs
        lhsCopy.dnsMode = .server
        lhsCopy.dnsPrimary = ""
        lhsCopy.dnsSecondary = ""
        rhsCopy.dnsMode = .server
        rhsCopy.dnsPrimary = ""
        rhsCopy.dnsSecondary = ""
        return lhsCopy == rhsCopy
    }

    private func applyLiveDNSUpdate(profile: VPNProfile) async -> Bool {
        return await withCheckedContinuation { continuation in
            guard let manager = tunnelManagerStore.manager,
                  let session = manager.connection as? NETunnelProviderSession,
                  session.status == .connected else {
                continuation.resume(returning: false)
                return
            }

            struct DNSUpdateRequest: Encodable {
                let command: String
                let mode: String
                let primary: String
                let secondary: String
            }

            struct DNSUpdateResponse: Decodable {
                let ok: Bool
                let requiresRestart: Bool
                let message: String
            }

            let request = DNSUpdateRequest(
                command: "update_dns",
                mode: profile.dnsMode.rawValue,
                primary: profile.dnsPrimary,
                secondary: profile.dnsSecondary
            )

            guard let payload = try? JSONEncoder().encode(request) else {
                continuation.resume(returning: false)
                return
            }

            do {
                try session.sendProviderMessage(payload) { response in
                    guard let response,
                          let decoded = try? JSONDecoder().decode(DNSUpdateResponse.self, from: response) else {
                        continuation.resume(returning: false)
                        return
                    }
                    if decoded.ok {
                        SharedLogger.info("Applied live DNS update for profile \"\(profile.name)\": \(decoded.message)")
                    } else {
                        SharedLogger.warning("Live DNS update fallback for profile \"\(profile.name)\": \(decoded.message)")
                    }
                    continuation.resume(returning: decoded.ok)
                }
            } catch {
                SharedLogger.warning("Failed to send live DNS update request: \(error.localizedDescription)")
                continuation.resume(returning: false)
            }
        }
    }

    private func formattedSpeed(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.1f Mbps", max(value, 0))
    }

    private func effectiveConnectionTarget(for profile: VPNProfile) -> Int {
        if profile.transportMode == .wg, isAmneziaObfuscated(profile.wgQuickConfig) {
            return 1
        }
        let requested = max(profile.nValue, 1)
        if !profile.useDION, profile.transportMode != .wg, VKCookieStore.accountAuthEnabled {
            return min(requested, profile.vkAccountWorkerCapacity)
        }
        return requested
    }

    private func isAmneziaObfuscated(_ config: String) -> Bool {
        let lowered = config.lowercased()
        let markers = [
            "jc =",
            "jmin =",
            "jmax =",
            "s1 =",
            "s2 =",
            "s3 =",
            "s4 =",
            "h1 =",
            "h2 =",
            "h3 =",
            "h4 =",
            "i1 =",
            "i2 =",
            "i3 =",
            "i4 =",
            "i5 ="
        ]
        return markers.contains { lowered.contains($0) }
    }

    private func importFromClipboard() {
        guard let clipboardString = UIPasteboard.general.string else {
            SharedLogger.warning("Clipboard import failed: clipboard is empty")
            withAnimation { showImportModal = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                showAlert(title: "Error", message: "Clipboard is empty.")
            }
            return
        }

        importConfigurationText(clipboardString)
    }

    private func importConfigurationText(_ text: String) {
        SharedLogger.debug("Parsing imported config (\(text.count) chars)")
        do {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if ["http", "https"].contains(URLComponents(string: trimmed)?.scheme?.lowercased() ?? "") {
                withAnimation { showImportModal = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showClientSubscriptions = true }
                Task {
                    do { try await clientSubscriptions.importURL(trimmed, into: store, validate: ClientSubscriptionValidation.validate) }
                    catch { /* Import errors are presented by the multi-link sheet. */ }
                }
                return
            }
            if trimmed.lowercased().hasPrefix(ConfigParser.deploySettingsScheme) {
                try applyDeploySettings(try ConfigParser.parseDeploySettings(from: trimmed))
                SharedLogger.info("Server deploy settings imported")
                withAnimation { showImportModal = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    showAlert(title: "Server Imported", message: "Deploy server settings were saved.")
                }
                return
            }
            let importedProfile: VPNProfile
            if trimmed.lowercased().hasPrefix(ConfigParser.csqttScheme) {
                importedProfile = try profile(fromCSQTT: try ConfigParser.parseCSQTT(from: text), fallbackName: "CSQTT")
            } else if trimmed.lowercased().hasPrefix(ConfigParser.wdttScheme) {
                importedProfile = profile(fromWDTT: try ConfigParser.parseWDTT(from: text), fallbackName: "WDTT")
            } else {
                importedProfile = profile(fromTurnConfig: try ConfigParser.parse(from: text), fallbackName: "Profile")
            }
            store.addProfile(importedProfile)
            SharedLogger.info("Profile \"\(store.selectedProfile?.name ?? "")\" imported from configuration")

            withAnimation { showImportModal = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                showAlert(title: "Success", message: "Profile \"\(store.selectedProfile?.name ?? "")\" imported.")
            }
        } catch {
            SharedLogger.error("Configuration import failed: \(error.localizedDescription)")
            withAnimation { showImportModal = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                showAlert(title: "Error", message: error.localizedDescription)
            }
        }
    }

    private func applyDeploySettings(_ settings: DeploySettingsLink) throws {
        let serverStore = ServerStore.shared
        let existing = serverStore.servers.first {
            $0.settings.host.caseInsensitiveCompare(settings.host) == .orderedSame &&
            $0.settings.user == settings.user && $0.settings.sshPort == settings.sshPort
        }
        var configuration = existing?.settings ?? ServerDeploymentSettings()
        configuration.deployKind = settings.deployKind.rawValue
        configuration.host = settings.host
        configuration.user = settings.user
        configuration.password = settings.password
        configuration.sshPort = settings.sshPort
        configuration.dns1 = settings.dns1
        configuration.dns2 = settings.dns2
        configuration.mainPassword = settings.mainPassword
        configuration.csqttTunnelPassword = settings.csqttTunnelPassword ?? ""
        configuration.csqttWebUser = settings.csqttWebUser ?? "admin"
        configuration.csqttWebPassword = settings.csqttWebPassword ?? ""
        configuration.adminId = settings.adminId
        configuration.botToken = settings.botToken
        configuration.manualPorts = settings.manualPorts
        configuration.dtlsPort = settings.dtlsPort
        configuration.wgPort = settings.wgPort
        configuration.serverArch = settings.serverArch
        configuration.wdttExistingTunEnabled = settings.wdttExistingTunEnabled ?? false
        configuration.wdttExistingTunName = settings.wdttExistingTunName ?? ""
        switch settings.deployKind {
        case .csqtt:
            configuration.csqttManualPorts = settings.manualPorts
            configuration.csqttPeerPort = settings.dtlsPort
            configuration.csqttWebPort = settings.wgPort
        case .srtp:
            configuration.srtpManualPorts = settings.manualPorts
            configuration.srtpDtlsPort = settings.dtlsPort
            configuration.srtpWgPort = settings.wgPort
        default:
            configuration.wdttManualPorts = settings.manualPorts
            configuration.wdttDtlsPort = settings.dtlsPort
            configuration.wdttWgPort = settings.wgPort
        }
        try serverStore.saveSettings(configuration, for: existing?.id ?? UUID())
    }

    private func importFromFilePicker() {
        withAnimation { showImportModal = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            showFileImporter = true
        }
    }

    private func importFromFile(_ url: URL) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let ext = url.pathExtension.lowercased()
            guard ["conf", "vbridge", "txt"].contains(ext) else {
                throw ConfigParseError.invalidScheme
            }

            let data = try Data(contentsOf: url)
            guard let rawText = String(data: data, encoding: .utf8) else {
                throw ConfigParseError.invalidAmneziaConfig("The file is not valid UTF-8 text.")
            }

            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if ["http", "https"].contains(URLComponents(string: trimmed)?.scheme?.lowercased() ?? "") {
                importConfigurationText(trimmed)
                return
            }
            if trimmed.lowercased().hasPrefix(ConfigParser.csqttScheme) {
                let profile = try profile(fromCSQTT: try ConfigParser.parseCSQTT(from: trimmed), fallbackName: uniqueProfileName(from: url.deletingPathExtension().lastPathComponent))
                store.addProfile(profile)
                SharedLogger.info("CSQTT profile \"\(store.selectedProfile?.name ?? "")\" imported from file")
                showAlert(title: "Success", message: "CSQTT profile \"\(store.selectedProfile?.name ?? "")\" imported.")
                return
            }

            if trimmed.lowercased().hasPrefix(ConfigParser.wdttScheme) {
                let profile = profile(fromWDTT: try ConfigParser.parseWDTT(from: trimmed), fallbackName: uniqueProfileName(from: url.deletingPathExtension().lastPathComponent))
                store.addProfile(profile)
                SharedLogger.info("WDTT profile \"\(store.selectedProfile?.name ?? "")\" imported from file")
                showAlert(title: "Success", message: "WDTT profile \"\(store.selectedProfile?.name ?? "")\" imported.")
                return
            }

            if trimmed.hasPrefix(ConfigParser.scheme) || ConfigParser.legacySchemes.contains(where: { trimmed.hasPrefix($0) }) {
                let profile = profile(fromTurnConfig: try ConfigParser.parse(from: trimmed), fallbackName: "Profile")
                store.addProfile(profile)
                SharedLogger.info("Profile \"\(store.selectedProfile?.name ?? "")\" imported from file")
                showAlert(title: "Success", message: "Profile \"\(store.selectedProfile?.name ?? "")\" imported.")
                return
            }

            let config = try ConfigParser.parseAmnezia(from: trimmed)
            let profileName = uniqueProfileName(from: url.deletingPathExtension().lastPathComponent)
            let profile = VPNProfile(
                name: profileName,
                transportMode: .wg,
                vkLink: "",
                peerAddr: config.peerAddr,
                listenAddr: "127.0.0.1:9000",
                nValue: 30,
                credsGroupSize: 12,
                wgQuickConfig: config.wgQuickConfig,
                turnHost: "",
                turnPort: "",
                useUdp: false
            )
            store.addProfile(profile)
            SharedLogger.info("Amnezia profile \"\(store.selectedProfile?.name ?? "")\" imported from file")
            showAlert(title: "Success", message: "Amnezia profile \"\(store.selectedProfile?.name ?? "")\" imported.")
        } catch {
            SharedLogger.error("File import failed: \(error.localizedDescription)")
            showAlert(title: "Import Error", message: error.localizedDescription)
        }
    }

    private func profile(fromTurnConfig config: TurnConfigImport, fallbackName: String) -> VPNProfile {
        ProfileImportMapping.turn(config, fallbackName: fallbackName)
    }

    private func profile(fromWDTT config: WDTTConfigImport, fallbackName: String) -> VPNProfile {
        let resolvedWorkers: Int = {
            let androidDefaultWorkers = 18
            guard let maxWorkers = config.maxWorkers, maxWorkers > 0 else {
                return androidDefaultWorkers
            }
            return min(androidDefaultWorkers, maxWorkers)
        }()
        return VPNProfile(
            name: config.profileName?.isEmpty == false ? config.profileName! : fallbackName,
            transportMode: .wdtt,
            vkLink: config.vkLink,
            peerAddr: config.peerAddr,
            listenAddr: "127.0.0.1:\(config.localPort)",
            nValue: resolvedWorkers,
            credsGroupSize: 12,
            wgQuickConfig: "",
            turnHost: "",
            turnPort: "",
            useUdp: false,
            wdttPassword: config.password,
            wdttClientKey: config.hashes.first ?? "",
            wdttServerKey: config.hashes.dropFirst().joined(separator: ",")
        )
    }

    private func profile(fromCSQTT config: CSQTTConfigImport, fallbackName: String) throws -> VPNProfile {
        try CSQTTProfileImport.makeProfile(config, fallbackName: fallbackName,
                                          existingCalls: store.selectedProfile?.vkLink ?? "",
                                          saveToken: { try CSQTTTokenStore.save($0, for: $1) })
    }

    private func addManualProfile() {
        withAnimation { showImportModal = false }
        let profile = VPNProfile(name: "Profile")
        store.addProfile(profile)
        SharedLogger.info("New manual profile created: \"\(store.selectedProfile?.name ?? "")\"")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            settingsSheet = SettingsSheet(profileID: profile.id, isNew: true)
        }
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showingAlert = true
    }

    private func checkWDTTServerUpdatePrompt() async {
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        guard let serverVersion = await fetchWDTTServerVersionIfNeeded() else { return }
        let updateKey = "\(currentVersion)|\(serverVersion)"
        guard shouldSuggestWDTTServerUpdate(serverVersion: serverVersion, updateKey: updateKey) else { return }
        lastPromptedWDTTUpdateKey = updateKey
        showWDTTServerUpdatePrompt = true
    }

    private func shouldSuggestWDTTServerUpdate(serverVersion: String, updateKey: String) -> Bool {
        guard let settings = ServerStore.shared.selectedSettings else { return false }
        let deployKind = settings.deployKind
        guard deployKind == DeployServerKind.wdttPlus.rawValue else { return false }

        let host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = settings.password
        let mainPassword = settings.mainPassword
        guard !host.isEmpty && !password.isEmpty && !mainPassword.isEmpty else { return false }
        guard let parsedServerVersion = Int(serverVersion.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        guard parsedServerVersion < bundledWDTTServerVersion else { return false }
        return lastPromptedWDTTUpdateKey != updateKey
    }

    private func fetchWDTTServerVersionIfNeeded() async -> String? {
        guard let settings = ServerStore.shared.selectedSettings else { return nil }
        let deployKind = settings.deployKind
        guard deployKind == DeployServerKind.wdttPlus.rawValue else { return nil }

        let host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = settings.user.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = settings.password
        let mainPassword = settings.mainPassword
        let sshPort = settings.sshPort
        guard !host.isEmpty, !password.isEmpty, !mainPassword.isEmpty, (1...65535).contains(sshPort) else { return nil }

        let request = WDTTDeployStatusRequest(
            deployKind: DeployServerKind.wdttPlus.rawValue,
            action: "status",
            host: host,
            user: user.isEmpty ? "root" : user,
            password: password,
            port: sshPort,
            deployScriptPath: "",
            serverBinaryPath: "",
            mainPassword: mainPassword,
            adminId: "",
            botToken: "",
            dtlsPort: settings.dtlsPort,
            wgPort: settings.wgPort,
            dns1: settings.dns1,
            dns2: settings.dns2,
            maxPasswords: settings.maxPasswords,
            maxWorkersPerAccess: settings.maxWorkersPerAccess,
            maxHandshakes: settings.maxHandshakes,
            handshakeRate: settings.handshakeRate,
            maxClientMbps: settings.maxClientMbps,
            wdttExistingTunEnabled: settings.wdttExistingTunEnabled,
            wdttExistingTunName: settings.wdttExistingTunName,
            stateArchiveBase64: ""
        )

        let response = await performWDTTDeployStatusRequest(request)
        guard response.ok, response.serverConnected == true, response.wdttInstalled == true else { return nil }
        let version = response.serverVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return version.isEmpty ? nil : version
    }

    private func performWDTTDeployStatusRequest(_ request: WDTTDeployStatusRequest) async -> WDTTDeployStatusResponse {
        await Task.detached(priority: .utility) {
            do {
                let data = try JSONEncoder().encode(request)
                guard let json = String(data: data, encoding: .utf8) else {
                    throw NSError(domain: "ContentView", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode WDTT status request."])
                }

                let pointer = json.withCString {
                    VBridgeWGDeployServer(UnsafeMutablePointer(mutating: $0))
                }
                guard let pointer else {
                    throw NSError(domain: "ContentView", code: 2, userInfo: [NSLocalizedDescriptionKey: "Deploy bridge returned an empty response."])
                }
                defer { VBridgeWGFreeCString(pointer) }

                let responseJSON = String(cString: pointer)
                guard let responseData = responseJSON.data(using: .utf8) else {
                    throw NSError(domain: "ContentView", code: 3, userInfo: [NSLocalizedDescriptionKey: "Deploy bridge returned invalid UTF-8."])
                }
                return try JSONDecoder().decode(WDTTDeployStatusResponse.self, from: responseData)
            } catch {
                return WDTTDeployStatusResponse(ok: false, status: "error", message: error.localizedDescription, output: "", serverConnected: false, wdttInstalled: false, readyToConnect: false, serverVersion: nil)
            }
        }.value
    }

    private func loadCaptchaRecoveryRequest() -> CaptchaRecoveryRequest? {
        guard SharedLogger.hasAppGroupContainer else {
            return nil
        }
        guard let groupID = SharedLogger.appGroupID,
              let defaults = UserDefaults(suiteName: groupID),
              let data = defaults.data(forKey: "captcha.recovery.request") else {
            return nil
        }
        return try? JSONDecoder().decode(CaptchaRecoveryRequest.self, from: data)
    }

    private func clearCaptchaRecoveryRequest() {
        guard SharedLogger.hasAppGroupContainer else {
            return
        }
        guard let groupID = SharedLogger.appGroupID,
              let defaults = UserDefaults(suiteName: groupID) else {
            return
        }
        defaults.removeObject(forKey: "captcha.recovery.request")
    }

    private func startConnectWatchdog() {
        cancelConnectWatchdog()
        connectWatchdogTask = Task {
            try? await Task.sleep(nanoseconds: connectWatchdogTimeout * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard vpnStatus == .connecting else { return }

                SharedLogger.error("Connection timeout while waiting for tunnel readiness")
                isPreparingTunnelStart = false
                connectionPreparationTask?.cancel()
                connectionPreparationTask = nil
                connectionPreparationGate.cancel()
                connectionStartedAt = nil
                resetSpeedTelemetry()
                app.turnOffTunnel()
                vpnStatus = .disconnected
                endLiveActivity(immediate: true)
                presentConnectionIssue(
                    title: "Connection Timeout",
                    message: "Tunnel startup timed out (\(connectWatchdogTimeout)s). Check Logs and Captcha flow, then try again."
                )
            }
        }
    }

    private func cancelConnectWatchdog() {
        connectWatchdogTask?.cancel()
        connectWatchdogTask = nil
    }

    private func presentConnectionIssue(title: String, message: String) {
        DispatchQueue.main.async {
            if self.scenePhase == .active {
                self.showAlert(title: title, message: message)
            } else {
                UserNotificationDispatcher.shared.notifyConnectionIssue(title: title, message: message)
            }
        }
    }

    private func resolvedListenAddress(from original: String) -> String {
        guard tetherProxyEnabled else { return original }
        let port = extractPort(from: original) ?? 9000
        return "0.0.0.0:\(port)"
    }

    private func extractPort(from listenAddress: String) -> Int? {
        let trimmed = listenAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = trimmed.lastIndex(of: ":") else { return nil }
        let portPart = trimmed[trimmed.index(after: index)...]
        return Int(portPart)
    }

    private func uniqueProfileName(from candidate: String) -> String {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Profile" : store.uniqueName(for: trimmed)
    }

    private func checkForUpdates(manual: Bool) async {
        if !manual {
            guard autoUpdateEnabled else { return }
        }
        guard !isDownloadingUpdate else { return }
        guard !isCheckingUpdate else { return }

        await MainActor.run { isCheckingUpdate = true }
        defer { Task { @MainActor in isCheckingUpdate = false } }

        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        if let info = await UpdateChecker.checkForUpdate(currentVersion: currentVersion) {
            SharedLogger.info("[Update] New version available: \(info.latestVersion)")
            await downloadUpdate(info)
        } else {
            SharedLogger.debug("[Update] No update available")
            if manual {
                await MainActor.run {
                    showAlert(title: "No Updates", message: "You already have the latest version.")
                }
            }
        }
    }

    @MainActor
    private func downloadUpdate(_ info: UpdateInfo) async {
        guard !isDownloadingUpdate else { return }
        isDownloadingUpdate = true
        defer { isDownloadingUpdate = false }

        SharedLogger.info("[Update] Downloading \(info.assetKind): \(info.assetURL.absoluteString)")
        do {
            let (temporaryURL, response) = try await URLSession.shared.download(from: info.assetURL)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                showAlert(title: "Update Error", message: "Failed to download update \(info.assetKind).")
                return
            }

            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let fallbackExtension = info.assetKind.lowercased()
            let fileName = info.assetFileName.isEmpty ? "VBridge-\(info.latestVersion).\(fallbackExtension)" : info.assetFileName
            let destination = docs.appendingPathComponent(fileName)

            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: temporaryURL, to: destination)

            SharedLogger.info("[Update] \(info.assetKind) saved to: \(destination.path)")
            showAlert(
                title: "Update Downloaded",
                message: "\(info.assetKind) downloaded to Files: \(fileName)"
            )
        } catch {
            SharedLogger.error("[Update] \(info.assetKind) download failed: \(error.localizedDescription)")
            showAlert(title: "Update Error", message: "Download failed: \(error.localizedDescription)")
        }
    }
}
