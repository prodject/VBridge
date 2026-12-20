import Foundation

/// Shared native-link mapping used by direct imports and subscriptions.
enum ProfileImportMapping {
    static func turn(_ config: TurnConfigImport, fallbackName: String, id: UUID = UUID()) -> VPNProfile {
        let mode: VPNTransportMode = config.mode?.lowercased() == "csqtt"
            ? .csqtt : (VPNTransportMode(rawValue: config.mode ?? "") ?? .wg)
        return VPNProfile(
            id: id,
            name: config.name ?? fallbackName,
            transportMode: mode,
            vkLink: config.turn,
            useDION: config.useDION ?? false,
            peerAddr: config.peer,
            listenAddr: config.listen,
            nValue: config.n > 0 ? config.n : 30,
            credsGroupSize: max(config.credsGroupSize ?? config.streamsPerCred ?? 12, 1),
            wgQuickConfig: config.wg,
            turnHost: config.turnHost ?? "",
            turnPort: config.turnPort ?? "",
            useUdp: config.udp ?? false,
            wrapKeyHex: config.wrapKeyHex ?? "",
            wdttPassword: config.wdttPassword ?? "",
            wdttClientKey: config.wdttClientKey ?? "",
            wdttServerKey: config.wdttServerKey ?? "",
            wdttFingerprint: config.wdttFingerprint ?? "auto",
            wdttClientIDMode: config.wdttClientIDMode ?? "default",
            wdttUseVKCallsPreflight: config.wdttUseVKCallsPreflight ?? true,
            wdttTunnelMTU: config.wdttTunnelMTU,
            dnsMode: VPNDNSMode(rawValue: config.dnsMode ?? "") ?? .server,
            dnsPrimary: config.dnsPrimary ?? "",
            dnsSecondary: config.dnsSecondary ?? "",
            csqttPassword: config.csqttPassword ?? "",
            csqttWebPort: config.csqttWebPort,
            csqttClientTag: config.csqttClientTag ?? "",
            csqttDeviceID: config.csqttDeviceID ?? "",
            csqttExtraThreads: max(config.csqttExtraThreads ?? 0, 0),
            csqttUseMasking: config.csqttUseMasking ?? true
        )
    }

}
