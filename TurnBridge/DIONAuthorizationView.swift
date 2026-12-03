import SwiftUI
import WebKit

struct DIONAuthorizationView: View {
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var status = "Sign in to your DION account to create calls. VPN connections join as separate guests."
    @State private var error: String?
    @State private var showBrowser = DIONAuthorizationStore.load() == nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showBrowser {
                    DIONAuthorizationWebView(onSession: { record in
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .alert("DION Authorization", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }
}

private struct DIONAuthorizationWebView: UIViewRepresentable {
    let onSession: (DIONAuthorizationRecord) -> Bool
    let onStatus: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSession: onSession, onStatus: onStatus) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.webView = view
        view.load(URLRequest(url: URL(string: "https://dion.vc/")!))
        context.coordinator.start()
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) { coordinator.stop() }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        let onSession: (DIONAuthorizationRecord) -> Bool
        let onStatus: (String) -> Void
        var timer: Timer?
        var task: Task<Void, Never>?
        var finished = false
        var validating = false
        var stopped = false
        var rejectedToken: String?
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

        func harvest() {
            guard !stopped, !finished, !validating, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            validating = true
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.stopped else { return }
                let trusted = cookies.filter {
                    let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    return domain == "dion.vc" || domain == "api.dion.vc"
                }.sorted {
                    $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).count <
                        $1.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).count
                }
                guard let access = trusted.first(where: { $0.name == "vc-access-token" }),
                      let refresh = trusted.first(where: { $0.name == "vc-refresh-token" }),
                      !access.value.isEmpty, !refresh.value.isEmpty, access.value != self.rejectedToken else {
                    self.validating = false
                    return
                }
                self.onStatus("Verifying DION account…")
                self.task = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.validating = false }
                    var request = URLRequest(url: URL(string: "https://api.dion.vc/platform/v1/whoami")!)
                    request.timeoutInterval = 15
                    request.setValue("Bearer \(access.value)", forHTTPHeaderField: "Authorization")
                    request.setValue("https://dion.vc", forHTTPHeaderField: "Origin")
                    do {
                        let (data, response) = try await self.session.data(for: request)
                        guard !Task.isCancelled, !self.stopped else { return }
                        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                            self.onStatus("Unable to verify DION now. Please try again.")
                            return
                        }
                        guard object?["is_authorized"] as? Bool == true,
                              object?["is_guest"] as? Bool == false else {
                            self.rejectedToken = access.value
                            self.onStatus("Sign in to a DION account. A guest session cannot create calls.")
                            return
                        }
                        let record = DIONAuthorizationRecord(authorizationID: UUID().uuidString,
                            accessToken: access.value, refreshToken: refresh.value,
                            refreshExpiresAt: refresh.expiresDate?.timeIntervalSince1970)
                        guard record.isValid else { self.onStatus("DION session expired. Sign in again."); return }
                        // The web page may have refreshed while whoami was in flight.
                        let latest: [HTTPCookie] = await withCheckedContinuation { continuation in
                            store.getAllCookies { continuation.resume(returning: $0) }
                        }
                        guard !Task.isCancelled, !self.stopped,
                              latest.contains(where: { $0.name == access.name && $0.domain == access.domain && $0.value == access.value }),
                              latest.contains(where: { $0.name == refresh.name && $0.domain == refresh.domain && $0.value == refresh.value }) else { return }
                        // Pause the browser before handing its single-use refresh token to the VPN.
                        if self.onSession(record) {
                            self.finished = true
                            self.webView?.stopLoading()
                            self.webView?.loadHTMLString("", baseURL: nil)
                            self.stop()
                        }
                    } catch {
                        if !Task.isCancelled { self.onStatus("Unable to verify DION now. Please try again.") }
                    }
                }
            }
        }
    }
}
