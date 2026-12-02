import Foundation
import CryptoKit
import Darwin

/// CSQTT 2.5 uses a public, fixed key: this format provides compatibility,
/// not secrecy from anyone holding a link. Never log the payload or plaintext.
enum CSQTT25Link {
    private static let scheme = "csqtt://"
    private static let key = SymmetricKey(data: Data(SHA256.hash(data: Data("csqtt-chiper-key".utf8))))

    static func decode(_ raw: String) -> CSQTTConfigImport? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 65_536, text.lowercased().hasPrefix(scheme) else { return nil }
        let parts = text.dropFirst(scheme.count).split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let body = parts.first, let decodedBody = String(body).removingPercentEncoding else { return nil }
        var base64 = decodedBody.filter { !$0.isWhitespace }
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let blob = Data(base64Encoded: base64),
              let box = try? AES.GCM.SealedBox(combined: blob),
              let data = try? AES.GCM.open(box, using: key),
              let plain = String(data: data, encoding: .utf8), plain.hasPrefix("connect?") else { return nil }
        var fields: [String: String] = [:]
        for item in plain.dropFirst("connect?".count).split(separator: "&", omittingEmptySubsequences: false) {
            guard let equal = item.firstIndex(of: "="),
                  let value = String(item[item.index(after: equal)...]).removingPercentEncoding else { return nil }
            let name = String(item[..<equal])
            guard fields[name] == nil else { return nil }
            // '+' separates hashes; it must never become a space in a password/token.
            fields[name] = value
        }
        guard fields["v"] == "2", let rawHost = fields["host"],
              let host = validHost(rawHost), let portText = fields["peer"],
              !portText.isEmpty, portText.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(portText), (1...65535).contains(port),
              let rawPassword = fields["password"] else { return nil }
        let password = rawPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty, password.utf8.count <= 128,
              !password.contains("|"), !hasControls(password) else { return nil }
        let hashesText = fields["hashes"] ?? ""
        let hashes = hashesText.isEmpty ? [] : hashesText.components(separatedBy: "+")
        guard hashes.count <= 6, hashesText.utf8.count <= 1024,
              Set(hashes).count == hashes.count,
              hashes.allSatisfy({ hash in
                  hash.utf8.count >= 16 && !hasControls(hash) && !hash.contains(where: \.isWhitespace) &&
                  hash.rangeOfCharacter(from: CharacterSet(charactersIn: "|/?#&,")) == nil
              }) else { return nil }
        let token = (fields["token"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.utf8.count <= 4096, !hasControls(token), !token.contains(where: \.isWhitespace),
              token.isEmpty || hashes.isEmpty else { return nil }
        let name = parts.count == 2 ? cleanName(String(parts[1]), percentEncoded: true) : nil
        return CSQTTConfigImport(host: host, peerPort: port, password: password, hashes: hashes,
                                 accessToken: token.isEmpty ? nil : token, profileName: name)
    }

    static func encode(_ config: CSQTTConfigImport) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func escape(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed)! }
        var plain = "connect?v=2&host=\(escape(config.host))&peer=\(config.peerPort)&password=\(escape(config.password))"
        if !config.hashes.isEmpty {
            plain += "&hashes=" + config.hashes.map(escape).joined(separator: "+")
        } else if let token = config.accessToken, !token.isEmpty {
            plain += "&token=" + escape(token)
        }
        let data = Data(plain.utf8)
        let nonce = try AES.GCM.Nonce(data: Data(HMAC<SHA256>.authenticationCode(for: data, using: key).prefix(12)))
        let box = try AES.GCM.seal(data, using: key, nonce: nonce)
        guard let combined = box.combined else { throw unsupported() }
        var link = scheme + combined.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard decode(link) != nil else { throw unsupported() }
        if let name = config.profileName, let cleaned = cleanName(name) { link += "#" + escape(cleaned) }
        return link
    }

    private static func validHost(_ raw: String) -> String? {
        var host = raw
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, host.utf8.count <= 253 else { return nil }
        if host.contains(":") {
            var address = in6_addr()
            return host.withCString { inet_pton(AF_INET6, $0, &address) } == 1 ? host : nil
        }
        let labels = host.hasSuffix(".") ? host.dropLast().split(separator: ".", omittingEmptySubsequences: false)
            : host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }) else { return nil }
        return host
    }

    private static func hasControls(_ value: String) -> Bool {
        value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func cleanName(_ raw: String, percentEncoded: Bool = false) -> String? {
        let decoded = percentEncoded ? (raw.removingPercentEncoding ?? raw) : raw
        let scalars = decoded.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: return false
            case .format: return $0.value == 0x200D
            default: return true
            }
        }
        let name = String(String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        return name.isEmpty ? nil : name
    }

    static func unsupported() -> ConfigParseError {
        .invalidCSQTTLink("Unsupported or damaged configuration.")
    }
}
