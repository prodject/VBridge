import Foundation
import WireGuardKitGo

/// Native Mac adapter for the same deployment engine used on iOS.
enum MacServerOperations {
    struct Response: Decodable, Sendable {
        var ok: Bool
        var message: String
        var output: String
        var serverConnected: Bool?
        var wdttInstalled: Bool?
        var readyToConnect: Bool?
        var serverVersion: String?
        var dtlsPort: Int?
        var wgPort: Int?
        var mainPassword: String?
        var csqttWebUser: String?
        var csqttWebPassword: String?
    }

    static func run(_ action: String, server: SavedServer) async throws -> Response {
        try await Task.detached(priority: .userInitiated) {
            let settings = server.settings
            let assets = Bundle.main.resourceURL?.appendingPathComponent("DeployAssets")
            let script = assets?.appendingPathComponent(settings.deployKind + "-deploy.sh")
            let ordinaryScript = assets?.appendingPathComponent(settings.deployKind + ".sh")
            let scriptPath = [script, ordinaryScript].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }?.path ?? ""
            let binaryPath = assets?.appendingPathComponent("\(settings.deployKind)-linux-\(settings.serverArch)").path ?? ""
            if ["install", "update_preserve"].contains(action), scriptPath.isEmpty || !FileManager.default.fileExists(atPath: binaryPath) {
                throw failure("The server installer is unavailable in this build. Install a release version of VBridge.")
            }
            let ports: (Int, Int) = switch settings.deployKind {
            case "srtp": (settings.srtpDtlsPort, settings.srtpWgPort)
            case "csqtt": (settings.csqttPeerPort, settings.csqttWebPort)
            default: (settings.wdttDtlsPort, settings.wdttWgPort)
            }
            let request: [String: Any] = ["action": action, "deployKind": settings.deployKind, "host": settings.host,
                "user": settings.user.isEmpty ? "root" : settings.user, "password": settings.password, "port": settings.sshPort,
                "deployScriptPath": scriptPath, "serverBinaryPath": binaryPath, "mainPassword": settings.mainPassword,
                "csqttTunnelPassword": settings.csqttTunnelPassword, "csqttWebUser": settings.csqttWebUser,
                "csqttWebPassword": settings.csqttWebPassword, "adminId": settings.adminId, "botToken": settings.botToken,
                "dtlsPort": ports.0, "wgPort": ports.1, "dns1": settings.dns1, "dns2": settings.dns2,
                "maxPasswords": settings.maxPasswords, "maxWorkersPerAccess": settings.maxWorkersPerAccess,
                "maxHandshakes": settings.maxHandshakes, "handshakeRate": settings.handshakeRate, "maxClientMbps": settings.maxClientMbps,
                "wdttExistingTunEnabled": settings.wdttExistingTunEnabled, "wdttExistingTunName": settings.wdttExistingTunName,
                "stateArchiveBase64": ""]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
            guard let pointer = json.withCString({ VBridgeWGDeployServer($0) }) else { throw failure("The server did not return a response.") }
            defer { VBridgeWGFreeCString(pointer) }
            let response = try JSONDecoder().decode(Response.self, from: Data(String(cString: pointer).utf8))
            guard response.ok else { throw failure(response.message) }
            return response
        }.value
    }
}
