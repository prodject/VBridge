import Foundation

/// Same schema at the app/extension/Go boundary; never stored in VPN preferences.
struct DIONAuthorizationRecord: Codable, Equatable, Sendable {
    let authorizationID: String
    var accessToken: String
    var refreshToken: String
    var refreshExpiresAt: Double?

    enum CodingKeys: String, CodingKey {
        case authorizationID = "authorization_id"
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case refreshExpiresAt = "refresh_expires_at"
    }

    var isWellFormed: Bool {
        !authorizationID.isEmpty && [accessToken, refreshToken].allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 65_536 && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }
    }

    var isValid: Bool {
        isWellFormed && (refreshExpiresAt.map { $0 > Date().timeIntervalSince1970 } ?? true)
    }

    var json: String? {
        // The receiving owner may already hold a newer, rotated session for this ID.
        guard isWellFormed, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
