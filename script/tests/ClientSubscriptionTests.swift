import Foundation

private final class LibraryVault: ProfileLibraryVault {
    var data: Data?
    var failWrite = false
    var writes = 0
    func read() throws -> Data? { data }
    func write(_ data: Data) throws {
        if failWrite { throw ClientSubscriptionFailure(code: "storage", message: "storage unavailable") }
        self.data = data
        writes += 1
    }
}

// Stand-in for external I/O only; controller tests inject their fetch closure.
enum ClientSubscriptionBridge {
    static func fetch(url: String, etag: String?) async throws -> ClientSubscriptionResult {
        throw ClientSubscriptionFailure(code: "test", message: "Unexpected live fetch")
    }
}

enum MultiLinkProbeBridge {
    static func measure(_ targets: [MultiLinkProbeTarget]) async throws -> [MultiLinkProbeSample] {
        fatalError("Unexpected live probe")
    }
}

private actor CountingProbe {
    var calls = 0
    func measure(_ targets: [MultiLinkProbeTarget]) -> [MultiLinkProbeSample] {
        calls += 1
        return targets.map { MultiLinkProbeSample(id: $0.id, latencyMs: $0.host == "fast.example" ? 42 : 61, status: "ok") }
    }
}

private actor SuspendedProbe {
    var continuation: CheckedContinuation<[MultiLinkProbeSample], Never>?
    func measure() async -> [MultiLinkProbeSample] {
        await withCheckedContinuation { continuation = $0 }
    }
    func pending() -> Bool { continuation != nil }
    func finish(_ samples: [MultiLinkProbeSample]) { continuation?.resume(returning: samples); continuation = nil }
}

private actor SuspendedFetch {
    var continuation: CheckedContinuation<ClientSubscriptionResult, Error>?
    func fetch() async throws -> ClientSubscriptionResult {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func pending() -> Bool { continuation != nil }
    func resolve(_ result: ClientSubscriptionResult) { continuation?.resume(returning: result); continuation = nil }
}

@main
struct ClientSubscriptionTests {
    static func srtp(_ name: String = "Remote", peer: String = "host.example:57000") throws -> SubscriptionServerEntry {
        let fields: [String: Any] = ["mode": "srtp", "turn": "dion:auto", "useDION": true, "peer": "old.example:57000", "listen": "127.0.0.1:9000", "n": 30,
            "wg": "[Interface]\nPrivateKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\nAddress = 10.1.1.2/32\n[Peer]\nPublicKey = AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=\nAllowedIPs = 0.0.0.0/0\nEndpoint = 127.0.0.1:9000\n"]
        let link = "vbridge://" + (try JSONSerialization.data(withJSONObject: fields)).base64EncodedString()
        return SubscriptionServerEntry(id: "srtp:device", name: name, provider: "srtp", peer: peer, link: link)
    }

    @MainActor
    static func main() async throws {
        try await testServerSelection()
        let suite = "vbridge.client-sub-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let manual = VPNProfile(name: "Manual", peerAddr: "manual.example:1234")
        defaults.set(try JSONEncoder().encode([manual]), forKey: "vpnProfiles")
        defaults.set(manual.id.uuidString, forKey: "selectedProfileID")
        let vault = LibraryVault()
        let repository = ProfileLibraryRepository(vault: vault, defaults: defaults)
        vault.failWrite = true
        do { _ = try repository.load(); fatalError("Migration should fail") } catch { }
        precondition(defaults.data(forKey: "vpnProfiles") != nil)
        vault.failWrite = false
        let migrated = try repository.load()
        precondition(migrated.profiles == [manual] && migrated.selectedProfileID == manual.id)
        precondition(defaults.data(forKey: "vpnProfiles") == nil)
        defaults.set("legacy private data", forKey: "wgQuickConfig")
        _ = try repository.load()
        precondition(defaults.object(forKey: "wgQuickConfig") == nil)
        let store = ProfileStore(repository: repository, deleteLegacyToken: { _ in })
        let now = Date(timeIntervalSince1970: 1734300000)
        let url = "http://host/sub/secret"
        var payload = SubscriptionAdminPayload(name: "My Multi-Link", updatedAt: 1734300000000, servers: [try srtp()])
        var result = ClientSubscriptionResult(id: "0123456789abcdef", url: url, notModified: false, etag: "one", payload: payload)
        try store.commit(ClientSubscriptionSync.plan(result, current: store.library, now: now))
        let first = store.profiles.first { $0.subId == result.id }!
        precondition(first.useDION && first.vkLink == "dion:auto" && first.peerAddr == "host.example:57000")
        precondition(first.subEntryId == "srtp:device" && store.profiles.contains(manual))
        precondition(store.selectedProfileID == manual.id)
        store.selectedProfileID = first.id
        store.save()
        payload.servers = [try srtp("Renamed", peer: "new.example:59999")]
        payload.updatedAt += 1
        result.payload = payload
        result.etag = "two"
        try store.commit(ClientSubscriptionSync.plan(result, current: store.library, now: now))
        let changed = store.profiles.first { $0.subId == result.id }!
        precondition(changed.id == first.id && changed.name == "Renamed" && changed.peerAddr == "new.example:59999")
        precondition(store.selectedProfileID == first.id)
        let before = vault.data
        vault.failWrite = true
        do { try store.commit(ClientSubscriptionSync.plan(result, current: store.library, now: now)); fatalError("Commit should fail") } catch { }
        precondition(vault.data == before && store.profiles.first { $0.id == first.id } == changed)
        vault.failWrite = false
        var invalid = result
        invalid.payload?.servers.append(SubscriptionServerEntry(id: "broken", provider: "csqtt", peer: "bad", link: "csqtt://broken"))
        do { _ = try ClientSubscriptionSync.plan(invalid, current: store.library, now: now); fatalError("Partial response accepted") } catch { }
        precondition(vault.data == before)
        do { _ = try ClientSubscriptionSync.plan(result, current: store.library, now: now, validate: { _ in throw ClientSubscriptionFailure.invalid }); fatalError("Validation failure accepted") } catch { }
        var cached = ClientSubscriptionResult(id: result.id, url: url, notModified: true, etag: "two")
        try store.commit(ClientSubscriptionSync.plan(cached, current: store.library, now: now.addingTimeInterval(10)))
        precondition(store.profiles.first { $0.id == first.id } == changed)
        store.deleteProfile(first.id)
        do { _ = try ClientSubscriptionSync.plan(cached, current: store.library, now: now); fatalError("Incomplete cache accepted a 304") } catch { }
        try store.commit(ClientSubscriptionSync.plan(result, current: store.library, now: now))
        // Existing cross-language CSQTT vectors exercise the real decoder.
        let vectors = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [[String: Any]]
        let hashes = vectors.first { $0["name"] as? String == "hashes" }!["link"] as! String
        let token = vectors.first { $0["name"] as? String == "token" }!["link"] as! String
        payload.servers = [SubscriptionServerEntry(id: "csqtt:hash", name: "DION", provider: "csqtt", peer: "override.example:48123", link: hashes),
                           SubscriptionServerEntry(id: "csqtt:token", provider: "csqtt", peer: "", link: token)]
        result.payload = payload
        try store.commit(ClientSubscriptionSync.plan(result, current: store.library, now: now))
        let csrf = store.profiles.first { $0.subEntryId == "csqtt:hash" }!
        precondition(csrf.transportMode == .csqtt && csrf.useDION && csrf.vkLink == "dion:auto" && csrf.peerAddr == "override.example:48123")
        precondition(!csrf.vkLink.contains("vk.com"))
        let tokenProfile = store.profiles.first { $0.subEntryId == "csqtt:token" }!
        precondition(tokenProfile.csqttHasAccessToken && store.library.tokens[tokenProfile.id.uuidString] == "vk1.a+b/c==&%#")
        precondition(!store.profiles.contains { $0.subEntryId == "srtp:device" })
        var expired = result
        expired.payload?.expiresAt = 1
        let protected = vault.data
        do { _ = try ClientSubscriptionSync.plan(expired, current: store.library, now: now); fatalError("Expired payload accepted") } catch { }
        precondition(vault.data == protected)
        let controller = ClientSubscriptionController(fetch: { _, _ in throw ClientSubscriptionFailure(code: "expired", message: "Expired") })
        await controller.refreshAtLaunch(in: store, validate: { _ in })
        precondition(vault.data == protected && controller.lastErrors[result.id] == "Expired")
        // A refresh completing after deletion must not recreate its profiles.
        let gate = SuspendedFetch()
        let pending = ClientSubscriptionController(fetch: { _, _ in try await gate.fetch() })
        let refresh = Task { await pending.refresh(result.id, in: store, validate: { _ in }) }
        while !(await gate.pending()) { await Task.yield() }
        try store.removeSubscription(result.id)
        await gate.resolve(result)
        await refresh.value
        precondition(store.subscriptions.isEmpty && store.profiles == [manual] && store.library.tokens.isEmpty)
        // Successful empty payload is authoritative and removes only its group.
        try store.commit(ClientSubscriptionSync.plan(result, current: store.library, now: now))
        result.payload?.servers = []
        try store.commit(ClientSubscriptionSync.plan(result, current: store.library, now: now))
        precondition(store.profiles == [manual] && store.subscriptions.count == 1)
        // A corrupt canonical library cannot reset or consume legacy data.
        vault.data = Data("corrupt".utf8)
        defaults.set(try JSONEncoder().encode([manual]), forKey: "vpnProfiles")
        do { _ = try repository.load(); fatalError("Corrupt library accepted") } catch { }
        precondition(defaults.data(forKey: "vpnProfiles") != nil)
        cached.etag = nil
        print("Client subscriptions: migration rollback, stable IDs, DION mapping, token transactions, cache safety, expiry, cancellation and multi-link server selection passed")
    }

    @MainActor
    static func testServerSelection() async throws {
        let suite = "vbridge.selection-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = LibraryVault()
        let store = ProfileStore(repository: ProfileLibraryRepository(vault: vault, defaults: defaults), deleteLegacyToken: { _ in })
        var slow = VPNProfile(name: "🇫🇮 Finland", transportMode: .csqtt, peerAddr: "slow.example:48123")
        var fast = VPNProfile(name: "🇩🇪 Germany", transportMode: .srtp, peerAddr: "fast.example:57000")
        slow.subId = "group"; fast.subId = "group"
        let manual = VPNProfile(name: "Manual", peerAddr: "manual.example:1234")
        try store.commit(ProfileLibraryState(profiles: [slow, fast, manual], selectedProfileID: slow.id))
        let probe = CountingProbe()
        let selector = MultiLinkSelectionController(defaults: defaults, probe: { await probe.measure($0) })
        precondition(!selector.isAutomatic("group") && !selector.isAutomatic(nil))
        selector.setAutomatic(true, for: "group")
        precondition(MultiLinkSelectionController(defaults: defaults).isAutomatic("group"))
        let resolved = try await selector.resolve(slow, in: store)
        precondition(resolved.id == fast.id && store.selectedProfileID == fast.id)
        _ = try await selector.resolve(fast, in: store)
        let cachedCalls = await probe.calls
        precondition(cachedCalls == 1)
        let tie = [slow.id.uuidString: MultiLinkProbeSample(id: slow.id.uuidString, latencyMs: 42, status: "ok"),
                   fast.id.uuidString: MultiLinkProbeSample(id: fast.id.uuidString, latencyMs: 42, status: "ok"),
                   manual.id.uuidString: MultiLinkProbeSample(id: manual.id.uuidString, latencyMs: 1, status: "ok")]
        precondition(MultiLinkSelectionController.best(in: [slow, fast], preferred: slow.id, samples: tie)?.id == slow.id)
        precondition(MultiLinkSelectionController.best(in: [slow], preferred: slow.id, samples: [:]) == nil)
        let noReply = MultiLinkSelectionController(defaults: defaults, probe: { $0.map { MultiLinkProbeSample(id: $0.id, status: "no_reply") } })
        let fallback = try await noReply.resolve(fast, in: store)
        precondition(fallback.id == fast.id)
        var changed = fast; changed.peerAddr = "new.example:57000"
        var state = store.library; state.profiles[1] = changed; try store.commit(state)
        precondition(selector.sample(for: changed) == nil)
        _ = try await selector.resolve(changed, in: store)
        let refreshedCalls = await probe.calls
        precondition(refreshedCalls == 2)
        // A failed secure write must not change the selected server.
        state = store.library; state.selectedProfileID = slow.id; state.profiles[1] = fast; try store.commit(state)
        let before = vault.data
        vault.failWrite = true
        do { _ = try await selector.resolve(slow, in: store); fatalError("Selection should fail atomically") } catch { }
        precondition(store.selectedProfileID == slow.id && vault.data == before)
        vault.failWrite = false
        // Late probe results cannot select a deleted subscription or another group.
        let gate = SuspendedProbe()
        let delayed = MultiLinkSelectionController(defaults: defaults, probe: { _ in await gate.measure() })
        let selection = Task { try await delayed.resolve(slow, in: store) }
        while !(await gate.pending()) { await Task.yield() }
        try store.removeSubscription("group")
        await gate.finish(Array(tie.values))
        do { _ = try await selection.value; fatalError("Deleted group was selected") } catch is CancellationError { }
        precondition(store.selectedProfileID == manual.id && store.profiles == [manual])
        let ipv6 = VPNProfile(peerAddr: "[2001:db8::1]:57000")
        precondition(MultiLinkProbeTarget(ipv6).host == "2001:db8::1")
        selector.setAutomatic(false, for: "group")
        precondition(!selector.isAutomatic("group"))
    }
}
