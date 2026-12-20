import Foundation
import WireGuardKitGo

enum ClientSubscriptionBridge {
    static func fetch(url: String, etag: String?) async throws -> ClientSubscriptionResult {
        try Task.checkCancellation()
        let result = try await Task.detached(priority: .utility) {
            struct Request: Encodable { var url: String; var etag: String? }
            struct Response: Decodable {
                var ok: Bool
                var result: ClientSubscriptionResult?
                var code: String?
                var message: String?
            }
            let json = String(decoding: try JSONEncoder().encode(Request(url: url, etag: etag)), as: UTF8.self)
            guard let pointer = json.withCString({ VBridgeWGFetchSubscription($0) }) else {
                throw ClientSubscriptionFailure(code: "network", message: "Unable to load multi-link.")
            }
            defer { VBridgeWGFreeCString(pointer) }
            let response = try JSONDecoder().decode(Response.self, from: Data(String(cString: pointer).utf8))
            guard response.ok, let result = response.result else {
                throw ClientSubscriptionFailure(code: response.code ?? "network", message: response.message ?? "Unable to load multi-link.")
            }
            return result
        }.value
        try Task.checkCancellation()
        return result
    }
}
