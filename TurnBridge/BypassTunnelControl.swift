import Foundation
import NetworkExtension
#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif

/// The preference is separate from the extension-confirmed state in ContentState.
enum BypassTunnelPreference {
    static let key = "bypassVPNTunnel"
    static var defaults: UserDefaults {
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.prodject.vbridge") != nil,
           let shared = UserDefaults(suiteName: "group.com.prodject.vbridge") {
            return shared
        }
        return .standard
    }
    static var enabled: Bool { defaults.bool(forKey: key) }
}

@MainActor
enum BypassTunnelControl {
    private static var busy = false
    private static var reconnectUntil = Date.distantPast
    static var isReconnecting: Bool { Date() < reconnectUntil }

    static func disconnect() async throws {
        guard let manager = try await currentManager() else { throw failure("The VPN profile is unavailable.") }
        manager.connection.stopVPNTunnel()
#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        if #available(iOS 16.2, *), var snapshot = VBridgeLiveActivityStore.load() {
            snapshot.content.phase = .disconnecting
            snapshot.content.connectedSince = nil
            snapshot.content.updatedAt = .now
            VBridgeLiveActivityStore.save(snapshot)
            for activity in Activity<VBridgeVPNLiveActivityAttributes>.activities {
                await activity.end(ActivityContent(state: snapshot.content, staleDate: .now), dismissalPolicy: .immediate)
            }
        }
#endif
    }

    static func setEnabled(_ enabled: Bool) async throws {
        guard !busy else { throw failure("A routing change is already in progress.") }
        busy = true
        defer { busy = false }

        let manager = try await currentManager()
        try await apply(enabled, manager: manager)
    }

    private static func currentManager() async throws -> NETunnelProviderManager? {

        // Both the app and widget contain this type. LiveActivityIntent runs in
        // the app, where the embedded appex gives the actual (possibly re-signed) ID.
        let plugins = Bundle.main.builtInPlugInsURL
        let bundles = plugins.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        let providerID = bundles.compactMap { Bundle(url: $0) }.first {
            ($0.infoDictionary?["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String == "com.apple.networkextension.packet-tunnel"
        }?.bundleIdentifier
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        let matching = managers.filter {
            guard let config = $0.protocolConfiguration as? NETunnelProviderProtocol else { return false }
            if let providerID { return config.providerBundleIdentifier == providerID }
            // LiveActivityIntent can be hosted without the containing app's
            // PlugIns directory. Identify only our saved control configuration.
            return config.providerConfiguration?[ProviderControlChannel.tokenKey] is String
        }
        return matching.first { $0.connection.status == .connected || $0.connection.status == .reasserting }
            ?? matching.first
    }

    static func reconnect() async throws {
        guard !busy else { throw failure("A VPN control operation is already in progress.") }
        busy = true
        reconnectUntil = Date().addingTimeInterval(20)
        defer { busy = false; reconnectUntil = Date().addingTimeInterval(3) }
        guard let manager = try await currentManager() else { throw failure("The VPN profile is unavailable.") }
        manager.connection.stopVPNTunnel()
        let deadline = Date().addingTimeInterval(15)
        while manager.connection.status != .disconnected && manager.connection.status != .invalid {
            guard Date() < deadline else { throw failure("The VPN did not finish disconnecting. Try reconnecting again.") }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if let config = manager.protocolConfiguration as? NETunnelProviderProtocol {
            config.providerConfiguration?["bypassVPNTunnel"] = BypassTunnelPreference.enabled
            manager.protocolConfiguration = config
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
        }
        // The extension owns the latest VK/DION authorization in Keychain.
        // Restart the saved profile directly, without a foreground-view action.
        try manager.connection.startVPNTunnel()
    }

    private static func apply(_ enabled: Bool, manager: NETunnelProviderManager?) async throws {
        var confirmedConnected = false
        if let manager {
            switch manager.connection.status {
            case .connected:
                guard (manager.protocolConfiguration as? NETunnelProviderProtocol)?.includeAllNetworks == false else {
                    throw failure("Reconnect the VPN before changing routing for this profile.")
                }
                guard let session = manager.connection as? NETunnelProviderSession else {
                    throw failure("The VPN session is unavailable.")
                }
                let data = try JSONSerialization.data(withJSONObject: ["command": "set_bypass", "enabled": enabled])
                let reply = try await send(data, to: session, configuration: (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration ?? [:])
                guard let result = try JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
                    throw failure("The VPN extension returned an invalid routing confirmation.")
                }
                guard result["ok"] as? Bool == true,
                      result["enabled"] as? Bool == enabled else {
                    throw failure(result["message"] as? String ?? "The VPN extension could not apply the routing change.")
                }
                confirmedConnected = true
            case .disconnected, .invalid:
                break // Save for the next connection.
            default:
                throw failure("Wait until the VPN finishes connecting or disconnecting.")
            }
        }
        BypassTunnelPreference.defaults.set(enabled, forKey: BypassTunnelPreference.key)
        BypassTunnelPreference.defaults.synchronize()
#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        if #available(iOS 16.2, *), var snapshot = VBridgeLiveActivityStore.load() {
            snapshot.content.phase = confirmedConnected ? .connected : .disconnected
            snapshot.content.bypassEnabled = enabled
            snapshot.content.updatedAt = .now
            VBridgeLiveActivityStore.save(snapshot)
            let published = VBridgeLiveActivityStore.load() ?? snapshot
            for activity in Activity<VBridgeVPNLiveActivityAttributes>.activities {
                if confirmedConnected {
                    await activity.update(ActivityContent(state: published.content, staleDate: Date().addingTimeInterval(120)))
                } else {
                    await activity.end(ActivityContent(state: snapshot.content, staleDate: nil), dismissalPolicy: .immediate)
                }
            }
        }
#endif
    }

    private static func send(_ data: Data, to session: NETunnelProviderSession, configuration: [String: Any]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            ProviderControlChannel.send(data, session: session, configuration: configuration) { response in
                if let response { continuation.resume(returning: response) }
                else { continuation.resume(throwing: failure("The VPN extension did not respond. Reconnect and try again.")) }
            }
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "VBridge.BypassTunnel", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
