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
        defaults.set(try JSONEncoder().encode(drafts), forKey: key)
    }
}
