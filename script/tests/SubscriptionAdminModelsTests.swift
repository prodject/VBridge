import Foundation

@main
struct SubscriptionAdminModelsTests {
    static func main() throws {
        let token = try SubscriptionCapability.makeToken()
        precondition(token.count == 32 && token.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        let row = SubscriptionServerEntry(name: "Phone", provider: "srtp", peer: "host:57000", link: "vbridge://YQ==", turn: "dion:auto", useDION: true)
        precondition(row.identity.hasPrefix("srtp:") && row.identity.count == 17)
        var same = row
        same.peer = "other:57000"
        same.id = row.identity
        precondition(row.conflicts(with: same))
        var csqtt = row
        csqtt.provider = "csqtt"
        csqtt.id = "csqtt:10.66.67.3:phone"
        var another = csqtt
        another.peer = "another:46000"
        precondition(!csqtt.conflicts(with: another))
        let now = Date(timeIntervalSince1970: 1734300000)
        precondition(MultiLinkDraft.Lifetime.unlimited.expiration(now: now) == nil)
        precondition(MultiLinkDraft.Lifetime.days30.expiration(now: now) == 1736892000000)
        let patch = SubscriptionPatch(name: "Renamed", enabled: ["client": false])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as! [String: Any]
        precondition(json["expiresAt"] is NSNull)
        let oldPayload = "{\"name\":\"Compatible\",\"servers\":[{\"provider\":\"srtp\",\"peer\":\"host:1\",\"link\":\"vbridge://test\",\"future\":{\"keep\":true}}],\"future\":42}"
        let record = RemoteSubscription(token: token, url: "http://host/sub/" + token, revision: "revision", payloadJSON: oldPayload)
        precondition(record.payload?.name == "Compatible")
        precondition(record.payload?.updatedAt == 0)
        precondition(record.payload?.servers.count == 1)
        // Round-trip the envelope without rewriting away future payload fields.
        let decoded = try JSONDecoder().decode(RemoteSubscription.self, from: JSONEncoder().encode(record))
        precondition(decoded.payloadJSON == oldPayload)
        print("Subscription models: tokens, wire identities, expiry, explicit null patches and legacy payload preservation passed")
    }
}
