import AppKit
import SwiftUI
import WebKit

struct MacSettingsView: View {
    @ObservedObject var engine: MacEngine
    @ObservedObject var updates: MacUpdates
    @AppStorage(MacUpdates.preferenceKey) private var autoupdate = true
    @AppStorage("mac.hideDock") private var hideDock = false
    @AppStorage("mac.appearance") private var appearance = "system"
    @State private var dion = false
    @State private var vk = false
    @State private var accountRevision = 0
    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                }.pickerStyle(.segmented)
            }
            Section("Menu Bar & Dock") {
                Toggle("Hide from Dock", isOn: $hideDock)
                    .onChange(of: hideDock) { _, hidden in NSApp.setActivationPolicy(hidden ? .accessory : .regular) }
                Text("VBridge stays in the menu bar. Connect, disconnect and reconnect without opening a window. Closing the window keeps the app running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Updates") {
                Toggle("Autoupdate", isOn: $autoupdate).toggleStyle(.switch)
                    .onChange(of: autoupdate) { _, enabled in
                        if enabled { Task { await updates.check(manual: false) } }
                    }
                Text("Check at launch and periodically, then ask before downloading and installing a new version.")
                    .font(.caption).foregroundStyle(.secondary)
                Button(updates.checking ? "Checking…" : "Check for Updates…") { Task { await updates.check(manual: true) } }
                    .disabled(updates.checking || updates.downloading || updates.isInstalling)
                Text(updates.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("Accounts") {
                HStack {
                    VStack(alignment: .leading, spacing: 5) { Text("DION Authorization"); Text(DIONAuthorizationStore.statusText()).font(.caption).foregroundStyle(.secondary).id(accountRevision) }
                    Spacer(); Button("Manage…") { dion = true }.disabled(engine.active)
                }
                HStack {
                    Text("VK Authorization"); Spacer(); Button("Sign In…") { vk = true }.disabled(engine.active)
                    Button("Sign Out") {
                        _ = MacKeychain.remove("vk-cookie")
                        UserDefaults.standard.removeObject(forKey: "mac.vkCookieExpiry")
                    }.disabled(engine.active)
                }
                Text("Disconnect the VPN before changing accounts. Passwords stay on the provider's website; sessions are kept in the Mac Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("VPN Engine") {
                LabeledContent("Helper", value: engine.helperAvailable ? "Available" : "Not available")
                Button("Install / Update Helper…") { engine.installHelper() }.disabled(engine.active)
                Text("VBridge uses its own macOS helper to create the VPN interface and restore routes when disconnected. It routes IPv4 traffic; system DNS and IPv6 settings remain unchanged.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack { Text("VBridge for Mac"); Spacer(); Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development").foregroundStyle(.secondary) }
                Link("Project on GitHub", destination: URL(string: "https://github.com/prodject/VBridge")!)
            }
        }.formStyle(.grouped)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .sheet(isPresented: $dion) { DIONAuthorizationView { accountRevision += 1 }.frame(width: 700, height: 720) }
        .sheet(isPresented: $vk) { MacVKAuthorizationView().frame(width: 700, height: 720) }
    }
}

struct MacProfileEditor: View {
    @State var profile: VPNProfile
    @ObservedObject var store: MacStore
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Profile Settings").font(.title2.bold()); Spacer(); Button("Cancel") { dismiss() }; Button("Save") { save() }.buttonStyle(.glassProminent) }.padding(24)
            Form {
                Section("Connection") {
                    TextField("Name", text: $profile.name)
                    Picker("Protocol", selection: $profile.transportMode) {
                        ForEach([VPNTransportMode.srtp, .srtpCommunity, .csqtt, .wdtt]) { Text($0.title).tag($0) }
                    }
                    TextField("Server (host:port)", text: $profile.peerAddr)
                    Stepper("Connections: \(profile.nValue)", value: $profile.nValue, in: 1...100)
                    Toggle("DION Call", isOn: $profile.useDION)
                    if profile.useDION { Text("Sign in to DION in Settings. Calls are created and renewed automatically.").font(.caption).foregroundStyle(.secondary) }
                    else { TextField("VK call link(s)", text: $profile.vkLink) }
                    Toggle("Use UDP for TURN", isOn: $profile.useUdp)
                }
                if profile.transportMode == .srtp || profile.transportMode == .srtpCommunity {
                    Section("WireGuard") {
                        TextEditor(text: $profile.wgQuickConfig).font(.system(size: 11, design: .monospaced)).frame(minHeight: 160)
                        Text("One [Interface] and one [Peer]. The local endpoint is set by VBridge when connecting.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if profile.transportMode == .csqtt {
                    Section("CSQTT") {
                        SecureField("Password", text: $profile.csqttPassword)
                        Toggle("Masking", isOn: $profile.csqttUseMasking)
                        Stepper("Extra threads: \(profile.csqttExtraThreads)", value: $profile.csqttExtraThreads, in: 0...100)
                        TextField("Client tag", text: $profile.csqttClientTag)
                        TextField("Device ID", text: $profile.csqttDeviceID)
                        if profile.csqttHasAccessToken { Text("The imported VK token is stored separately in Keychain.").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if profile.transportMode == .wdtt {
                    Section("WDTT") {
                        SecureField("Password", text: $profile.wdttPassword)
                        TextField("Client key / primary hash", text: $profile.wdttClientKey)
                        TextField("Server key / extra hashes", text: $profile.wdttServerKey)
                        TextField("Fingerprint", text: $profile.wdttFingerprint)
                        TextField("Client ID mode", text: $profile.wdttClientIDMode)
                        Toggle("VK Calls preflight", isOn: $profile.wdttUseVKCallsPreflight)
                    }
                }
                Section("Advanced") {
                    TextField("TURN host override", text: $profile.turnHost)
                    TextField("TURN port override", text: $profile.turnPort)
                    SecureField("Wrap key (hex)", text: $profile.wrapKeyHex)
                    Stepper("Credential slots: \(profile.credsGroupSize)", value: $profile.credsGroupSize, in: 1...100)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.formStyle(.grouped)
        }.frame(width: 650, height: 740)
    }
    private func save() {
        do { try store.save(profile); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private struct MacVKAuthorizationView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var web: WKWebView?
    @State private var error: String?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("VK Authorization").font(.title2.bold()); Spacer()
                Button("Close") { dismiss() }; Button("Save Session") { save() }.buttonStyle(.glassProminent)
            }.padding(20)
            Text("Sign in on the VK website. Your password is not stored by VBridge.").font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
            if let error { Text(error).foregroundStyle(.red).padding(12) }
            MacVKWebView(web: $web)
        }
    }
    private func save() {
        web?.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let trusted = cookies.filter { cookie in
                let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                return (host == "vk.ru" || host.hasSuffix(".vk.ru") || host == "vk.com" || host.hasSuffix(".vk.com")) &&
                    (cookie.expiresDate.map { $0 > Date() } ?? true)
            }
            guard trusted.contains(where: { ["remixsid", "remixsid6"].contains($0.name) && !$0.value.isEmpty }) else {
                error = "Finish signing in to VK before saving."; return
            }
            let value = HTTPCookie.requestHeaderFields(with: trusted)["Cookie"] ?? ""
            do {
                try MacKeychain.write(Data(value.utf8), account: "vk-cookie")
                let sessionCookies = trusted.filter { ["remixsid", "remixsid6"].contains($0.name) }
                let expiry = sessionCookies.compactMap(\.expiresDate).min() ?? Date().addingTimeInterval(86400)
                UserDefaults.standard.set(expiry.timeIntervalSince1970, forKey: "mac.vkCookieExpiry")
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
private struct MacVKWebView: NSViewRepresentable {
    @Binding var web: WKWebView?
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: URL(string: "https://vk.ru/")!))
        DispatchQueue.main.async { web = view }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) { }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { view.stopLoading(); view.navigationDelegate = nil }
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.targetFrame?.isMainFrame != false, let url = navigationAction.request.url else { decisionHandler(.allow); return }
            let host = url.host?.lowercased() ?? ""
            let allowed = url.scheme == "https" && (host == "vk.ru" || host.hasSuffix(".vk.ru") || host == "vk.com" || host.hasSuffix(".vk.com"))
            decisionHandler(allowed || url.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
}
