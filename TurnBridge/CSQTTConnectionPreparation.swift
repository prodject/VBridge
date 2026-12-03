import Foundation

enum CSQTTAuthorizationError: LocalizedError {
    case required

    var errorDescription: String? {
        "The CSQTT link's VK token is missing or expired. Import a fresh link from the server owner, or sign in to use your VK account."
    }
}

enum CSQTTConnectionPreparation {
    /// Hash links use anonymous bootstrap. A token link must validate its OWN
    /// token before any cached TURN credential can be used. Saved call hashes
    /// cannot silently bypass a missing/rejected token.
    static func prepare(_ profile: VPNProfile, loadToken: (UUID) throws -> String?,
                        createCall: (String) async throws -> String) async throws -> VPNProfile {
        try Task.checkCancellation()
        guard !profile.useDION, profile.transportMode == .csqtt, profile.csqttHasAccessToken else { return profile }
        guard let token = try loadToken(profile.id), VKCallsStartAPI.validToken(token) else {
            throw CSQTTAuthorizationError.required
        }
        let link: String
        do {
            link = try await createCall(token)
        } catch let error as VKCallURLCreatorError where error.requiresAuthorization {
            throw CSQTTAuthorizationError.required
        }
        try Task.checkCancellation()
        guard let cleanLink = canonicalCallLink(link) else { throw VKCallURLCreatorError.invalidResponse }
        var prepared = profile
        prepared.vkLink = cleanLink
        return prepared
    }

    static func canonicalCallLink(_ link: String) -> String? {
        guard callID(from: link) != nil, var url = URLComponents(string: link) else { return nil }
        url.query = nil
        url.fragment = nil
        return url.string
    }

    static func callID(from link: String) -> String? {
        guard let url = URLComponents(string: link), url.scheme == "https",
              ["vk.com", "vk.ru", "m.vk.com", "m.vk.ru"].contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              url.path.hasPrefix("/call/join/") else { return nil }
        let hash = String(url.path.dropFirst("/call/join/".count))
        guard hash.utf8.count >= 16, hash.utf8.count <= 1024,
              !hash.contains(where: \.isWhitespace),
              !hash.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              hash.rangeOfCharacter(from: CharacterSet(charactersIn: "|/?#&,+")) == nil else { return nil }
        return hash
    }
}

/// A cancelled/older pre-bootstrap must never start a later connection or
/// replace its UI state. Also guards work whose underlying API ignores cancel.
struct ConnectionPreparationGate {
    private(set) var current: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        current = id
        return id
    }

    mutating func cancel() { current = nil }
    func contains(_ id: UUID) -> Bool { current == id }
}

enum VKAccountAuthorizationError: LocalizedError {
    case required
    var errorDescription: String? {
        "VK requires an authenticated account for this call. Sign in to VK in Settings, or sign in now."
    }
}

/// Shared by preference callbacks and delayed VPN starts. Stopping or replacing
/// a request must also cancel callbacks which cannot themselves be unscheduled.
final class TunnelStartRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
