import Foundation

enum CSQTTProfileImport {
    /// All entry points use the same mapping. Save the token before publishing a
    /// profile, so a failed Keychain write cannot leave a broken imported profile.
    static func makeProfile(_ config: CSQTTConfigImport, fallbackName: String, existingCalls: String,
                            saveToken: (String, UUID) throws -> Void) throws -> VPNProfile {
        let calls = config.hashes.isEmpty ? existingCalls : config.hashes
            .map { "https://vk.com/call/join/\($0)" }.joined(separator: ", ")
        var profile = VPNProfile(name: config.profileName ?? fallbackName, transportMode: .csqtt,
                                 vkLink: calls, peerAddr: config.peerAddr, nValue: 18,
                                 csqttPassword: config.password)
        if let token = config.accessToken {
            try saveToken(token, profile.id)
            profile.csqttHasAccessToken = true
        }
        return profile
    }

    static func export(_ profile: VPNProfile, token: String?) throws -> String {
        // Native CSQTT 2.5 encodes VK hashes/tokens only. DION profiles use
        // the explicitly versioned VBridge envelope from SettingsView.
        guard !profile.useDION else { throw CSQTT25Link.unsupported() }
        guard let endpoint = URLComponents(string: "//" + profile.peerAddr),
              let host = endpoint.host, let port = endpoint.port else { throw CSQTT25Link.unsupported() }
        if profile.csqttHasAccessToken, token == nil { throw CSQTT25Link.unsupported() }
        let hashes: [String]
        if token != nil {
            hashes = []
        } else {
            hashes = profile.vkLink.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
                .filter { !$0.isEmpty }.map { value in
                    if let url = URLComponents(string: value), url.host != nil {
                        return url.path.components(separatedBy: "/").last ?? ""
                    }
                    return value
                }
        }
        return try CSQTT25Link.encode(CSQTTConfigImport(host: host, peerPort: port, password: profile.csqttPassword,
                                                       hashes: hashes, accessToken: token, profileName: profile.name))
    }
}
