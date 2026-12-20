import Foundation

/// Local authoring data, separate from the versioned subscription wire format.
/// Contains no SSH credentials, client configurations, or published token.
struct MultiLinkDraft: Codable, Identifiable, Equatable {
    enum Lifetime: String, Codable, CaseIterable {
        case unlimited
        case days30
        case days90
        case year
    }

    var id = UUID()
    var name = ""
    var lifetime: Lifetime = .unlimited
    var updatedAt = Date()
    var publicationServerID: UUID?
    var clients: [MultiLinkClientReference] = []
}

/// Platform-neutral persistence; macOS can supply its own defaults suite.
struct MultiLinkDraftRepository {
    var defaults: UserDefaults = .standard
    private let key = "vbridge.multiLink.adminDrafts.v1"

    func load() throws -> [MultiLinkDraft] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return try JSONDecoder().decode([MultiLinkDraft].self, from: data)
    }

    func save(_ drafts: [MultiLinkDraft]) throws {
        var occupied: [MultiLinkClientReference] = []
        for draft in drafts {
            for reference in draft.clients {
                guard !occupied.contains(where: { reference.conflicts(with: $0) }) else {
                    throw NSError(domain: "MultiLinkDraft", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "A client is already used by another multi-link."
                    ])
                }
                occupied.append(reference)
            }
        }
        defaults.set(try JSONEncoder().encode(drafts), forKey: key)
    }
}

// Backward-compatible with drafts saved before server selection existed.
extension MultiLinkDraft {
    enum CodingKeys: String, CodingKey {
        case id, name, lifetime, updatedAt, publicationServerID, clients
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        lifetime = try values.decode(Lifetime.self, forKey: .lifetime)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        publicationServerID = try values.decodeIfPresent(UUID.self, forKey: .publicationServerID)
        clients = try values.decodeIfPresent([MultiLinkClientReference].self, forKey: .clients) ?? []
    }
}
