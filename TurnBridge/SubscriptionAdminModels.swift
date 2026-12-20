import Foundation
import CryptoKit
import Security

/// Version-1 interoperability format, independent of authoring UI and SSH.
struct SubscriptionServerEntry: Codable, Equatable, Sendable {
    var id: String?
    var name: String?
    var provider: String
    var peer: String
    var link: String
    var turn: String?
    var useDION: Bool?
    var enabled: Bool?

    var identity: String {
        if let id, !id.isEmpty { return id }
        return provider + ":" + SHA256.hash(data: Data(link.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    func conflicts(with other: Self) -> Bool {
        guard provider == other.provider, identity == other.identity else { return false }
        return provider == "srtp" || peer.caseInsensitiveCompare(other.peer) == .orderedSame
    }
}

struct SubscriptionAdminPayload: Codable, Sendable {
    var version: Int? = 1
    var name: String
    var updatedAt: Int64
    var expiresAt: Int64?
    var servers: [SubscriptionServerEntry]
}

extension SubscriptionAdminPayload {
    enum CodingKeys: String, CodingKey { case version, name, updatedAt, expiresAt, servers }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        updatedAt = try values.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        expiresAt = try values.decodeIfPresent(Int64.self, forKey: .expiresAt)
        if expiresAt == 0 { expiresAt = nil }
        servers = try values.decode([SubscriptionServerEntry].self, forKey: .servers)
    }
}

struct RemoteSubscription: Codable, Identifiable, Sendable {
    var token: String
    var url: String
    var revision: String
    /// Keep unknown fields on the VPS; edits send patches, not a decoded rewrite.
    var payloadJSON: String
    var id: String { token }
    var payload: SubscriptionAdminPayload? {
        try? JSONDecoder().decode(SubscriptionAdminPayload.self, from: Data(payloadJSON.utf8))
    }
}

struct SubscriptionInstallation: Codable, Identifiable, Sendable {
    var serviceID: String
    var managed: Bool
    var active: Bool
    var port: Int
    var subscriptions: [RemoteSubscription]
    var id: String { serviceID }
}

struct SubscriptionAdminResponse: Decodable, Sendable {
    var ok: Bool
    var message: String
    var code: String?
    var commitStatus: String?
    var installations: [SubscriptionInstallation]?
    var subscription: RemoteSubscription?
}

struct SubscriptionAdminFailure: LocalizedError {
    var message: String
    var commitStatus: String = "not_committed"
    var code: String?
    var errorDescription: String? { message }
}

extension MultiLinkDraft.Lifetime {
    func expiration(now: Date) -> Int64? {
        let seconds: TimeInterval
        switch self {
        case .unlimited: return nil
        case .days30: seconds = 30 * 86400
        case .days90: seconds = 90 * 86400
        case .year: seconds = 365 * 86400
        }
        return Int64(now.addingTimeInterval(seconds).timeIntervalSince1970 * 1000)
    }
}

struct SubscriptionPatch: Encodable, Sendable {
    var name: String
    var expiresAt: Int64?
    var enabled: [String: Bool]

    private enum CodingKeys: String, CodingKey { case name, expiresAt, enabled }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(name, forKey: .name)
        // Explicit null removes an expiry; omission would preserve it.
        if let expiresAt { try values.encode(expiresAt, forKey: .expiresAt) }
        else { try values.encodeNil(forKey: .expiresAt) }
        try values.encode(enabled, forKey: .enabled)
    }
}

enum SubscriptionCapability {
    static func makeToken() throws -> String {
        var data = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, data.count, &data) == errSecSuccess else {
            throw SubscriptionAdminFailure(message: "Unable to generate a secure multi-link token.")
        }
        return data.map { String(format: "%02x", $0) }.joined()
    }

}
