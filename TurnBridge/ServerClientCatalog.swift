import Foundation

enum ServerClientProvider: String, Codable, CaseIterable, Sendable {
    case srtp, csqtt
}

/// Connection links contain client secrets. Keep fetched inventories in memory;
/// drafts store only references and labels, never a copy of these links.
struct ServerCatalogClient: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var provider: ServerClientProvider
    var peer: String
    var link: String
    var enabled: Bool

    func reference(serverID: UUID) -> MultiLinkClientReference {
        MultiLinkClientReference(serverID: serverID, entryID: id, provider: provider, name: name, peer: peer)
    }
}

struct ServerCatalogProtocol: Codable, Sendable {
    var provider: ServerClientProvider
    var clients: [ServerCatalogClient]
    var error: String?
}

struct ServerClientCatalog: Codable, Sendable {
    var protocols: [ServerCatalogProtocol]

    func validated() throws -> Self {
        var providers = Set<ServerClientProvider>()
        for item in protocols {
            guard providers.insert(item.provider).inserted else { throw invalid() }
            var ids = Set<String>()
            for client in item.clients {
                guard client.provider == item.provider, !client.id.isEmpty,
                      !client.link.isEmpty, !client.peer.isEmpty,
                      ids.insert(client.id).inserted else { throw invalid() }
            }
        }
        guard providers == Set(ServerClientProvider.allCases) else { throw invalid() }
        return self
    }

    private func invalid() -> NSError {
        NSError(domain: "ServerCatalog", code: 3, userInfo: [NSLocalizedDescriptionKey: "Server returned an invalid client catalog."])
    }
}

struct MultiLinkClientReference: Codable, Identifiable, Equatable, Sendable {
    var serverID: UUID
    var entryID: String
    var provider: ServerClientProvider
    var name: String
    var peer: String
    var id: String { serverID.uuidString + ":" + entryID }

    func conflicts(with other: Self) -> Bool {
        guard provider == other.provider, entryID == other.entryID else { return false }
        // A WireGuard public key identifies the same SRTP client even if the
        // VPS was saved twice. CSQTT tunnel addresses can repeat across VPS.
        if provider == .srtp { return true }
        return serverID == other.serverID || peer.caseInsensitiveCompare(other.peer) == .orderedSame
    }
}

/// Apply only successful protocol results. A failed VPS/protocol never clears
/// earlier rows or changes selections in the authoring draft.
struct ServerClientInventory: Sendable {
    var clients: [ServerClientProvider: [ServerCatalogClient]] = [:]
    var errors: [ServerClientProvider: String] = [:]
    var serverError: String?

    mutating func apply(_ catalog: ServerClientCatalog) {
        serverError = nil
        for item in catalog.protocols {
            if let error = item.error, !error.isEmpty {
                errors[item.provider] = error
            } else {
                clients[item.provider] = item.clients
                errors[item.provider] = nil
            }
        }
    }
}
