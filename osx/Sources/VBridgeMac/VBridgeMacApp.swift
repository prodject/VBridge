import AppKit
import Combine
import SwiftUI

@MainActor final class MacWorkspace: ObservableObject {
    let store = MacStore()
    let engine = MacEngine()
    let updates = MacUpdates()
    static let shared = MacWorkspace()

    init() {
        let store = self.store
        engine.resolveProfile = { [weak store] profile in
            guard let store else { throw CancellationError() }
            if !store.multiLinkSelection.isAutomatic(profile.subId) { store.multiLinkSelection.cancel() }
            return try await store.multiLinkSelection.resolve(profile, in: store.library)
        }
    }
}

@MainActor final class MacLifecycle: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let hideDock = UserDefaults.standard.bool(forKey: "mac.hideDock")
        NSApp.setActivationPolicy(hideDock ? .accessory : .regular)
        if !hideDock { NSApp.activate(ignoringOtherApps: true) }
        MacWorkspace.shared.engine.startMonitoring()
        MacWorkspace.shared.updates.start()
        Task {
            let store = MacWorkspace.shared.store
            await store.subscriptions.refreshAtLaunch(in: store.library, validate: ClientSubscriptionValidation.validate)
        }
        if CommandLine.arguments.contains("--vbridge-updated") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let prompt = NSAlert()
                prompt.messageText = "VBridge was updated."
                prompt.informativeText = "Would you like to install the updated VPN helper too? macOS will request administrator approval. Installing it may disconnect the current VPN session."
                prompt.addButton(withTitle: "Update Helper")
                prompt.addButton(withTitle: "Later")
                if prompt.runModal() == .alertFirstButtonReturn { MacWorkspace.shared.engine.installHelper() }
            }
        }
        VBridgeShare.shared.start { profile in try MacWorkspace.shared.store.save(profile) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if MacWorkspace.shared.updates.isInstalling {
            VBridgeShare.shared.stop()
            return .terminateNow
        }
        guard MacWorkspace.shared.engine.active else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit VBridge?"
        alert.informativeText = "The VPN is still running. You can keep it connected or disconnect before quitting."
        alert.addButton(withTitle: "Disconnect and Quit")
        alert.addButton(withTitle: "Keep VPN Running")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task {
                do {
                    try await MacWorkspace.shared.engine.shutdown()
                    VBridgeShare.shared.stop()
                    NSApp.reply(toApplicationShouldTerminate: true)
                } catch {
                    let failure = NSAlert(error: error); failure.runModal()
                    NSApp.reply(toApplicationShouldTerminate: false)
                }
            }
            return .terminateLater
        case .alertSecondButtonReturn:
            VBridgeShare.shared.stop()
            return .terminateNow
        default: return .terminateCancel
        }
    }
}

@main struct VBridgeMacApp: App {
    @NSApplicationDelegateAdaptor(MacLifecycle.self) private var lifecycle
    private let workspace = MacWorkspace.shared
    var body: some Scene {
        Window("VBridge", id: "main") {
            MacRootView(store: workspace.store, engine: workspace.engine)
                .frame(minWidth: 780, minHeight: 520)
                .onOpenURL { url in
                    Task { do {
                        if url.isFileURL {
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 65537) <= 65536 else { throw failure("Maximum profile size is 64 KB.") }
                            try await workspace.store.importText(String(contentsOf: url, encoding: .utf8))
                        } else { try await workspace.store.importText(url.absoluteString) }
                    } catch { workspace.store.error = error.localizedDescription } }
                }
        }
        .defaultSize(width: 1100, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Profile…") { NotificationCenter.default.post(name: .macImportProfile, object: nil) }.keyboardShortcut("o")
            }
        }
        Settings { MacSettingsView(engine: workspace.engine, updates: workspace.updates).frame(width: 570, height: 560) }
        MenuBarExtra {
            MacTrayView(store: workspace.store, engine: workspace.engine)
        } label: {
            MacTrayLabel(engine: workspace.engine)
        }
        .menuBarExtraStyle(.menu)
    }
}

extension Notification.Name { static let macImportProfile = Notification.Name("VBridge.Mac.importProfile") }

private struct MacTrayLabel: View {
    @ObservedObject var engine: MacEngine
    var body: some View {
        Image(systemName: engine.phase == .connected ? "shield.lefthalf.filled" : "shield")
            .accessibilityLabel("VBridge: \(engine.phase.rawValue)")
    }
}
private struct MacTrayView: View {
    @ObservedObject var store: MacStore
    @ObservedObject var engine: MacEngine
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Text("VBridge · \(engine.phase.rawValue)")
        if let profile = store.current { Text(profile.name) }
        if !engine.helperAvailable { Text("Helper unavailable") }
        Divider()
        if engine.active {
            Button(engine.phase == .connecting ? "Cancel Connection" : "Disconnect") { engine.disconnect() }
                .disabled(engine.phase == .disconnecting)
            if let profile = store.profiles.first(where: { $0.id == engine.activeProfileID }) {
                Button("Reconnect") { engine.disconnect(reconnect: profile) }.disabled(engine.busy)
            }
        } else {
            Button("Connect") { if let profile = store.current { engine.connect(profile) } }
                .disabled(store.current == nil || !engine.helperAvailable)
        }
        Menu("Profile") {
            ForEach(store.profiles) { profile in
                Button { store.selected = profile.id } label: {
                    if profile.id == store.selected { Label(profile.name, systemImage: "checkmark") }
                    else { Text(profile.name) }
                }.disabled(engine.active)
            }
        }
        Divider()
        Button("Open VBridge") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("Settings…") { openSettings(); NSApp.activate(ignoringOtherApps: true) }
        Divider()
        Button("Quit VBridge") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
