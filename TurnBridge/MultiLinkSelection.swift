import Foundation
import Combine

struct MultiLinkProbeTarget: Codable, Equatable, Sendable {
    var id: String
    var host: String

    init(_ profile: VPNProfile) {
        id = profile.id.uuidString
        // URLComponents handles bracketed IPv6 without exposing profile secrets.
        host = URLComponents(string: "udp://" + profile.peerAddr)?.host ?? ""
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }
}

struct MultiLinkProbeSample: Codable, Equatable, Sendable {
    var id: String
    var latencyMs: Int?
    var status: String

    var text: String {
        if status == "ok", let latencyMs { return "\(latencyMs) ms" }
        switch status {
        case "no_reply": return "No response"
        case "unavailable": return "Unavailable"
        default: return "—"
        }
    }
}

@MainActor
final class MultiLinkSelectionController: ObservableObject {
    typealias Probe = @Sendable ([MultiLinkProbeTarget]) async throws -> [MultiLinkProbeSample]
    @Published private(set) var automaticSubscriptionIDs: Set<String>
    @Published private(set) var samples: [String: MultiLinkProbeSample] = [:]
    @Published private(set) var isChecking = false
    private let defaults: UserDefaults
    private let probe: Probe
    private var cacheKey = ""
    private var checkedAt = Date.distantPast
    private var generation = UUID()
    private var pendingKey = ""
    private var pending: Task<[MultiLinkProbeSample], Never>?

    init(defaults: UserDefaults = .standard, probe: @escaping Probe = { try await MultiLinkProbeBridge.measure($0) }) {
        self.defaults = defaults
        self.probe = probe
        automaticSubscriptionIDs = Set(defaults.stringArray(forKey: "multilink.automaticSubscriptions") ?? [])
    }

    func isAutomatic(_ subID: String?) -> Bool { subID.map { automaticSubscriptionIDs.contains($0) } ?? false }

    func setAutomatic(_ enabled: Bool, for subID: String) {
        if enabled { automaticSubscriptionIDs.insert(subID) } else { automaticSubscriptionIDs.remove(subID) }
        defaults.set(automaticSubscriptionIDs.sorted(), forKey: "multilink.automaticSubscriptions")
    }

    private func key(_ targets: [MultiLinkProbeTarget]) -> String {
        targets.map { $0.id + ":" + $0.host }.joined(separator: "\n")
    }

    func sample(for profile: VPNProfile) -> MultiLinkProbeSample? {
        // A changed endpoint must never display a cached RTT from its old host.
        guard cacheKey.split(separator: "\n").contains(Substring(key([MultiLinkProbeTarget(profile)]))) else { return nil }
        return samples[profile.id.uuidString]
    }

    func cancel() {
        generation = UUID()
        pending?.cancel(); pending = nil
        pendingKey = ""; isChecking = false
    }

    func refresh(_ profiles: [VPNProfile], force: Bool = false) async {
        guard !profiles.isEmpty else { return }
        let targets = profiles.map(MultiLinkProbeTarget.init)
        let requestKey = key(targets)
        let age = Date().timeIntervalSince(checkedAt)
        if !force && cacheKey == requestKey && age >= 0 && age < 30 { return }
        let job: Task<[MultiLinkProbeSample], Never>
        let attempt: UUID
        if let pending, pendingKey == requestKey {
            job = pending; attempt = generation
        } else {
            cancel()
            attempt = UUID(); generation = attempt; pendingKey = requestKey
            isChecking = true
            let probe = self.probe
            job = Task { (try? await probe(targets)) ?? targets.map { MultiLinkProbeSample(id: $0.id, status: "unavailable") } }
            pending = job
        }
        let result = await job.value
        guard generation == attempt else { return }
        pending = nil; pendingKey = ""; isChecking = false
        guard !Task.isCancelled, !job.isCancelled else { return }
        let allowed = Set(targets.map(\.id))
        samples = result.reduce(into: [:]) { if allowed.contains($1.id) { $0[$1.id] = $1 } }
        cacheKey = requestKey; checkedAt = Date()
    }

    static func best(in profiles: [VPNProfile], preferred: UUID?, samples: [String: MultiLinkProbeSample]) -> VPNProfile? {
        profiles.filter { profile in
            guard let sample = samples[profile.id.uuidString] else { return false }
            return sample.status == "ok" && (sample.latencyMs ?? -1) >= 0
        }.min { lhs, rhs in
            let l = samples[lhs.id.uuidString]!.latencyMs!
            let r = samples[rhs.id.uuidString]!.latencyMs!
            if l == r { return lhs.id == preferred && rhs.id != preferred }
            return l < r
        }
    }

    /// Resolve once before bootstrap. No periodic switching or active VPN restart.
    func resolve(_ profile: VPNProfile, in store: ProfileStore) async throws -> VPNProfile {
        guard let subID = profile.subId, isAutomatic(subID) else { return profile }
        let profiles = store.profiles.filter { $0.subId == subID }
        await refresh(profiles)
        try Task.checkCancellation()
        guard store.selectedProfileID == profile.id,
              let current = store.selectedProfile, current.subId == subID else { throw CancellationError() }
        let candidates = store.profiles.filter { $0.subId == subID }
        // Subscription sync may have replaced endpoints during measurement.
        let validSamples = samples.filter { id, _ in candidates.contains { $0.id.uuidString == id && sample(for: $0) != nil } }
        guard isAutomatic(subID), let best = Self.best(in: candidates, preferred: current.id, samples: validSamples) else {
            return current // ICMP may be blocked; retain the selected server.
        }
        var state = store.library
        state.selectedProfileID = best.id
        try store.commit(state)
        return best
    }
}
