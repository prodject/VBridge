import Foundation

/// The complete Deploy workspace for one VPS. Stored only in the catalog vault.
struct ServerDeploymentSettings: Codable, Equatable, Sendable {
    var deployKind: String = "wdtt-plus"
    var host: String = ""
    var user: String = "root"
    var password: String = ""
    var sshPort: Int = 22
    var dns1: String = "1.1.1.1"
    var dns2: String = "1.0.0.1"
    var mainPassword: String = ""
    var csqttTunnelPassword: String = ""
    var csqttWebUser: String = "admin"
    var csqttWebPassword: String = ""
    var adminId: String = ""
    var botToken: String = ""
    var manualPorts: Bool = false
    var dtlsPort: Int = 56000
    var wgPort: Int = 56001
    var wdttManualPorts: Bool = false
    var wdttDtlsPort: Int = 56000
    var wdttWgPort: Int = 56001
    var csqttManualPorts: Bool = false
    var csqttPeerPort: Int = 46000
    var csqttWebPort: Int = 46002
    var srtpManualPorts: Bool = false
    var srtpDtlsPort: Int = 57000
    var srtpWgPort: Int = 57001
    var serverArch: String = "amd64"
    var maxPasswords: Int = 50
    var maxWorkersPerAccess: Int = 0
    var maxHandshakes: Int = 32
    var handshakeRate: Int = 24
    var maxClientMbps: Int = 0
    var wdttExistingTunEnabled: Bool = false
    var wdttExistingTunName: String = ""

    init() { }

    init(legacy defaults: UserDefaults) {
        if defaults.object(forKey: "deploy.kind") != nil { deployKind = defaults.string(forKey: "deploy.kind") ?? deployKind }
        if defaults.object(forKey: "deploy.host") != nil { host = defaults.string(forKey: "deploy.host") ?? host }
        if defaults.object(forKey: "deploy.user") != nil { user = defaults.string(forKey: "deploy.user") ?? user }
        if defaults.object(forKey: "deploy.password") != nil { password = defaults.string(forKey: "deploy.password") ?? password }
        if defaults.object(forKey: "deploy.sshPort") != nil { sshPort = defaults.integer(forKey: "deploy.sshPort") }
        if defaults.object(forKey: "deploy.dns1") != nil { dns1 = defaults.string(forKey: "deploy.dns1") ?? dns1 }
        if defaults.object(forKey: "deploy.dns2") != nil { dns2 = defaults.string(forKey: "deploy.dns2") ?? dns2 }
        if defaults.object(forKey: "deploy.mainPassword") != nil { mainPassword = defaults.string(forKey: "deploy.mainPassword") ?? mainPassword }
        if defaults.object(forKey: "deploy.csqttTunnelPassword") != nil { csqttTunnelPassword = defaults.string(forKey: "deploy.csqttTunnelPassword") ?? csqttTunnelPassword }
        if defaults.object(forKey: "deploy.csqttWebUser") != nil { csqttWebUser = defaults.string(forKey: "deploy.csqttWebUser") ?? csqttWebUser }
        if defaults.object(forKey: "deploy.csqttWebPassword") != nil { csqttWebPassword = defaults.string(forKey: "deploy.csqttWebPassword") ?? csqttWebPassword }
        if defaults.object(forKey: "deploy.adminId") != nil { adminId = defaults.string(forKey: "deploy.adminId") ?? adminId }
        if defaults.object(forKey: "deploy.botToken") != nil { botToken = defaults.string(forKey: "deploy.botToken") ?? botToken }
        if defaults.object(forKey: "deploy.manualPorts") != nil { manualPorts = defaults.bool(forKey: "deploy.manualPorts") }
        if defaults.object(forKey: "deploy.dtlsPort") != nil { dtlsPort = defaults.integer(forKey: "deploy.dtlsPort") }
        if defaults.object(forKey: "deploy.wgPort") != nil { wgPort = defaults.integer(forKey: "deploy.wgPort") }
        if defaults.object(forKey: "deploy.wdttManualPorts") != nil { wdttManualPorts = defaults.bool(forKey: "deploy.wdttManualPorts") }
        if defaults.object(forKey: "deploy.wdttDtlsPort") != nil { wdttDtlsPort = defaults.integer(forKey: "deploy.wdttDtlsPort") }
        if defaults.object(forKey: "deploy.wdttWgPort") != nil { wdttWgPort = defaults.integer(forKey: "deploy.wdttWgPort") }
        if defaults.object(forKey: "deploy.csqttManualPorts") != nil { csqttManualPorts = defaults.bool(forKey: "deploy.csqttManualPorts") }
        if defaults.object(forKey: "deploy.csqttPeerPort") != nil { csqttPeerPort = defaults.integer(forKey: "deploy.csqttPeerPort") }
        if defaults.object(forKey: "deploy.csqttWebPort") != nil { csqttWebPort = defaults.integer(forKey: "deploy.csqttWebPort") }
        if defaults.object(forKey: "deploy.srtpManualPorts") != nil { srtpManualPorts = defaults.bool(forKey: "deploy.srtpManualPorts") }
        if defaults.object(forKey: "deploy.srtpDtlsPort") != nil { srtpDtlsPort = defaults.integer(forKey: "deploy.srtpDtlsPort") }
        if defaults.object(forKey: "deploy.srtpWgPort") != nil { srtpWgPort = defaults.integer(forKey: "deploy.srtpWgPort") }
        if defaults.object(forKey: "deploy.serverArch") != nil { serverArch = defaults.string(forKey: "deploy.serverArch") ?? serverArch }
        if defaults.object(forKey: "deploy.maxPasswords") != nil { maxPasswords = defaults.integer(forKey: "deploy.maxPasswords") }
        if defaults.object(forKey: "deploy.maxWorkersPerAccess") != nil { maxWorkersPerAccess = defaults.integer(forKey: "deploy.maxWorkersPerAccess") }
        if defaults.object(forKey: "deploy.maxHandshakes") != nil { maxHandshakes = defaults.integer(forKey: "deploy.maxHandshakes") }
        if defaults.object(forKey: "deploy.handshakeRate") != nil { handshakeRate = defaults.integer(forKey: "deploy.handshakeRate") }
        if defaults.object(forKey: "deploy.maxClientMbps") != nil { maxClientMbps = defaults.integer(forKey: "deploy.maxClientMbps") }
        if defaults.object(forKey: "deploy.wdttExistingTunEnabled") != nil { wdttExistingTunEnabled = defaults.bool(forKey: "deploy.wdttExistingTunEnabled") }
        if defaults.object(forKey: "deploy.wdttExistingTunName") != nil { wdttExistingTunName = defaults.string(forKey: "deploy.wdttExistingTunName") ?? wdttExistingTunName }
        // Older imports populated only the visible port fields.
        let prefix: String
        switch deployKind {
        case "csqtt": prefix = "csqtt"
        case "srtp": prefix = "srtp"
        default: prefix = "wdtt"
        }
        if defaults.object(forKey: "deploy." + prefix + "ManualPorts") == nil {
            switch prefix {
            case "csqtt": csqttManualPorts = manualPorts
            case "srtp": srtpManualPorts = manualPorts
            default: wdttManualPorts = manualPorts
            }
        }
        switch prefix {
        case "csqtt":
            if defaults.object(forKey: "deploy.csqttPeerPort") == nil, defaults.object(forKey: "deploy.dtlsPort") != nil { csqttPeerPort = dtlsPort }
            if defaults.object(forKey: "deploy.csqttWebPort") == nil, defaults.object(forKey: "deploy.wgPort") != nil { csqttWebPort = wgPort }
        case "srtp":
            if defaults.object(forKey: "deploy.srtpDtlsPort") == nil, defaults.object(forKey: "deploy.dtlsPort") != nil { srtpDtlsPort = dtlsPort }
            if defaults.object(forKey: "deploy.srtpWgPort") == nil, defaults.object(forKey: "deploy.wgPort") != nil { srtpWgPort = wgPort }
        default:
            if defaults.object(forKey: "deploy.wdttDtlsPort") == nil, defaults.object(forKey: "deploy.dtlsPort") != nil { wdttDtlsPort = dtlsPort }
            if defaults.object(forKey: "deploy.wdttWgPort") == nil, defaults.object(forKey: "deploy.wgPort") != nil { wdttWgPort = wgPort }
        }
    }

    static let legacyKeys = [
        "deploy.kind",
        "deploy.host",
        "deploy.user",
        "deploy.password",
        "deploy.sshPort",
        "deploy.dns1",
        "deploy.dns2",
        "deploy.mainPassword",
        "deploy.csqttTunnelPassword",
        "deploy.csqttWebUser",
        "deploy.csqttWebPassword",
        "deploy.adminId",
        "deploy.botToken",
        "deploy.manualPorts",
        "deploy.dtlsPort",
        "deploy.wgPort",
        "deploy.wdttManualPorts",
        "deploy.wdttDtlsPort",
        "deploy.wdttWgPort",
        "deploy.csqttManualPorts",
        "deploy.csqttPeerPort",
        "deploy.csqttWebPort",
        "deploy.srtpManualPorts",
        "deploy.srtpDtlsPort",
        "deploy.srtpWgPort",
        "deploy.serverArch",
        "deploy.maxPasswords",
        "deploy.maxWorkersPerAccess",
        "deploy.maxHandshakes",
        "deploy.handshakeRate",
        "deploy.maxClientMbps",
        "deploy.wdttExistingTunEnabled",
        "deploy.wdttExistingTunName",
    ]
}

struct SavedServer: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var settings: ServerDeploymentSettings
    var displayName: String { name.isEmpty ? (settings.host.isEmpty ? "Server" : settings.host) : name }
}

struct ServerCatalogState: Codable, Equatable {
    var version = 1
    var legacyImported = false
    var selectedID: UUID?
    var servers: [SavedServer] = []
}

protocol ServerCatalogVault {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// Save the secure copy before deleting any old preference. A failed migration
/// leaves the original workspace intact and can be retried on the next load.
struct ServerCatalogRepository {
    let vault: any ServerCatalogVault
    var defaults: UserDefaults = .standard

    func load() throws -> ServerCatalogState {
        var state = try vault.read().map { try JSONDecoder().decode(ServerCatalogState.self, from: $0) } ?? ServerCatalogState()
        guard state.version == 1 else {
            throw NSError(domain: "ServerCatalog", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported server catalog version."])
        }
        if !state.legacyImported {
            let settings = ServerDeploymentSettings(legacy: defaults)
            if ServerDeploymentSettings.legacyKeys.contains(where: { defaults.object(forKey: $0) != nil }) {
                let server = SavedServer(name: settings.host, settings: settings)
                state.servers.append(server)
                state.selectedID = server.id
            }
            state.legacyImported = true
            try save(state)
        }
        // Retry cleanup if a previous process stopped after the secure save.
        for key in ServerDeploymentSettings.legacyKeys { defaults.removeObject(forKey: key) }
        return state
    }

    func save(_ state: ServerCatalogState) throws {
        try vault.write(JSONEncoder().encode(state))
    }
}
