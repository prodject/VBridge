import SwiftUI
import WebKit

struct DIONAuthorizationView: View {
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var status = "Sign in to your DION account to create calls. VPN connections join as separate guests."
    @State private var error: String?
    @State private var captureRequest = 0
    @State private var showBrowser = DIONAuthorizationStore.load() == nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showBrowser {
                    DIONAuthorizationWebView(captureRequest: captureRequest, onSession: { record in
                        guard DIONAuthorizationStore.save(record) else {
                            error = "The DION session could not be saved in Keychain."
                            return false
                        }
                        onChange()
                        dismiss()
                        return true
                    }, onStatus: { status = $0 })
                } else {
                    Form {
                        Section {
                            Text(DIONAuthorizationStore.statusText())
                            Text("Your account creates and renews calls. The VPN joins with a random guest name.")
                                .font(.caption).foregroundColor(.secondary)
                            Button("Sign in again") { showBrowser = true }
                            Button("Sign out", role: .destructive) {
                                guard DIONAuthorizationStore.delete() else {
                                    error = "The DION session could not be removed from Keychain."
                                    return
                                }
                                onChange()
                                showBrowser = true
                            }
                        }
                    }
                }
                if showBrowser { Text(status).font(.caption).foregroundColor(.secondary).padding(10) }
            }
            .navigationTitle("DION Authorization")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if showBrowser { Button("Save session") { captureRequest += 1 } }
                }
            }
            .alert("DION Authorization", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }
}

private struct DIONAuthorizationWebView: UIViewRepresentable {
    let captureRequest: Int
    let onSession: (DIONAuthorizationRecord) -> Bool
    let onStatus: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSession: onSession, onStatus: onStatus) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.userContentController.add(context.coordinator, name: DIONAuthorizationCapture.messageName)
        config.userContentController.addUserScript(WKUserScript(
            source: DIONAuthorizationCapture.tokenCaptureScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = DIONAuthorizationCapture.desktopUserAgent
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.webView = view
        config.websiteDataStore.httpCookieStore.add(context.coordinator)
        view.load(URLRequest(url: URL(string: "https://dion.vc/")!))
        context.coordinator.start()
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.captureRequest != captureRequest {
            context.coordinator.captureRequest = captureRequest
            context.coordinator.harvest()
        }
    }
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: DIONAuthorizationCapture.messageName)
        coordinator.stop()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let onSession: (DIONAuthorizationRecord) -> Bool
        let onStatus: (String) -> Void
        var timer: Timer?
        var task: Task<Void, Never>?
        var finished = false
        var validating = false
        var stopped = false
        var rejectedToken: String?
        var captureRequest = 0
        var captured: DIONAuthorizationCapture.Tokens?
        let session = URLSession(configuration: .ephemeral)

        init(onSession: @escaping (DIONAuthorizationRecord) -> Bool, onStatus: @escaping (String) -> Void) {
            self.onSession = onSession; self.onStatus = onStatus
        }
        func start() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in self?.harvest() }
        }
        func stop() { stopped = true; timer?.invalidate(); timer = nil; task?.cancel(); session.invalidateAndCancel() }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { harvest() }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            DispatchQueue.main.async { [weak self] in self?.harvest() }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !stopped, message.name == DIONAuthorizationCapture.messageName,
                  message.frameInfo.securityOrigin.protocol == "https",
                  [0, 443].contains(message.frameInfo.securityOrigin.port),
                  DIONAuthorizationCapture.trustedHost(message.frameInfo.securityOrigin.host),
                  let body = message.body as? [String: Any],
                  let tokens = DIONAuthorizationCapture.tokens(from: body) else { return }
            captured = tokens
            harvest()
        }

        func harvest() {
            guard !stopped, !finished, !validating, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            validating = true
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.stopped else { return }
                guard let candidate = DIONAuthorizationCapture.candidate(cookies: cookies, captured: self.captured) else {
                    self.validating = false
                    self.onStatus("Complete DION sign-in. Your session will be saved automatically; you can also tap Save session.")
                    return
                }
                guard candidate.access != self.rejectedToken else {
                    self.validating = false
                    return
                }
                self.onStatus("Verifying DION account…")
                self.task = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.validating = false }
                    var request = URLRequest(url: URL(string: "https://api.dion.vc/platform/v1/whoami")!)
                    request.timeoutInterval = 15
                    request.setValue("Bearer \(candidate.access)", forHTTPHeaderField: "Authorization")
                    request.setValue("https://dion.vc", forHTTPHeaderField: "Origin")
                    request.setValue("https://dion.vc/", forHTTPHeaderField: "Referer")
                    request.setValue(DIONAuthorizationCapture.desktopUserAgent, forHTTPHeaderField: "User-Agent")
                    request.setValue("application/json", forHTTPHeaderField: "Accept")
                    do {
                        let (data, response) = try await self.session.data(for: request)
                        guard !Task.isCancelled, !self.stopped else { return }
                        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                            self.onStatus("Unable to verify DION now. Tap Save session to retry.")
                            return
                        }
                        guard let authorized = object?["is_authorized"] as? Bool,
                              let guest = object?["is_guest"] as? Bool else {
                            self.onStatus("Unable to verify the DION response. Tap Save session to retry.")
                            return
                        }
                        guard authorized && !guest else {
                            self.rejectedToken = candidate.access
                            self.onStatus("Sign in to a DION account. A guest session cannot create calls.")
                            return
                        }
                        let latest: [HTTPCookie] = await withCheckedContinuation { continuation in
                            store.getAllCookies { continuation.resume(returning: $0) }
                        }
                        guard !Task.isCancelled, !self.stopped,
                              DIONAuthorizationCapture.candidate(cookies: latest, captured: self.captured) == candidate else { return }
                        let record = DIONAuthorizationRecord(authorizationID: UUID().uuidString,
                            accessToken: candidate.access, refreshToken: candidate.refresh,
                            refreshExpiresAt: candidate.refreshExpiresAt)
                        guard record.isValid else { self.onStatus("DION session expired. Sign in again."); return }
                        if self.onSession(record) {
                            self.finished = true
                            self.webView?.stopLoading()
                            self.webView?.loadHTMLString("", baseURL: nil)
                            self.stop()
                        }
                    } catch {
                        if !Task.isCancelled { self.onStatus("Unable to verify DION now. Tap Save session to retry.") }
                    }
                }
            }
        }
    }
}
