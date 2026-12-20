import Foundation

private final class MemoryVault: ServerCatalogVault {
    var data: Data?
    var failWrite = false
    var writes = 0
    func read() throws -> Data? { data }
    func write(_ data: Data) throws {
        if failWrite { throw NSError(domain: "test", code: 1) }
        self.data = data
        writes += 1
    }
}

@main
struct ServerCatalogTests {
    @MainActor
    static func main() throws {
        let suite = "vbridge.catalog-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("csqtt", forKey: "deploy.kind")
        defaults.set("vpn.example", forKey: "deploy.host")
        defaults.set(" admin ", forKey: "deploy.user")
        defaults.set(" p@ss\n+ ", forKey: "deploy.password")
        defaults.set(2222, forKey: "deploy.sshPort")
        defaults.set("panel secret", forKey: "deploy.csqttWebPassword")
        defaults.set("owner secret", forKey: "deploy.mainPassword")
        defaults.set("bot secret", forKey: "deploy.botToken")
        defaults.set(true, forKey: "deploy.manualPorts")
        defaults.set(48123, forKey: "deploy.dtlsPort")
        defaults.set(48124, forKey: "deploy.wgPort")
        defaults.set(59999, forKey: "deploy.srtpDtlsPort")
        defaults.set("update_preserve", forKey: "deploy.launchAction")
        let vault = MemoryVault()
        let repo = ServerCatalogRepository(vault: vault, defaults: defaults)
        vault.failWrite = true
        do { _ = try repo.load(); fatalError("Migration should fail") } catch { }
        precondition(defaults.string(forKey: "deploy.password") == " p@ss\n+ ")
        precondition(vault.data == nil)
        vault.failWrite = false
        let state = try repo.load()
        precondition(state.servers.count == 1)
        let migrated = state.servers[0]
        precondition(state.selectedID == migrated.id)
        precondition(migrated.settings.password == " p@ss\n+ ")
        precondition(migrated.settings.user == " admin ")
        precondition(migrated.settings.sshPort == 2222)
        precondition(migrated.settings.csqttWebPassword == "panel secret")
        precondition(migrated.settings.mainPassword == "owner secret")
        precondition(migrated.settings.botToken == "bot secret")
        precondition(migrated.settings.csqttPeerPort == 48123 && migrated.settings.csqttWebPort == 48124)
        precondition(migrated.settings.csqttManualPorts)
        precondition(migrated.settings.srtpDtlsPort == 59999)
        for key in ServerDeploymentSettings.legacyKeys { precondition(defaults.object(forKey: key) == nil) }
        precondition(defaults.string(forKey: "deploy.launchAction") == "update_preserve")
        let again = try repo.load()
        precondition(again == state && vault.writes == 1)
        let store = ServerStore(repository: repo)
        var second = ServerDeploymentSettings()
        second.host = "second.example"
        second.password = "another secret"
        second.deployKind = "srtp"
        let secondID = UUID()
        try store.saveSettings(second, for: secondID)
        try store.select(migrated.id)
        precondition(store.selectedSettings == migrated.settings)
        try store.rename(secondID, to: "Office")
        precondition(store.servers.first { $0.id == secondID }?.name == "Office")
        vault.failWrite = true
        do { try store.delete(migrated.id); fatalError("Save should fail") } catch { }
        precondition(store.servers.count == 2 && store.selectedID == migrated.id)
        vault.failWrite = false
        try store.delete(migrated.id)
        precondition(store.selectedID == secondID)
        precondition(tryLoad(repo).servers[0].settings.password == "another secret")
        // A corrupt vault cannot trigger a new empty catalog or remove legacy data.
        defaults.set("keep me", forKey: "deploy.password")
        vault.data = Data("not json".utf8)
        do { _ = try repo.load(); fatalError("Corrupt vault should fail") } catch { }
        precondition(defaults.string(forKey: "deploy.password") == "keep me")
        defaults.removePersistentDomain(forName: suite)
        // Hostless custom settings are also preserved during migration.
        defaults.set("custom", forKey: "deploy.dns1")
        let hostless = try ServerCatalogRepository(vault: MemoryVault(), defaults: defaults).load()
        precondition(hostless.servers.count == 1 && hostless.servers[0].settings.dns1 == "custom")
        defaults.removePersistentDomain(forName: suite)
        defaults.set("srtp", forKey: "deploy.kind")
        precondition(ServerDeploymentSettings(legacy: defaults).srtpDtlsPort == 57000)
        defaults.removePersistentDomain(forName: suite)

        let reference = MultiLinkClientReference(serverID: secondID, entryID: "srtp:key", provider: .srtp, name: "Device", peer: "second.example:57000")
        var draft = MultiLinkDraft()
        draft.name = "Phone"
        let oldData = try JSONEncoder().encode(draft)
        var old = try JSONSerialization.jsonObject(with: oldData) as! [String: Any]
        old.removeValue(forKey: "clients")
        old.removeValue(forKey: "publicationServerID")
        let decoded = try JSONDecoder().decode(MultiLinkDraft.self, from: JSONSerialization.data(withJSONObject: old))
        precondition(decoded.clients.isEmpty && decoded.publicationServerID == nil)
        draft.clients = [reference]
        draft.publicationServerID = secondID
        let drafts = MultiLinkDraftRepository(defaults: defaults)
        try drafts.save([draft])
        precondition(tryLoadDrafts(drafts) == [draft])
        var other = MultiLinkDraft()
        other.name = "Another user"
        other.clients = [reference]
        do { try drafts.save([draft, other]); fatalError("Duplicate assignment should fail") } catch { }
        precondition(tryLoadDrafts(drafts) == [draft])
        var duplicateVPSReference = reference
        duplicateVPSReference.serverID = UUID()
        precondition(reference.conflicts(with: duplicateVPSReference))
        var csqttReference = reference
        csqttReference.provider = .csqtt
        csqttReference.entryID = "csqtt:10.66.67.3:device"
        var distinctVPSReference = csqttReference
        distinctVPSReference.serverID = UUID()
        distinctVPSReference.peer = "other.example:46000"
        precondition(!csqttReference.conflicts(with: distinctVPSReference))
        distinctVPSReference.peer = csqttReference.peer
        precondition(csqttReference.conflicts(with: distinctVPSReference))
        let client = ServerCatalogClient(id: "srtp:key", name: "Device", provider: .srtp, peer: reference.peer, link: "vbridge://secret", enabled: true)
        var inventory = ServerClientInventory()
        let success = ServerClientCatalog(protocols: [ServerCatalogProtocol(provider: .srtp, clients: [client]), ServerCatalogProtocol(provider: .csqtt, clients: [])])
        _ = try success.validated()
        inventory.apply(success)
        inventory.apply(ServerClientCatalog(protocols: [ServerCatalogProtocol(provider: .srtp, clients: [], error: "offline"), ServerCatalogProtocol(provider: .csqtt, clients: [])]))
        precondition(inventory.clients[.srtp] == [client] && inventory.errors[.srtp] == "offline")
        let duplicate = ServerClientCatalog(protocols: [ServerCatalogProtocol(provider: .srtp, clients: [client, client]), ServerCatalogProtocol(provider: .csqtt, clients: [])])
        do { _ = try duplicate.validated(); fatalError("Duplicate identity should fail") } catch { }
        print("Server catalog: secure migration/retry, isolated VPS settings, failed writes, legacy drafts, client ownership and partial refresh passed")
    }

    static func tryLoad(_ repo: ServerCatalogRepository) -> ServerCatalogState { try! repo.load() }
    static func tryLoadDrafts(_ repo: MultiLinkDraftRepository) -> [MultiLinkDraft] { try! repo.load() }
}
