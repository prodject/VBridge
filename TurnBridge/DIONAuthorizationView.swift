import SwiftUI
import WebKit

struct DIONAuthorizationView: View {
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var status = "Sign in to your DION account to create calls. VPN connections join as separate guests."
    @State private var error: String?
    @State private var captureRequest = 0
    @State private var isSaving = false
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
                    }, onStatus: { status = $0 }, onError: { error = $0 }, onBusy: { isSaving = $0 })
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
                    if showBrowser { Button(isSaving ? "Saving…" : "Save session") { captureRequest += 1 }.disabled(isSaving) }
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
    let onError: (String) -> Void
    let onBusy: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSession: onSession, onStatus: onStatus, onError: onError, onBusy: onBusy) }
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
        view.load(URLRequest(url: DIONAuthorizationCapture.signInURL))
        context.coordinator.start()
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.captureRequest != captureRequest {
            context.coordinator.captureRequest = captureRequest
            DispatchQueue.main.async { context.coordinator.harvest(manual: true) }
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
        let onError: (String) -> Void
        let onBusy: (Bool) -> Void
        var frozen = false
        var pendingManual = false
        var freezeCompletion: CheckedContinuation<Bool, Never>?
        var freezeID = UUID()
        let session: URLSession = {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            return URLSession(configuration: config)
        }()

        init(onSession: @escaping (DIONAuthorizationRecord) -> Bool, onStatus: @escaping (String) -> Void,
             onError: @escaping (String) -> Void, onBusy: @escaping (Bool) -> Void) {
            self.onSession = onSession; self.onStatus = onStatus
            self.onError = onError; self.onBusy = onBusy
        }
        func start() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in self?.harvest() }
        }
        func stop() {
            stopped = true; timer?.invalidate(); timer = nil; task?.cancel()
            freezeCompletion?.resume(returning: false); freezeCompletion = nil
            session.invalidateAndCancel()
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let completion = freezeCompletion, webView.url?.absoluteString == "about:blank" {
                freezeCompletion = nil; completion.resume(returning: true)
            } else { harvest() }
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Passport returns here after login. Never load the video client's
            // unsupported-browser/WebRTC screen just to collect account cookies.
            if navigationAction.targetFrame?.isMainFrame == true,
               let url = navigationAction.request.url, url.scheme == "https",
               url.host == "dion.vc", url.path == "/", url.query == nil {
                decisionHandler(.cancel)
                DispatchQueue.main.async { [weak self] in self?.harvest(manual: true) }
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            DispatchQueue.main.async { [weak self] in self?.harvest() }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !stopped, !frozen, message.name == DIONAuthorizationCapture.messageName,
                  message.frameInfo.securityOrigin.protocol == "https",
                  [0, 443].contains(message.frameInfo.securityOrigin.port),
                  DIONAuthorizationCapture.trustedHost(message.frameInfo.securityOrigin.host),
                  let body = message.body as? [String: Any],
                  let tokens = DIONAuthorizationCapture.tokens(from: body) else { return }
            captured = tokens
            harvest()
        }

        private func report(_ message: String, manual: Bool) {
            onStatus(message)
            if manual { onError(message) }
        }

        @MainActor
        private func refresh(cookies: [HTTPCookie], store: WKHTTPCookieStore) async throws -> DIONAuthorizationCapture.Candidate {
            guard DIONAuthorizationCapture.refreshCookie(cookies) != nil else {
                throw CaptureError.message("No DION account session was received. Complete sign-in before saving.")
            }
            // Stop the SPA before rotating a single-use refresh token. Native
            // code becomes the only refresh owner for the remainder of saving.
            frozen = true
            if let view = webView {
                let attemptID = UUID()
                freezeID = attemptID
                let blanked = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    freezeCompletion = continuation
                    view.stopLoading()
                    view.loadHTMLString("", baseURL: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                        guard let self, self.freezeID == attemptID, let completion = self.freezeCompletion else { return }
                        self.freezeCompletion = nil
                        completion.resume(returning: false)
                    }
                }
                guard blanked else { throw CaptureError.message("Unable to pause DION sign-in. Please try again.") }
            }
            try Task.checkCancellation()
            // Include any final Set-Cookie received while the passport stopped.
            let latest: [HTTPCookie] = await withCheckedContinuation { continuation in
                store.getAllCookies { continuation.resume(returning: $0) }
            }
            guard let refresh = DIONAuthorizationCapture.refreshCookie(latest) else {
                throw CaptureError.message("DION session expired. Please sign in again.")
            }
            let url = URL(string: "https://api.dion.vc/platform/v1/auth/refresh/web")!
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = Data()
            request.timeoutInterval = 15
            var sentCookies = [refresh]
            if let access = latest.first(where: { $0.name == "vc-access-token" && DIONAuthorizationCapture.trustedHost($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }) {
                sentCookies.append(access)
            }
            for (name, value) in HTTPCookie.requestHeaderFields(with: sentCookies) { request.setValue(value, forHTTPHeaderField: name) }
            headers(&request)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw CaptureError.message("DION could not renew this session. Please sign in again.")
            }
            // Retain rotated cookies even if the body/verification later fails.
            let fields = http.allHeaderFields.reduce(into: [String: String]()) { result, item in
                if let name = item.key as? String { result[name] = String(describing: item.value) }
            }
            let returned = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).filter {
                DIONAuthorizationCapture.trustedHost($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
            }
            for cookie in returned { await store.setCookie(cookie) }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard let access = object?["access_token"] as? String, DIONAuthorizationCapture.token(access) else {
                throw CaptureError.message("DION did not return an access token. Please sign in again.")
            }
            let returnedRefresh = DIONAuthorizationCapture.refreshCookie(returned)
            if returned.contains(where: { $0.name == "vc-refresh-token" }) && returnedRefresh == nil {
                throw CaptureError.message("DION session expired. Please sign in again.")
            }
            let refreshValue = returnedRefresh?.value ?? (object?["refresh_token"] as? String) ?? refresh.value
            guard DIONAuthorizationCapture.token(refreshValue) else {
                throw CaptureError.message("DION returned an invalid session. Please sign in again.")
            }
            captured = DIONAuthorizationCapture.Tokens(access: access, refresh: refreshValue)
            // Also preserve JSON-delivered tokens in this private browser store.
            for (name, value) in [("vc-access-token", access), ("vc-refresh-token", refreshValue)] {
                if name == "vc-refresh-token", returnedRefresh != nil { continue }
                if let cookie = HTTPCookie(properties: [.name: name, .value: value, .domain: ".dion.vc", .path: "/", .secure: "TRUE"]) {
                    await store.setCookie(cookie)
                }
            }
            return DIONAuthorizationCapture.Candidate(access: access, refresh: refreshValue,
                refreshExpiresAt: returnedRefresh?.expiresDate?.timeIntervalSince1970)
        }

        private func headers(_ request: inout URLRequest) {
            request.setValue("https://dion.vc", forHTTPHeaderField: "Origin")
            request.setValue("https://dion.vc/", forHTTPHeaderField: "Referer")
            request.setValue(DIONAuthorizationCapture.desktopUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }

        private enum CaptureError: Error { case message(String) }

        func harvest(manual: Bool = false) {
            guard !stopped, !finished, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            if validating { pendingManual = pendingManual || manual; return }
            validating = true
            onBusy(true)
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.validating = false
                    self.onBusy(false)
                    if self.pendingManual && !self.stopped {
                        self.pendingManual = false
                        DispatchQueue.main.async { [weak self] in self?.harvest(manual: true) }
                    }
                }
                do {
                    let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                        store.getAllCookies { continuation.resume(returning: $0) }
                    }
                    guard !Task.isCancelled, !self.stopped else { return }
                    var candidate = DIONAuthorizationCapture.candidate(cookies: cookies, captured: self.captured)
                    if candidate == nil && manual {
                        self.onStatus("Saving DION account session…")
                        candidate = try await self.refresh(cookies: cookies, store: store)
                    }
                    guard var candidate else {
                        self.onStatus("Complete DION sign-in, then tap Save session.")
                        return
                    }
                    if candidate.access == self.rejectedToken && !manual { return }
                    self.onStatus("Verifying DION account…")
                    var request = URLRequest(url: URL(string: "https://api.dion.vc/platform/v1/whoami")!)
                    request.timeoutInterval = 15
                    self.headers(&request)
                    request.setValue("Bearer \(candidate.access)", forHTTPHeaderField: "Authorization")
                    var (data, response) = try await self.session.data(for: request)
                    if (response as? HTTPURLResponse)?.statusCode == 401 && manual && !self.frozen {
                        candidate = try await self.refresh(cookies: cookies, store: store)
                        request.setValue("Bearer \(candidate.access)", forHTTPHeaderField: "Authorization")
                        (data, response) = try await self.session.data(for: request)
                    }
                    guard !Task.isCancelled, !self.stopped else { return }
                    guard (response as? HTTPURLResponse)?.statusCode == 200,
                          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          let authorized = object["is_authorized"] as? Bool,
                          let guest = object["is_guest"] as? Bool else {
                        throw CaptureError.message("Unable to verify DION now. Tap Save session to retry.")
                    }
                    guard authorized && !guest else {
                        self.rejectedToken = candidate.access
                        throw CaptureError.message("Sign in to a DION account. A guest session cannot create calls.")
                    }
                    if !self.frozen {
                        let latest: [HTTPCookie] = await withCheckedContinuation { continuation in
                            store.getAllCookies { continuation.resume(returning: $0) }
                        }
                        guard DIONAuthorizationCapture.candidate(cookies: latest, captured: self.captured) == candidate else {
                            self.pendingManual = self.pendingManual || manual
                            return
                        }
                    }
                    guard !Task.isCancelled, !self.stopped else { return }
                    let record = DIONAuthorizationRecord(authorizationID: UUID().uuidString,
                        accessToken: candidate.access, refreshToken: candidate.refresh,
                        refreshExpiresAt: candidate.refreshExpiresAt)
                    guard record.isValid else { throw CaptureError.message("DION session expired. Sign in again.") }
                    if self.onSession(record) {
                        self.finished = true
                        self.webView?.stopLoading()
                        self.webView?.loadHTMLString("", baseURL: nil)
                        self.stop()
                    }
                } catch {
                    guard !Task.isCancelled, !self.stopped else { return }
                    let message: String
                    if case CaptureError.message(let text) = error { message = text }
                    else { message = "Unable to save DION now. Check your connection and sign in again." }
                    self.report(message, manual: manual)
                    if self.frozen {
                        self.frozen = false
                        self.captured = nil
                        self.webView?.load(URLRequest(url: DIONAuthorizationCapture.signInURL))
                    }
                }
            }
        }
    }
}
