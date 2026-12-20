import Foundation
import WireGuardKitGo

enum ServerCatalogBridge {
    private struct Request: Encodable, Sendable {
        let action = "catalog"
        var host: String
        var user: String
        var password: String
        var port: Int
    }

    private struct Response: Decodable {
        var ok: Bool
        var message: String
        var catalog: ServerClientCatalog?
    }

    static func fetch(_ server: SavedServer) async throws -> ServerClientCatalog {
        try Task.checkCancellation()
        let result = try await Task.detached(priority: .userInitiated) {
            let settings = server.settings
            let request = Request(host: settings.host.trimmingCharacters(in: .whitespacesAndNewlines),
                                  user: settings.user, password: settings.password, port: settings.sshPort)
            let data = try JSONEncoder().encode(request)
            let json = String(decoding: data, as: UTF8.self)
            guard let pointer = json.withCString({ VBridgeWGSRTPAdmin($0) }) else {
                throw failure("Server catalog returned no response.")
            }
            defer { VBridgeWGFreeCString(pointer) }
            let response = try JSONDecoder().decode(Response.self, from: Data(String(cString: pointer).utf8))
            guard response.ok, let catalog = response.catalog else { throw failure(response.message) }
            return try catalog.validated()
        }.value
        try Task.checkCancellation()
        return result
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "ServerCatalogBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
