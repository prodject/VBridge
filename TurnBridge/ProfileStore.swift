import Foundation
import Combine

class ProfileStore: ObservableObject {
    @Published var profiles: [VPNProfile] = []
    @Published var selectedProfileID: UUID?
    @Published private(set) var subscriptions: [ClientSubscription] = []
    @Published private(set) var persistenceError: String?
    @Published private(set) var isLoaded = false
    private let repository: ProfileLibraryRepository
    private let deleteLegacyToken: (UUID) -> Void
    private var committed = ProfileLibraryState()
    private var tokens: [String: String] = [:]

    var library: ProfileLibraryState {
        ProfileLibraryState(profiles: profiles, selectedProfileID: selectedProfileID, subscriptions: subscriptions, tokens: tokens)
    }

    var selectedProfile: VPNProfile? {
        get { profiles.first { $0.id == selectedProfileID } }
        set {
            guard let newValue, let index = profiles.firstIndex(where: { $0.id == newValue.id }) else { return }
            profiles[index] = newValue
            save()
        }
    }

    init(repository: ProfileLibraryRepository = ProfileLibraryRepository(vault: ProfileLibraryKeychain()),
         deleteLegacyToken: @escaping (UUID) -> Void = { CSQTTTokenStore.delete(for: $0) }) {
        self.repository = repository
        self.deleteLegacyToken = deleteLegacyToken
        reload()
    }

    func reload() {
        do {
            let state = try repository.load()
            publish(state)
            committed = state
            isLoaded = true
            persistenceError = nil
        } catch { persistenceError = error.localizedDescription; isLoaded = false }
    }

    private func publish(_ state: ProfileLibraryState) {
        subscriptions = state.subscriptions
        tokens = state.tokens
        profiles = state.profiles
        selectedProfileID = state.selectedProfileID
    }

    func commit(_ state: ProfileLibraryState) throws {
        guard isLoaded else { throw ClientSubscriptionFailure(code: "storage", message: persistenceError ?? "Profile library is unavailable.") }
        try repository.save(state)
        committed = state
        publish(state)
        persistenceError = nil
    }

    @discardableResult
    func addProfile(_ profile: VPNProfile) -> Bool {
        var profile = profile
        // Single-profile imports/sharing are independent of the source device's
        // subscription. They never inherit a foreign ownership reference.
        profile.subId = nil
        profile.subEntryId = nil
        profile.name = uniqueName(for: profile.name.isEmpty ? "Profile" : profile.name)
        var next = library
        next.profiles.append(profile)
        next.selectedProfileID = profile.id
        do { try commit(next); return true }
        catch { persistenceError = error.localizedDescription; return false }
    }

    func deleteProfile(_ id: UUID) {
        var next = library
        if let subID = next.profiles.first(where: { $0.id == id })?.subId,
           let index = next.subscriptions.firstIndex(where: { $0.id == subID }) {
            // Force a full response on the next refresh rather than accepting
            // a 304 against an incomplete local list.
            next.subscriptions[index].etag = nil
        }
        next.profiles.removeAll { $0.id == id }
        next.tokens[id.uuidString] = nil
        if next.selectedProfileID == id { next.selectedProfileID = next.profiles.first?.id }
        do { try commit(next); deleteLegacyToken(id) }
        catch { persistenceError = error.localizedDescription }
    }

    func removeSubscription(_ id: String) throws {
        let removed = profiles.filter { $0.subId == id }.map(\.id)
        try commit(ClientSubscriptionSync.removing(id, from: library))
        for id in removed { deleteLegacyToken(id) }
    }

    func uniqueName(for base: String) -> String {
        let existing = Set(profiles.map(\.name))
        if !existing.contains(base) { return base }
        var index = 2
        while existing.contains("\(base) \(index)") { index += 1 }
        return "\(base) \(index)"
    }

    func save() {
        do { try commit(library) }
        catch { publish(committed); persistenceError = error.localizedDescription }
    }
}
