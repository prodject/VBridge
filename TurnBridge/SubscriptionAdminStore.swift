import Foundation
import Combine

@MainActor
final class SubscriptionAdminStore: ObservableObject {
    @Published private(set) var installations: [SubscriptionInstallation] = []
    @Published private(set) var isBusy = false
    @Published private(set) var lastPublished: RemoteSubscription?
    @Published var errorMessage: String?
    @Published private(set) var needsReload = false
    @Published private(set) var loadedServerID: UUID?

    private func list(_ server: SavedServer) async throws -> [SubscriptionInstallation] {
        try await SubscriptionAdminBridge.call(SubscriptionAdminRequest(action: "sub.list"), server: server).installations ?? []
    }

    func load(_ server: SavedServer) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let values = try await list(server)
            installations = values
            loadedServerID = server.id
            needsReload = false
        } catch { needsReload = true; failure(error) }
    }

    func install(_ server: SavedServer, port: Int) async {
        await mutate(server) {
            _ = try await SubscriptionAdminBridge.call(SubscriptionAdminRequest(action: "sub.install", subPort: port), server: server)
        }
    }

    func patch(_ record: RemoteSubscription, serviceID: String, server: SavedServer, patch: SubscriptionPatch) async {
        await mutate(server) {
            _ = try await SubscriptionAdminBridge.call(SubscriptionAdminRequest(action: "sub.patch", serviceID: serviceID, token: record.token, expectedRevision: record.revision, patch: patch), server: server)
        }
    }

    func revoke(_ record: RemoteSubscription, serviceID: String, server: SavedServer) async {
        await mutate(server) {
            _ = try await SubscriptionAdminBridge.call(SubscriptionAdminRequest(action: "sub.delete", serviceID: serviceID, token: record.token, expectedRevision: record.revision), server: server)
        }
    }

    /// Re-fetch all selected configurations immediately before publication.
    /// A failed catalog/client lookup cannot publish a stale or partial list.
    func publish(_ draft: MultiLinkDraft, server: SavedServer, serviceID: String,
                 knownServers: [SavedServer], replacing: RemoteSubscription? = nil) async {
        await mutate(server) {
            guard !draft.clients.isEmpty else { throw SubscriptionAdminFailure(message: "Select at least one client.") }
            var entries: [SubscriptionServerEntry] = []
            for id in Set(draft.clients.map(\.serverID)) {
                guard let source = knownServers.first(where: { $0.id == id }) else {
                    throw SubscriptionAdminFailure(message: "A selected VPS is no longer saved.")
                }
                let catalog = try await ServerCatalogBridge.fetch(source)
                for reference in draft.clients.filter({ $0.serverID == id }) {
                    guard let provider = catalog.protocols.first(where: { $0.provider == reference.provider }),
                          provider.error == nil || provider.error == "",
                          let client = provider.clients.first(where: { $0.id == reference.entryID }), client.enabled else {
                        throw SubscriptionAdminFailure(message: "A selected client is unavailable or inactive. Reload clients before publishing.")
                    }
                    entries.append(SubscriptionServerEntry(id: client.id, name: source.displayName + " — " + client.name,
                        provider: client.provider.rawValue, peer: client.peer, link: client.link, turn: "dion:auto", useDION: true, enabled: true))
                }
            }
            entries.sort { ($0.id ?? "") < ($1.id ?? "") }
            // Preflight every known hosting VPS. Server-side locking enforces
            // assignments across services on the target VPS; global atomicity
            // across independent VPS would require a shared assignment registry.
            for known in knownServers {
                let services = try await list(known)
                for service in services {
                    for record in service.subscriptions {
                        if known.id == server.id && service.serviceID == serviceID && record.token == replacing?.token { continue }
                        guard let payload = record.payload else {
                            throw SubscriptionAdminFailure(message: "An existing subscription could not be checked. Review its server before publishing.")
                        }
                        if payload.servers.contains(where: { old in entries.contains { $0.conflicts(with: old) } }) {
                            throw SubscriptionAdminFailure(message: "A selected client is already assigned to an existing subscription.")
                        }
                    }
                }
            }
            let now = Date()
            let old = replacing?.payload
            if replacing != nil && old == nil {
                throw SubscriptionAdminFailure(message: "The existing subscription format cannot be safely replaced. Review it before changing clients.")
            }
            let payload = SubscriptionAdminPayload(name: old?.name ?? draft.name, updatedAt: Int64(now.timeIntervalSince1970 * 1000),
                expiresAt: replacing == nil ? draft.lifetime.expiration(now: now) : old?.expiresAt, servers: entries)
            let token = try replacing?.token ?? SubscriptionCapability.makeToken()
            let result = try await SubscriptionAdminBridge.call(SubscriptionAdminRequest(action: "sub.publish", serviceID: serviceID,
                token: token, expectedRevision: replacing?.revision ?? "absent", payload: payload), server: server)
            guard let record = result.subscription else {
                throw SubscriptionAdminFailure(message: "Reload subscriptions to verify publication.", commitStatus: "unknown")
            }
            lastPublished = record
        }
    }

    private func mutate(_ server: SavedServer, operation: () async throws -> Void) async {
        guard !isBusy, !needsReload, loadedServerID == server.id else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await operation()
            // A successful write followed by a failed read must not be replayed.
            needsReload = true
            installations = try await list(server)
            loadedServerID = server.id
            needsReload = false
        } catch { failure(error) }
    }

    private func failure(_ error: Error) {
        if let failure = error as? SubscriptionAdminFailure {
            if failure.commitStatus != "not_committed" || ["conflict", "revoked", "not_found"].contains(failure.code ?? "") { needsReload = true }
        } else { needsReload = true }
        errorMessage = error.localizedDescription
    }
}
