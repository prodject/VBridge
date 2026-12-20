import Foundation
import WireGuardKitGo

struct SubscriptionAdminRequest: Encodable, Sendable {
    var action: String
    var host = ""
    var user = ""
    var password = ""
    var port = 22
    var serviceID: String?
    var token: String?
    var expectedRevision: String?
    var subPort: Int?
    var payload: SubscriptionAdminPayload?
    var patch: SubscriptionPatch?
}


enum SubscriptionAdminBridge {
    static func call(_ request: SubscriptionAdminRequest, server: SavedServer) async throws -> SubscriptionAdminResponse {
        // Mutations are never retried automatically, including after cancellation.
        // On unknown outcomes, list the server catalog to reconcile its state.
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            var request = request
            request.host = server.settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
            request.user = server.settings.user
            request.password = server.settings.password
            request.port = server.settings.sshPort
            let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            guard let pointer = json.withCString({ VBridgeWGSRTPAdmin($0) }) else {
                throw SubscriptionAdminFailure(message: "No server response. Reload subscriptions before retrying.", commitStatus: "unknown")
            }
            defer { VBridgeWGFreeCString(pointer) }
            struct Envelope: Decodable {
                var ok: Bool
                var message: String
                var subscriptionAdmin: SubscriptionAdminResponse?
            }
            let response = try JSONDecoder().decode(Envelope.self, from: Data(String(cString: pointer).utf8))
            guard let result = response.subscriptionAdmin else {
                throw SubscriptionAdminFailure(message: response.message)
            }
            guard result.ok else {
                throw SubscriptionAdminFailure(message: result.message, commitStatus: result.commitStatus ?? "unknown", code: result.code)
            }
            return result
        }.value
    }
}
