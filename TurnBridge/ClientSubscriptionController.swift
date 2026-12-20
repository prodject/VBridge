import Foundation
import Combine

@MainActor
final class ClientSubscriptionController: ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var lastErrors: [String: String] = [:]
    @Published var importError: String?
    typealias Fetch = @Sendable (String, String?) async throws -> ClientSubscriptionResult
    private let fetch: Fetch
    private var refreshedAtLaunch = false

    init(fetch: @escaping Fetch = { try await ClientSubscriptionBridge.fetch(url: $0, etag: $1) }) {
        self.fetch = fetch
    }

    func importURL(_ url: String, into store: ProfileStore, validate: (VPNProfile) throws -> Void) async throws {
        do { try await performImport(url, into: store, validate: validate) }
        catch is CancellationError { throw CancellationError() }
        catch { importError = error.localizedDescription; throw error }
    }

    private func performImport(_ url: String, into store: ProfileStore, validate: (VPNProfile) throws -> Void) async throws {
        guard !isBusy else { throw ClientSubscriptionFailure(code: "busy", message: "A multi-link update is already running. Try again shortly.") }
        isBusy = true
        defer { isBusy = false }
        // A re-import is a refresh; use the server's normalized ID after fetch
        // to avoid duplicate groups, including fragment-only URL differences.
        let knownBeforeFetch = Set(store.subscriptions.map(\.id))
        let existing = store.subscriptions.first { $0.url == url.trimmingCharacters(in: .whitespacesAndNewlines) }
        let result = try await fetch(url, existing?.etag)
        try Task.checkCancellation()
        if knownBeforeFetch.contains(result.id), !store.subscriptions.contains(where: { $0.id == result.id }) { throw CancellationError() }
        let next = try ClientSubscriptionSync.plan(result, current: store.library, validate: validate)
        try store.commit(next)
        lastErrors[result.id] = nil
        importError = nil
    }

    func refresh(_ id: String, in store: ProfileStore, validate: (VPNProfile) throws -> Void) async {
        guard !isBusy, let subscription = store.subscriptions.first(where: { $0.id == id }) else { return }
        isBusy = true
        defer { isBusy = false }
        await refreshOne(subscription, in: store, validate: validate)
    }

    func refreshAtLaunch(in store: ProfileStore, validate: (VPNProfile) throws -> Void) async {
        guard !refreshedAtLaunch, !isBusy, store.isLoaded else { return }
        refreshedAtLaunch = true
        isBusy = true
        defer { isBusy = false }
        for subscription in store.subscriptions {
            guard !Task.isCancelled else { return }
            await refreshOne(subscription, in: store, validate: validate)
        }
    }

    private func refreshOne(_ subscription: ClientSubscription, in store: ProfileStore, validate: (VPNProfile) throws -> Void) async {
        do {
            let result = try await fetch(subscription.url, subscription.etag)
            try Task.checkCancellation()
            // Deleting a subscription while downloading must not resurrect it.
            guard store.subscriptions.contains(where: { $0.id == subscription.id && $0.url == subscription.url }) else { return }
            try store.commit(ClientSubscriptionSync.plan(result, current: store.library, validate: validate))
            lastErrors[subscription.id] = nil
        } catch is CancellationError { }
        catch { lastErrors[subscription.id] = error.localizedDescription }
    }
}
