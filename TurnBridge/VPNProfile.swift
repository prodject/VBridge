import Foundation

struct SeededTURNCredentials: Codable, Equatable {
    let address: String
    let username: String
    let password: String
    var addresses: [String]? = nil
    var quotaKey: String? = nil
    var refreshAfter: Double? = nil

    enum CodingKeys: String, CodingKey {
        case address, username, password, addresses
        case quotaKey = "quota_key"
        case refreshAfter = "refresh_after"
    }

    var relayAddresses: [String] {
        var seen = Set<String>()
        return ([address] + (addresses ?? [])).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var providerConfiguration: [String: Any] {
        var result: [String: Any] = [
            "address": address,
            "username": username,
            "password": password,
            "addresses": relayAddresses
        ]
        if let quotaKey { result["quota_key"] = quotaKey }
        if let refreshAfter { result["refresh_after"] = refreshAfter }
        return result
    }
}

enum VPNDNSMode: String, Codable, CaseIterable, Identifiable {
    case server
    case cloudflare
    case google
    case quad9
    case adguard
    case adguardFamily
    case cleanBrowsingFamily
    case cleanBrowsingSecurity
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .server: return "Server / Profile"
        case .cloudflare: return "Cloudflare"
        case .google: return "Google"
        case .quad9: return "Quad9"
        case .adguard: return "AdGuard"
        case .adguardFamily: return "AdGuard Family"
        case .cleanBrowsingFamily: return "CleanBrowsing Family"
        case .cleanBrowsingSecurity: return "CleanBrowsing Security"
        case .custom: return "Custom"
        }
    }

    var isSmartDNS: Bool {
        switch self {
        case .adguardFamily, .cleanBrowsingFamily, .cleanBrowsingSecurity:
            return true
        default:
            return false
        }
    }
}

enum VPNTransportMode: String, Codable, CaseIterable, Identifiable {
    case wg
    case srtpCommunity
    case wdtt
    case csqtt
    case srtp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wg:
            return "WG"
        case .srtpCommunity:
            return "SRTP-Community"
        case .wdtt:
            return "WDTT"
        case .csqtt:
            return "CSQTT"
        case .srtp:
            return "SRTP"
        }
    }
}

struct VPNProfile: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var transportMode: VPNTransportMode
    var vkLink: String
    var useDION: Bool
    var subId: String? = nil
    var subEntryId: String? = nil

    var effectiveCallLink: String { useDION ? "dion:auto" : vkLink }

    var vkAccountWorkerCapacity: Int {
        if transportMode == .csqtt && csqttHasAccessToken { return 10 }
        let parts = vkLink.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        let hashes = parts.filter { !$0.isEmpty }.map { value -> String in
            let tail = value.range(of: "/call/join/").map { String(value[$0.upperBound...]) } ?? value
            return String(tail.prefix { $0 != "?" && $0 != "#" }).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return max(Set(hashes.filter { !$0.isEmpty }).count, 1) * 10
    }
    var peerAddr: String
    var listenAddr: String
    var nValue: Int
    var credsGroupSize: Int
    var wgQuickConfig: String
    var turnHost: String
    var turnPort: String
    var useUdp: Bool
    var wrapKeyHex: String
    var wdttPassword: String
    var wdttClientKey: String
    var wdttServerKey: String
    var wdttFingerprint: String
    var wdttClientIDMode: String
    var wdttUseVKCallsPreflight: Bool
    var wdttTunnelMTU: Int?
    var dnsMode: VPNDNSMode
    var dnsPrimary: String
    var dnsSecondary: String
    var csqttHasAccessToken: Bool
    var csqttPassword: String
    var csqttWebPort: Int?
    var csqttClientTag: String
    var csqttDeviceID: String
    var csqttExtraThreads: Int
    var csqttUseMasking: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case transportMode
        case vkLink
        case useDION
        case subId, subEntryId
        case peerAddr
        case listenAddr
        case nValue
        case credsGroupSize
        case wgQuickConfig
        case turnHost
        case turnPort
        case useUdp
        case wrapKeyHex
        case wdttPassword
        case wdttClientKey
        case wdttServerKey
        case wdttFingerprint
        case wdttClientIDMode
        case wdttUseVKCallsPreflight
        case wdttTunnelMTU
        case dnsMode
        case dnsPrimary
        case dnsSecondary
        case csqttHasAccessToken
        case csqttPassword
        case csqttWebPort
        case csqttClientTag
        case csqttDeviceID
        case csqttExtraThreads
        case csqttUseMasking
    }

    init(
        id: UUID = UUID(),
        name: String = "",
        transportMode: VPNTransportMode = .wg,
        vkLink: String = "",
        useDION: Bool = false,
        peerAddr: String = "",
        listenAddr: String = "127.0.0.1:9000",
        nValue: Int = 30,
        credsGroupSize: Int = 12,
        wgQuickConfig: String = "",
        turnHost: String = "",
        turnPort: String = "",
        useUdp: Bool = false,
        wrapKeyHex: String = "",
        wdttPassword: String = "",
        wdttClientKey: String = "",
        wdttServerKey: String = "",
        wdttFingerprint: String = "auto",
        wdttClientIDMode: String = "default",
        wdttUseVKCallsPreflight: Bool = true,
        wdttTunnelMTU: Int? = nil,
        dnsMode: VPNDNSMode = .server,
        dnsPrimary: String = "",
        dnsSecondary: String = "",
        csqttPassword: String = "",
        csqttWebPort: Int? = nil,
        csqttClientTag: String = "",
        csqttDeviceID: String = "",
        csqttExtraThreads: Int = 0,
        csqttUseMasking: Bool = true
    ) {
        self.id = id
        self.name = name
        self.transportMode = transportMode
        self.vkLink = vkLink
        self.useDION = useDION
        self.peerAddr = peerAddr
        self.listenAddr = listenAddr
        self.nValue = nValue
        self.credsGroupSize = credsGroupSize
        self.wgQuickConfig = wgQuickConfig
        self.turnHost = turnHost
        self.turnPort = turnPort
        self.useUdp = useUdp
        self.wrapKeyHex = wrapKeyHex
        self.wdttPassword = wdttPassword
        self.wdttClientKey = wdttClientKey
        self.wdttServerKey = wdttServerKey
        self.wdttFingerprint = wdttFingerprint
        self.wdttClientIDMode = wdttClientIDMode
        self.wdttUseVKCallsPreflight = wdttUseVKCallsPreflight
        self.wdttTunnelMTU = wdttTunnelMTU
        self.dnsMode = dnsMode
        self.dnsPrimary = dnsPrimary
        self.dnsSecondary = dnsSecondary
        self.csqttHasAccessToken = false
        self.csqttPassword = csqttPassword
        self.csqttWebPort = csqttWebPort
        self.csqttClientTag = csqttClientTag
        self.csqttDeviceID = csqttDeviceID
        self.csqttExtraThreads = max(csqttExtraThreads, 0)
        self.csqttUseMasking = csqttUseMasking
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        transportMode = try container.decodeIfPresent(VPNTransportMode.self, forKey: .transportMode) ?? .wg
        vkLink = try container.decodeIfPresent(String.self, forKey: .vkLink) ?? ""
        useDION = try container.decodeIfPresent(Bool.self, forKey: .useDION) ?? false
        subId = try container.decodeIfPresent(String.self, forKey: .subId)
        subEntryId = try container.decodeIfPresent(String.self, forKey: .subEntryId)
        peerAddr = try container.decodeIfPresent(String.self, forKey: .peerAddr) ?? ""
        listenAddr = try container.decodeIfPresent(String.self, forKey: .listenAddr) ?? "127.0.0.1:9000"
        nValue = try container.decodeIfPresent(Int.self, forKey: .nValue) ?? 30
        credsGroupSize = max(try container.decodeIfPresent(Int.self, forKey: .credsGroupSize) ?? 12, 1)
        wgQuickConfig = try container.decodeIfPresent(String.self, forKey: .wgQuickConfig) ?? ""
        turnHost = try container.decodeIfPresent(String.self, forKey: .turnHost) ?? ""
        turnPort = try container.decodeIfPresent(String.self, forKey: .turnPort) ?? ""
        useUdp = try container.decodeIfPresent(Bool.self, forKey: .useUdp) ?? false
        wrapKeyHex = try container.decodeIfPresent(String.self, forKey: .wrapKeyHex) ?? ""
        wdttPassword = try container.decodeIfPresent(String.self, forKey: .wdttPassword) ?? ""
        wdttClientKey = try container.decodeIfPresent(String.self, forKey: .wdttClientKey) ?? ""
        wdttServerKey = try container.decodeIfPresent(String.self, forKey: .wdttServerKey) ?? ""
        wdttFingerprint = try container.decodeIfPresent(String.self, forKey: .wdttFingerprint) ?? "auto"
        wdttClientIDMode = try container.decodeIfPresent(String.self, forKey: .wdttClientIDMode) ?? "default"
        wdttUseVKCallsPreflight = try container.decodeIfPresent(Bool.self, forKey: .wdttUseVKCallsPreflight) ?? true
        wdttTunnelMTU = try container.decodeIfPresent(Int.self, forKey: .wdttTunnelMTU)
        dnsMode = try container.decodeIfPresent(VPNDNSMode.self, forKey: .dnsMode) ?? .server
        dnsPrimary = try container.decodeIfPresent(String.self, forKey: .dnsPrimary) ?? ""
        dnsSecondary = try container.decodeIfPresent(String.self, forKey: .dnsSecondary) ?? ""
        csqttHasAccessToken = try container.decodeIfPresent(Bool.self, forKey: .csqttHasAccessToken) ?? false
        csqttPassword = try container.decodeIfPresent(String.self, forKey: .csqttPassword) ?? ""
        csqttWebPort = try container.decodeIfPresent(Int.self, forKey: .csqttWebPort)
        csqttClientTag = try container.decodeIfPresent(String.self, forKey: .csqttClientTag) ?? ""
        csqttDeviceID = try container.decodeIfPresent(String.self, forKey: .csqttDeviceID) ?? ""
        csqttExtraThreads = max(try container.decodeIfPresent(Int.self, forKey: .csqttExtraThreads) ?? 0, 0)
        csqttUseMasking = try container.decodeIfPresent(Bool.self, forKey: .csqttUseMasking) ?? true
    }
}
