import Foundation
import WireGuardKitGo

enum MultiLinkProbeBridge {
    static func measure(_ targets: [MultiLinkProbeTarget]) async throws -> [MultiLinkProbeSample] {
        try Task.checkCancellation()
        let result = try await Task.detached(priority: .utility) {
            struct Response: Decodable { var samples: [MultiLinkProbeSample] }
            let json = String(decoding: try JSONEncoder().encode(targets), as: UTF8.self)
            guard let pointer = json.withCString({ VBridgeWGProbeServers($0) }) else { return [MultiLinkProbeSample]() }
            defer { VBridgeWGFreeCString(pointer) }
            return try JSONDecoder().decode(Response.self, from: Data(String(cString: pointer).utf8)).samples
        }.value
        try Task.checkCancellation()
        return result
    }
}
