import Foundation
import Combine

@MainActor
final class ServerClientLoader: ObservableObject {
    @Published private(set) var inventories: [UUID: ServerClientInventory] = [:]
    @Published private(set) var isLoading = false

    /// Limit SSH connections to three VPS at once. Results are published only
    /// while this loading task is active; leaving the editor cancels publication.
    func load(_ servers: [SavedServer]) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        await withTaskGroup(of: (UUID, ServerClientCatalog?, String?).self) { group in
            var iterator = servers.makeIterator()
            func enqueue(_ server: SavedServer) {
                group.addTask {
                    do { return (server.id, try await ServerCatalogBridge.fetch(server), nil) }
                    catch is CancellationError { return (server.id, nil, nil) }
                    catch { return (server.id, nil, error.localizedDescription) }
                }
            }
            for _ in 0..<3 {
                if let server = iterator.next() { enqueue(server) }
            }
            while let (id, catalog, error) = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); return }
                var inventory = inventories[id] ?? ServerClientInventory()
                if let catalog { inventory.apply(catalog) }
                else { inventory.serverError = error }
                inventories[id] = inventory
                if let server = iterator.next() { enqueue(server) }
            }
        }
    }
}
