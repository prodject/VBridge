import Foundation

private var checks = 0
private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    checks += 1
    if try !condition() { throw NSError(domain: "CSQTTAuthTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message]) }
}

private final class MockVKProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                                                               httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main
private struct Tests {
    static func main() async throws {
        // A preferences snapshot is the entire handoff: no App Group or file URL.
        let oldSeed = try JSONDecoder().decode(SeededTURNCredentials.self,
            from: Data(#"{"address":"203.0.113.1:19302","username":"u","password":"p"}"#.utf8))
        try check(oldSeed.relayAddresses == ["203.0.113.1:19302"], "Legacy seeds remain readable")
        let seed = SeededTURNCredentials(address: oldSeed.address, username: "u", password: "p",
            addresses: [oldSeed.address, "203.0.113.2:19302"])
        let preferences = try PropertyListSerialization.data(fromPropertyList: ["seededTURN": seed.providerConfiguration],
            format: .binary, options: 0)
        let restored = try PropertyListSerialization.propertyList(from: preferences, format: nil) as! [String: Any]
        let snapshot = restored["seededTURN"] as! [String: Any]
        try check(snapshot["addresses"] as? [String] == [oldSeed.address, "203.0.113.2:19302"],
            "All relays survive NetworkExtension preferences without App Group")
        let now = Date(timeIntervalSince1970: 1_000_000)
        for (header, expiry, valid) in [("remixsid=example", now.addingTimeInterval(60), true),
                                        ("remixsid=example", now, false),
                                        ("remixsid=example", now.addingTimeInterval(-1), false),
                                        ("", now.addingTimeInterval(60), false),
                                        ("  ", now.addingTimeInterval(60), false),
                                        ("remixsid=a\r\nInjected: bad", now.addingTimeInterval(60), false)] {
            let stored = VKCookieStore.Stored(cookieHeader: header, expiry: expiry, savedAt: now)
            try check(VKCookieStore.isValid(stored, now: now) == valid, "Session validity before opening OAuth")
        }
        let token = "vk1.a+b/c==&%#"
        let call = "https://vk.ru/call/join/abcdefghijklmnop"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockVKProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var requests: [URLRequest] = []
        let success = try JSONSerialization.data(withJSONObject: ["response": ["join_link": call]])
        MockVKProtocol.handler = { request in
            requests.append(request)
            return (200, success)
        }
        let created = try await VKCallsStartAPI.createCall(accessToken: token, session: session)
        try check(created == call && requests.count == 1, "Call creation")
        let request = requests[0]
        try check(request.httpMethod == "POST" && request.url?.absoluteString == "https://api.vk.ru/method/calls.start", "Token excluded from URL")
        let bodyData: Data
        if let data = request.httpBody {
            bodyData = data
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let size = stream.read(&buffer, maxLength: buffer.count)
                guard size > 0 else { break }
                data.append(contentsOf: buffer.prefix(size))
            }
            bodyData = data
        } else { throw VKCallURLCreatorError.invalidResponse }
        let body = String(data: bodyData, encoding: .utf8)!
        try check(body == "v=5.276&access_token=vk1.a%2Bb%2Fc%3D%3D%26%25%23", "Exact token preserved in form body")
        try check(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded" && !request.httpShouldHandleCookies, "No cookie injection")

        requests = []
        MockVKProtocol.handler = { request in
            requests.append(request)
            if request.url?.host == "api.vk.ru" { throw URLError(.cannotConnectToHost) }
            return (200, success)
        }
        _ = try await VKCallsStartAPI.createCall(accessToken: token, session: session)
        try check(requests.map { $0.url!.host! } == ["api.vk.ru", "api.vk.com"], "Only transport errors retry another VK host")

        for code in [5, 27, 28, 15, 6, 14] {
            requests = []
            MockVKProtocol.handler = { request in
                requests.append(request)
                return (200, try JSONSerialization.data(withJSONObject: ["error": ["error_code": code, "error_msg": "secret \(token)"]]))
            }
            do {
                _ = try await VKCallsStartAPI.createCall(accessToken: token, session: session)
                try check(false, "VK error must fail")
            } catch let error as VKCallURLCreatorError {
                try check(error.requiresAuthorization == [5, 27, 28].contains(code), "Distinguish expired auth from permission/rate/captcha errors")
                try check(!error.localizedDescription.contains(token) && !error.localizedDescription.contains("secret"), "No secrets in VK diagnostics")
                try check(requests.count == 1, "VK errors never retry call creation")
            }
        }
        for status in [401, 403, 429, 500, 302] {
            requests = []
            MockVKProtocol.handler = { request in requests.append(request); return (status, success) }
            do {
                _ = try await VKCallsStartAPI.createCall(accessToken: token, session: session)
                try check(false, "HTTP errors must fail")
            } catch let error as VKCallURLCreatorError {
                try check(error.requiresAuthorization == (status == 401) && requests.count == 1, "HTTP errors/redirects cannot become success or fallback")
            }
        }
        for data in [Data("not JSON".utf8), Data("{}".utf8),
                     try JSONSerialization.data(withJSONObject: ["response": ["join_link": "https://evil.example/call/join/abcdefghijklmnop"]]),
                     Data(repeating: 32, count: 512 * 1024 + 1)] {
            MockVKProtocol.handler = { _ in (200, data) }
            do {
                _ = try await VKCallsStartAPI.createCall(accessToken: token, session: session)
                try check(false, "Malformed response must fail")
            } catch VKCallURLCreatorError.invalidResponse { }
        }
        requests = []
        MockVKProtocol.handler = { request in requests.append(request); throw URLError(.cannotConnectToHost) }
        do {
            _ = try await VKCallsStartAPI.createCall(accessToken: token, session: session)
            try check(false, "Network failure must fail")
        } catch VKCallURLCreatorError.network { try check(requests.count == 2, "Network fallback is bounded") }
        requests = []
        MockVKProtocol.handler = { request in requests.append(request); throw URLError(.cancelled) }
        do {
            _ = try await VKCallsStartAPI.createCall(accessToken: token, session: session)
            try check(false, "Cancelled request must fail")
        } catch is CancellationError { try check(requests.count == 1, "Cancel never retries") }

        let callback = URL(string: "https://oauth.vk.ru/blank.html#access_token=vk1.a+b%2Fc%3D%3D%26%25%23&expires_in=0")!
        try check(VKCallsStartAPI.accessToken(from: callback) == token, "OAuth token percent decoding preserves plus")
        for url in ["http://oauth.vk.ru/blank.html#access_token=t", "https://evil.example/blank.html#access_token=t",
                    "https://oauth.vk.ru/other#access_token=t", "https://user@oauth.vk.ru/blank.html#access_token=t",
                    "https://oauth.vk.ru/blank.html#access_token=", "https://oauth.vk.ru/blank.html#access_token=a&access_token=b",
                    "https://oauth.vk.ru/blank.html#access_token=a%0Ab", "https://oauth.vk.ru/blank.html#error=access_denied"] {
            try check(VKCallsStartAPI.accessToken(from: URL(string: url)!) == nil, "Reject invalid OAuth callback")
        }
        try check(VKCallsStartAPI.accessToken(from: URL(string: "https://oauth.vk.com/blank.html#access_token=token")!) == "token", "VK .com callback")

        var profile = VPNProfile(transportMode: .csqtt, vkLink: "https://vk.com/call/join/previousSavedCall", peerAddr: "server:9", csqttPassword: "p")
        let original = profile
        let anonymous = try await CSQTTConnectionPreparation.prepare(profile, loadToken: { _ in
            try check(false, "Hash links must not require Keychain/VK login")
            return nil
        }, createCall: { _ in try check(false, "Hash link must not create account call"); return call })
        try check(anonymous == original, "Hash link works without a saved VK session")
        profile.csqttHasAccessToken = true
        var tokenLoads = 0
        var callRequests = 0
        let prepared = try await CSQTTConnectionPreparation.prepare(profile, loadToken: { id in
            tokenLoads += 1
            try check(id == profile.id, "Load token by imported profile ID")
            return token
        }, createCall: { value in
            callRequests += 1
            try check(value == token, "Use exact link token")
            return call
        })
        try check(tokenLoads == 1 && callRequests == 1 && prepared.vkLink == call, "Token validated before tunnel bootstrap")
        try check(profile.vkLink == original.vkLink && prepared.id == profile.id && prepared.csqttPassword == "p", "Only ephemeral connection calls change")
        for missing in [nil, "", "bad token"] as [String?] {
            do {
                _ = try await CSQTTConnectionPreparation.prepare(profile, loadToken: { _ in missing }, createCall: { _ in
                    try check(false, "Missing token cannot use inherited calls/cached TURN"); return call
                })
                try check(false, "Missing token must require authorization")
            } catch is CSQTTAuthorizationError { }
        }
        for failure in [VKCallURLCreatorError.vkError(5), .http(401), .network, .vkError(15), .invalidResponse] {
            do {
                _ = try await CSQTTConnectionPreparation.prepare(profile, loadToken: { _ in token }, createCall: { _ in throw failure })
                try check(false, "Token error cannot fall back to inherited calls")
            } catch is CSQTTAuthorizationError { try check(failure.requiresAuthorization, "Only auth errors request login") }
              catch { try check(!failure.requiresAuthorization, "Transport/permission errors retain their cause") }
        }
        do {
            _ = try await CSQTTConnectionPreparation.prepare(profile, loadToken: { _ in
                throw NSError(domain: "Keychain failure", code: 1)
            }, createCall: { _ in try check(false, "Keychain failure prevents API access"); return call })
            try check(false, "Keychain failure must abort")
        } catch { try check((error as NSError).domain == "Keychain failure", "Keychain failure is not expired auth") }
        for link in ["https://evil.example/call/join/abcdefghijklmnop", "https://vk.ru/call/join/short", "https://vk.ru/call/join/abcdefghijklmnop/other"] {
            try check(CSQTTConnectionPreparation.callID(from: link) == nil, "Strict VK join link")
        }
        try check(CSQTTConnectionPreparation.callID(from: call) == "abcdefghijklmnop", "Valid VK join link")
        let withMetadata = try await CSQTTConnectionPreparation.prepare(profile, loadToken: { _ in token }, createCall: { _ in
            call + "?access_token=secret#metadata"
        })
        try check(withMetadata.vkLink == call, "API query/fragment cannot leak into tunnel preferences")
        let cancelled = Task { () throws -> VPNProfile in
            try await CSQTTConnectionPreparation.prepare(profile, loadToken: { _ in token }, createCall: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return call // Simulate an API that returns after cancellation.
            })
        }
        do { _ = try await cancelled.value; try check(false, "Late API answer cannot prepare cancelled connection") }
        catch is CancellationError { }
        var dionProfile = profile
        dionProfile.useDION = true
        let dionPrepared = try await CSQTTConnectionPreparation.prepare(dionProfile, loadToken: { _ in
            try check(false, "DION never loads a VK token"); return nil
        }, createCall: { _ in
            try check(false, "DION never creates a VK call"); return call
        })
        try check(dionPrepared.effectiveCallLink == "dion:auto", "DION auto-create reaches bootstrap without a call URL")
        let dionRoundTrip = try JSONDecoder().decode(VPNProfile.self, from: JSONEncoder().encode(dionPrepared))
        try check(dionRoundTrip == dionPrepared, "DION auto-create selection and inactive VK call survive profile persistence")
        dionProfile.useDION = false
        try check(dionProfile.effectiveCallLink == profile.vkLink, "Turning off DION restores the unchanged VK call")
        let legacy = try JSONDecoder().decode(VPNProfile.self, from: Data(#"{"vkLink":"legacy"}"#.utf8))
        try check(!legacy.useDION && legacy.effectiveCallLink == "legacy", "Existing profiles default to VK")
        let accountSeed = SeededTURNCredentials(address: "192.0.2.1:3478", username: "u", password: "p", addresses: ["192.0.2.1:3478", "192.0.2.2:3478"], quotaKey: "call-quota", refreshAfter: 2_000_000_000)
        let accountSeedRoundTrip = try JSONDecoder().decode(SeededTURNCredentials.self, from: JSONEncoder().encode(accountSeed))
        try check(accountSeedRoundTrip == accountSeed, "Helper Codable handoff retains authenticated TURN seed metadata")
        try check(accountSeed.providerConfiguration["quota_key"] as? String == "call-quota" && accountSeed.providerConfiguration["refresh_after"] as? Double == 2_000_000_000, "Extension preference handoff retains account quota and deadline")
        let legacySeed = try JSONDecoder().decode(SeededTURNCredentials.self, from: Data(#"{"address":"192.0.2.1:3478","username":"u","password":"p"}"#.utf8))
        try check(legacySeed.quotaKey == nil && legacySeed.refreshAfter == nil, "Legacy anonymous seeds remain readable")
        var accountProfile = legacy
        accountProfile.vkLink = "https://vk.ru/call/join/abcdefghijklmnop?source=test abcdefghijklmnop,https://vk.com/call/join/qrstuvwxyz012345#fragment"
        try check(accountProfile.vkAccountWorkerCapacity == 20, "Account worker capacity counts unique calls, including duplicate URL/hash forms")
        accountProfile.vkLink += " uvwxyz0123456789 zyxwvutsrqponmlk"
        try check(accountProfile.vkAccountWorkerCapacity == 40, "Four calls allow forty account workers")
        var gate = ConnectionPreparationGate()
        let old = gate.begin()
        try check(gate.contains(old), "Current preparation admitted")
        gate.cancel()
        try check(!gate.contains(old), "Stop invalidates preparation")
        let next = gate.begin()
        try check(!gate.contains(old) && gate.contains(next), "Late old answer cannot start new attempt or replace its errors")
        let pendingStart = TunnelStartRequest()
        try check(!pendingStart.isCancelled, "Preference setup admits a fresh start")
        pendingStart.cancel()
        try check(pendingStart.isCancelled, "Stop cancels the deferred VPN start")
        pendingStart.cancel()
        try check(pendingStart.isCancelled, "Repeated cancellation stays cancelled")
        let replacementStart = TunnelStartRequest()
        try check(!replacementStart.isCancelled && pendingStart.isCancelled, "Replacement does not revive old preference callbacks")
        let cachedSession = ProviderVKSessionStore.Session(authorizationID: "session-a", cookieHeader: "remixsid=test-only", expiry: Date().addingTimeInterval(60))
        try check(cachedSession.isValid(for: "session-a"), "System restart admits the authorized unexpired provider session")
        try check(!cachedSession.isValid(for: "session-b"), "Another authorization cannot reuse a stored provider session")
        try check(!cachedSession.isValid(for: ""), "Logout revokes the provider authorization identifier")
        try check(!cachedSession.isValid(for: "session-a", now: Date().addingTimeInterval(120)), "System restart rejects an expired provider session")
        let invalidSession = ProviderVKSessionStore.Session(authorizationID: "session-a", cookieHeader: "remixsid=test\nInjected: header", expiry: Date().addingTimeInterval(60))
        try check(!invalidSession.isValid(for: "session-a"), "Stored session validation rejects header injection")
        let dionAuthorization = DIONAuthorizationRecord(authorizationID: "owner", accessToken: "access", refreshToken: "refresh", refreshExpiresAt: Date().addingTimeInterval(60).timeIntervalSince1970)
        try check(dionAuthorization.isValid, "DION account tokens accepted")
        let dionAuthRoundTrip = try JSONDecoder().decode(DIONAuthorizationRecord.self, from: JSONEncoder().encode(dionAuthorization))
        try check(dionAuthRoundTrip == dionAuthorization, "DION refresh state survives secure handoff")
        let invalidDIONAuthorization = DIONAuthorizationRecord(authorizationID: "owner", accessToken: "access\nInjected: header", refreshToken: "refresh", refreshExpiresAt: nil)
        try check(!invalidDIONAuthorization.isWellFormed, "DION authorization rejects header injection")
        let expiredDIONAuthorization = DIONAuthorizationRecord(authorizationID: "owner", accessToken: "access", refreshToken: "refresh", refreshExpiresAt: 1)
        try check(!expiredDIONAuthorization.isValid && expiredDIONAuthorization.isWellFormed, "Stale initial copy identifies the newer provider-owned authorization without being valid for refresh")
        print("CSQTT VK authorization: \(checks) checks passed")
    }
}
