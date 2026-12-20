import Foundation

struct ClientSubscription: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var url: String
    var name: String
    var updatedAt: Int64
    var expiresAt: Int64?
    var entryIds: [String]
    var lastSyncAt: Date
    var etag: String?
}

struct ClientSubscriptionResult: Decodable, Sendable {
    var id: String
    var url: String
    var notModified: Bool
    var etag: String?
    var payload: SubscriptionAdminPayload?
}

struct ClientSubscriptionFailure: LocalizedError {
    var code: String
    var message: String
    var errorDescription: String? { message }
    static var invalid: Self { Self(code: "invalid_payload", message: "Unsupported or damaged multi-link response. Saved profiles were kept.") }
}

/// One atomic secure envelope: profiles, subscription URLs, metadata and link
/// tokens move together. No pending profile/token writes need a rollback.
struct ProfileLibraryState: Codable {
    var version = 1
    var profiles: [VPNProfile] = []
    var selectedProfileID: UUID?
    var subscriptions: [ClientSubscription] = []
    var tokens: [String: String] = [:]
}

protocol ProfileLibraryVault {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

struct ProfileLibraryRepository {
    let vault: any ProfileLibraryVault
    var defaults: UserDefaults = .standard

    func load() throws -> ProfileLibraryState {
        if let data = try vault.read() {
            let state = try JSONDecoder().decode(ProfileLibraryState.self, from: data)
            guard state.version == 1 else { throw ClientSubscriptionFailure(code: "storage", message: "Unsupported profile library version.") }
            cleanupLegacy()
            defaults.set(state.selectedProfileID?.uuidString, forKey: "selectedProfileID")
            return state
        }
        var state = ProfileLibraryState()
        if let data = defaults.data(forKey: "vpnProfiles") {
            state.profiles = try JSONDecoder().decode([VPNProfile].self, from: data)
        } else if let link = defaults.string(forKey: "vkLink"), !link.contains("YOUR_INVITE_LINK") {
            state.profiles = [VPNProfile(name: "Profile 1", vkLink: link,
                peerAddr: defaults.string(forKey: "peerAddr") ?? "", listenAddr: defaults.string(forKey: "listenAddr") ?? "127.0.0.1:9000",
                nValue: max(defaults.object(forKey: "nValue") as? Int ?? 10, 1), credsGroupSize: max(defaults.object(forKey: "credsGroupSize") as? Int ?? 12, 1),
                wgQuickConfig: defaults.string(forKey: "wgQuickConfig") ?? "", turnHost: defaults.string(forKey: "turnHost") ?? "",
                turnPort: defaults.string(forKey: "turnPort") ?? "", useUdp: defaults.object(forKey: "useUdp") as? Bool ?? false)]
        }
        let selected = defaults.string(forKey: "selectedProfileID").flatMap(UUID.init(uuidString:))
        state.selectedProfileID = state.profiles.contains { $0.id == selected } ? selected : state.profiles.first?.id
        if defaults.data(forKey: "vpnProfiles") != nil || !state.profiles.isEmpty {
            try save(state)
            cleanupLegacy()
        }
        return state
    }

    private func cleanupLegacy() {
        for key in ["vpnProfiles", "vkLink", "peerAddr", "listenAddr", "nValue", "credsGroupSize", "wgQuickConfig", "turnHost", "turnPort", "useUdp"] {
            defaults.removeObject(forKey: key)
        }
    }

    func save(_ state: ProfileLibraryState) throws {
        guard Set(state.profiles.map(\.id)).count == state.profiles.count,
              Set(state.subscriptions.map(\.id)).count == state.subscriptions.count else { throw ClientSubscriptionFailure.invalid }
        try vault.write(JSONEncoder().encode(state))
        // SplitTunnelStorage reads this nonsecret selection mirror. Profile
        // configurations and subscription capability URLs have no defaults copy.
        defaults.set(state.selectedProfileID?.uuidString, forKey: "selectedProfileID")
    }
}
