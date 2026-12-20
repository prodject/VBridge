import Foundation
import WireGuardKit

/// Established WireGuard parser validates configuration structure and keys;
/// transport endpoints/passwords are validated before any profile is committed.
enum ClientSubscriptionValidation {
    static func validate(_ profile: VPNProfile) throws {
        guard let endpoint = URLComponents(string: "//" + profile.peerAddr),
              let host = endpoint.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
              !host.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              (1...100).contains(profile.nValue), endpoint.user == nil, endpoint.password == nil,
              endpoint.path.isEmpty, endpoint.query == nil, endpoint.fragment == nil,
              let port = endpoint.port, (1...65535).contains(port) else { throw ClientSubscriptionFailure.invalid }
        if profile.transportMode == .srtp {
            let tunnel = try TunnelConfiguration(fromWgQuickConfig: profile.wgQuickConfig)
            guard tunnel.peers.count == 1, !tunnel.interface.addresses.isEmpty else { throw ClientSubscriptionFailure.invalid }
        } else if profile.transportMode == .csqtt {
            guard !profile.csqttPassword.isEmpty else { throw ClientSubscriptionFailure.invalid }
        } else { throw ClientSubscriptionFailure.invalid }
    }
}
