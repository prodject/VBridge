import Foundation
import WireGuardKit

/// Compatibility with the ConnectionLink envelope exported by SRTP Management.
enum MacLinkImport {
    static func external(_ value: String) throws -> VPNProfile {
        guard let url = URLComponents(string: value), url.scheme == "vkturnproxy", url.host == "import",
              let encoded = url.queryItems?.first(where: { $0.name == "data" })?.value else { throw failure("Invalid VK TURN Proxy link.") }
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), data.count <= 65536,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["version"] as? Int == 1,
              root["type"] as? String == "connection", let config = root["settings"] as? [String: Any] else {
            throw failure("Unsupported or damaged VK TURN Proxy profile.")
        }
        let name = config["serverName"] as? String ?? "Imported profile"
        let server = config["peerAddress"] as? String ?? ""
        let calls = config["vkLink"] as? String ?? ""
        let count = config["numConnections"] as? Int ?? 30
        if config["useSrtp"] as? Bool == true {
            let privateKey = config["privateKey"] as? String ?? ""
            let publicKey = config["peerPublicKey"] as? String ?? ""
            let address = config["tunnelAddress"] as? String ?? ""
            guard Data(base64Encoded: privateKey)?.count == 32, Data(base64Encoded: publicKey)?.count == 32,
                  !address.isEmpty else { throw failure("The SRTP link is missing its WireGuard keys or address.") }
            let allowed = config["allowedIPs"] as? String ?? "0.0.0.0/0, ::/0"
            let dns = config["dnsServers"] as? String ?? "1.1.1.1"
            let psk = config["presharedKey"] as? String ?? ""
            // Reject line injection before constructing the standard WG configuration.
            guard [privateKey, publicKey, address, allowed, dns, psk].allSatisfy({ !$0.contains("\n") && !$0.contains("\r") }) else {
                throw failure("Invalid multiline field in SRTP link.")
            }
            var wg = "[Interface]\nPrivateKey = \(privateKey)\nAddress = \(address)\nDNS = \(dns)\n\n[Peer]\nPublicKey = \(publicKey)\nAllowedIPs = \(allowed)\nEndpoint = 127.0.0.1:9000\nPersistentKeepalive = 25\n"
            if !psk.isEmpty { wg += "PresharedKey = \(psk)\n" }
            _ = try TunnelConfiguration(fromWgQuickConfig: wg)
            return VPNProfile(name: name, transportMode: .srtp, vkLink: calls, peerAddr: server, nValue: count,
                              wgQuickConfig: wg, useUdp: config["useUDP"] as? Bool ?? false)
        }
        if config["useWrapA"] as? Bool == true {
            return VPNProfile(name: name, transportMode: .wdtt, vkLink: calls, peerAddr: server, nValue: count,
                              useUdp: config["useUDP"] as? Bool ?? false, wdttPassword: config["wrapAPassword"] as? String ?? "")
        }
        throw failure("This connection link does not contain an SRTP or WDTT profile.")
    }
}
