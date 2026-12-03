import Foundation

private var checks = 0
private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    checks += 1
    if try !condition() { throw NSError(domain: "CSQTTImportTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message]) }
}
struct Vector: Decodable {
    let name: String
    let link: String
    let valid: Bool
    let host: String?
    let port: Int?
    let password: String?
    let hashes: [String]?
    let token: String?
}
let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
for vector in vectors {
    let result = CSQTT25Link.decode(vector.link)
    try check((result != nil) == vector.valid, "Go vector validity: \(vector.name)")
    if let result {
        try check(result.host == vector.host && result.peerPort == vector.port && result.password == vector.password,
                  "Go fields: \(vector.name)")
        try check(result.hashes == (vector.hashes ?? []) && result.accessToken == vector.token, "Go credentials: \(vector.name)")
        try check(try CSQTT25Link.encode(result) == vector.link, "Go/Swift identical encoding: \(vector.name)")
        let tapped = URL(string: vector.link)!.absoluteString
        try check(try ConfigParser.parseCSQTT(from: tapped).password == vector.password, "Tapped URL: \(vector.name)")
        try check(try ConfigParser.parseCSQTT(from: " \n" + vector.link + "\n ").host == vector.host, "Clipboard/file whitespace")
        var b64 = String(vector.link.dropFirst(8)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        try check(CSQTT25Link.decode("CSQTT://" + b64)?.password == vector.password, "Standard padded base64")
        try check(CSQTT25Link.decode("csqtt://" + b64.replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "=", with: "%3D")) != nil,
                  "URL-escaped payload")
        let named = vector.link + "#%F0%9F%87%A9%F0%9F%87%AA%20Server%0A%202.5%E2%80%AE"
        try check(CSQTT25Link.decode(named)?.profileName == "🇩🇪 Server 2.5", "Safe fragment name")
        try check(CSQTT25Link.decode(URL(string: named)!.absoluteString)?.host == vector.host, "Tapped named URL")
        var corrupted = Data(base64Encoded: b64)!
        corrupted[corrupted.count - 1] ^= 1
        try check(CSQTT25Link.decode("csqtt://" + corrupted.base64EncodedString()) == nil, "Authentication rejects tampering")
    } else {
        do {
            _ = try ConfigParser.parseCSQTT(from: vector.link)
            try check(false, "Parser accepted \(vector.name)")
        } catch let error as ConfigParseError {
            try check(error.localizedDescription == "Failed to parse CSQTT link: Unsupported or damaged configuration.", "Generic unsupported error")
        }
    }
}
try check(CSQTT25Link.decode("csqtt://" + String(repeating: "a", count: 70_000)) == nil, "Input bound")
let hashConfig = try ConfigParser.parseCSQTT(from: vectors.first { $0.name == "hashes" }!.link)
let tokenConfig = try ConfigParser.parseCSQTT(from: vectors.first { $0.name == "token" }!.link)
let ipv6Config = try ConfigParser.parseCSQTT(from: vectors.first { $0.name == "ipv6" }!.link)
let noCallsConfig = try ConfigParser.parseCSQTT(from: vectors.first { $0.name == "no_calls" }!.link)
let savedCalls = "https://vk.com/call/join/PreviouslySavedCall"
var storedTokens: [UUID: String] = [:]
func saveToken(_ token: String, _ id: UUID) { storedTokens[id] = token }
let hashesProfile = try CSQTTProfileImport.makeProfile(hashConfig, fallbackName: "Client", existingCalls: savedCalls, saveToken: saveToken)
try check(hashesProfile.transportMode == .csqtt && hashesProfile.csqttPassword == hashConfig.password, "Profile transport/password")
try check(hashesProfile.vkLink == hashConfig.hashes.map { "https://vk.com/call/join/\($0)" }.joined(separator: ", "), "Hashes replace inherited calls")
try check(storedTokens.isEmpty && !hashesProfile.csqttHasAccessToken, "No Keychain write for hash link")
let tokenProfile = try CSQTTProfileImport.makeProfile(tokenConfig, fallbackName: "Client", existingCalls: savedCalls, saveToken: saveToken)
try check(storedTokens[tokenProfile.id] == tokenConfig.accessToken && tokenProfile.csqttHasAccessToken, "Token saved for profile ID")
try check(tokenProfile.vkLink == savedCalls, "Token link preserves selected calls")
let persisted = try JSONEncoder().encode(tokenProfile)
try check(!String(data: persisted, encoding: .utf8)!.contains(tokenConfig.accessToken!), "Token excluded from persisted profile JSON")
try check(try JSONDecoder().decode(VPNProfile.self, from: persisted) == tokenProfile, "Profile persistence round trip")
try check(try JSONDecoder().decode(VPNProfile.self, from: Data("{}".utf8)).csqttHasAccessToken == false, "Existing profile decoding")
let ipv6Profile = try CSQTTProfileImport.makeProfile(ipv6Config, fallbackName: "IPv6", existingCalls: "", saveToken: saveToken)
try check(ipv6Profile.peerAddr == "[2001:db8::1]:65535" && ipv6Profile.listenAddr == "127.0.0.1:9000", "IPv6 endpoint/local default")
let inherited = try CSQTTProfileImport.makeProfile(noCallsConfig, fallbackName: "Fallback", existingCalls: savedCalls, saveToken: saveToken)
try check(inherited.vkLink == savedCalls && inherited.name == "Fallback", "No-hash link inherits calls and fallback name")
do {
    _ = try CSQTTProfileImport.makeProfile(tokenConfig, fallbackName: "Client", existingCalls: "") { _, _ in
        throw NSError(domain: "Keychain failure", code: 1)
    }
    try check(false, "Keychain failure must abort profile construction")
} catch { try check((error as NSError).domain == "Keychain failure", "Keychain error propagated") }
let exportedToken = try CSQTTProfileImport.export(tokenProfile, token: storedTokens[tokenProfile.id])
try check(try ConfigParser.parseCSQTT(from: exportedToken).accessToken == tokenConfig.accessToken, "Native export retains token")
let exportedHashes = try CSQTTProfileImport.export(hashesProfile, token: nil)
try check(try ConfigParser.parseCSQTT(from: exportedHashes).hashes == hashConfig.hashes, "Native export retains hashes")
try check(try ConfigParser.parseCSQTT(from: CSQTTProfileImport.export(ipv6Profile, token: nil)).peerAddr == ipv6Profile.peerAddr, "IPv6 export round trip")
do {
    _ = try CSQTTProfileImport.export(tokenProfile, token: nil)
    try check(false, "Missing Keychain token must fail export")
} catch is ConfigParseError { }
var dionProfile = hashesProfile
dionProfile.useDION = true
let dionWrapper: [String: Any] = ["mode": "csqtt", "csqttVersion": 25, "useDION": true, "turn": dionProfile.vkLink, "peer": dionProfile.peerAddr, "listen": dionProfile.listenAddr, "n": dionProfile.nValue, "wg": "", "csqttPassword": dionProfile.csqttPassword]
let dionTransfer = "vbridge://" + (try JSONSerialization.data(withJSONObject: dionWrapper)).base64EncodedString()
let dionImport = try ConfigParser.parse(from: dionTransfer)
try check(dionImport.useDION == true && dionImport.csqttPassword == dionProfile.csqttPassword, "Versioned DION CSQTT transfer retains provider and password")
var dionNativeExportRejected = false
do { _ = try CSQTTProfileImport.export(dionProfile, token: nil) } catch { dionNativeExportRejected = true }
try check(dionNativeExportRejected, "Native VK-only format cannot silently discard DION selection")
let oldWrapper: [String: Any] = ["mode": "csqtt", "turn": "hash", "peer": "host:9", "listen": "127.0.0.1:9000", "n": 18, "wg": ""]
let oldLink = "vbridge://" + (try JSONSerialization.data(withJSONObject: oldWrapper)).base64EncodedString()
do {
    _ = try ConfigParser.parse(from: oldLink)
    try check(false, "Old CSQTT wrapper unsupported")
} catch is ConfigParseError { }

let percentNameConfig = CSQTTConfigImport(host: "example.com", peerPort: 9, password: "p", hashes: [], accessToken: nil, profileName: "100%20 VPN")
try check(try ConfigParser.parseCSQTT(from: CSQTT25Link.encode(percentNameConfig)).profileName == "100%20 VPN", "Literal percent name preserved on export")
print("CSQTT 2.5 import: \(checks) checks passed (\(vectors.count) Go vectors)")
