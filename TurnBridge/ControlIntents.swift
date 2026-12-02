#if !targetEnvironment(macCatalyst)
import Foundation
import AppIntents
import WidgetKit

@available(iOS 18.0, *)
enum VBridgeControlKind {
    static let connect = "com.prodject.vbridge.control.connect"
}

@available(iOS 18.0, *)
struct VBridgeControlValueProvider: ControlValueProvider {
    var previewValue: Bool {
        false
    }

    func currentValue() async throws -> Bool {
        guard let snapshot = VBridgeLiveActivityStore.load() else {
            return false
        }

        switch snapshot.content.phase {
        case .connected, .connecting, .disconnecting:
            return true
        case .disconnected, .unknown:
            return false
        }
    }
}

@available(iOS 18.0, *)
struct ToggleVPNControlIntent: SetValueIntent {
    static var title: LocalizedStringResource = "VBridge VPN"
    static var description = IntentDescription("Opens VBridge and connects or disconnects the last used profile when shared app-extension storage is available.")
    static var openAppWhenRun = true
    static var isDiscoverable = true

    @Parameter(title: "Connected")
    var value: Bool

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            PendingShortcutActionStore.store(value ? .connect : .disconnect)
        }
        return .result()
    }
}
@available(iOS 17.0, *)
struct SetBypassTunnelIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Bypass VPN Tunnel"
    static var isDiscoverable = false
    static var openAppWhenRun = false

    @Parameter(title: "Bypass VPN Tunnel") var enabled: Bool
    init() {}
    init(enabled: Bool) { self.enabled = enabled }

    func perform() async throws -> some IntentResult {
        try await BypassTunnelControl.setEnabled(enabled)
        return .result()
    }
}

@available(iOS 17.0, *)
struct DisconnectVBridgeLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Disconnect VBridge VPN"
    static var isDiscoverable = false
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult {
        try await BypassTunnelControl.disconnect()
        return .result()
    }
}
@available(iOS 17.0, *)
struct ReconnectVBridgeLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Reconnect VBridge VPN"
    static var isDiscoverable = false
    static var openAppWhenRun = true
    func perform() async throws -> some IntentResult {
        await MainActor.run { PendingShortcutActionStore.store(.reconnect) }
        return .result()
    }
}
#endif
