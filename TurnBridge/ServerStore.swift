import Foundation
import Combine

@MainActor
final class ServerStore: ObservableObject {
    static let shared = ServerStore()
    @Published private(set) var state = ServerCatalogState()
    @Published private(set) var loadError: String?
    @Published private(set) var isLoaded = false
    private let repository: ServerCatalogRepository

    var servers: [SavedServer] { state.servers }
    var selectedID: UUID? { state.selectedID }
    var selectedSettings: ServerDeploymentSettings? {
        guard isLoaded else { return nil }
        return servers.first { $0.id == selectedID }?.settings
    }

    init(repository: ServerCatalogRepository = ServerCatalogRepository(vault: ServerCatalogKeychain())) {
        self.repository = repository
        reload()
    }

    func reload() {
        do {
            state = try repository.load()
            isLoaded = true
            loadError = nil
        } catch {
            isLoaded = false
            loadError = error.localizedDescription
        }
    }

    private func commit(_ next: ServerCatalogState) throws {
        guard isLoaded else {
            throw NSError(domain: "ServerCatalog", code: 2, userInfo: [NSLocalizedDescriptionKey: loadError ?? "Server catalog is unavailable."])
        }
        try repository.save(next)
        state = next
    }

    func saveServer(_ server: SavedServer) throws {
        var next = state
        if let index = next.servers.firstIndex(where: { $0.id == server.id }) { next.servers[index] = server }
        else { next.servers.append(server) }
        next.selectedID = server.id
        try commit(next)
    }

    func saveSettings(_ settings: ServerDeploymentSettings, for id: UUID) throws {
        var next = state
        if let index = next.servers.firstIndex(where: { $0.id == id }) {
            next.servers[index].settings = settings
        } else {
            next.servers.append(SavedServer(id: id, name: "", settings: settings))
        }
        next.selectedID = id
        try commit(next)
    }

    func select(_ id: UUID) throws {
        guard servers.contains(where: { $0.id == id }) else { return }
        var next = state
        next.selectedID = id
        try commit(next)
    }

    func rename(_ id: UUID, to name: String) throws {
        var next = state
        guard let index = next.servers.firstIndex(where: { $0.id == id }) else { return }
        next.servers[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try commit(next)
    }

    func delete(_ id: UUID) throws {
        var next = state
        next.servers.removeAll { $0.id == id }
        if next.selectedID == id { next.selectedID = next.servers.first?.id }
        try commit(next)
    }
}
