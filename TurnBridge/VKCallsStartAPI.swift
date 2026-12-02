import Foundation

enum VKCallURLCreatorError: LocalizedError {
    case invalidResponse
    case vkError(Int)
    case http(Int)
    case network

    var requiresAuthorization: Bool {
        switch self {
        case .vkError(5), .vkError(27), .vkError(28): return true
        case .http(401): return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "VK returned an unexpected response."
        case .vkError(let code): return "VK rejected call creation (error \(code))."
        case .http(let code): return "VK call creation failed (HTTP \(code))."
        case .network: return "Unable to reach VK. Check your connection and try again."
        }
    }
}

private final class VKNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum VKCallsStartAPI {
    static let clientID = "6287487"
    static let apiVersion = "5.276"
    static let redirectHost = "oauth.vk.ru"
    static let redirectPath = "/blank.html"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: VKNoRedirectDelegate(), delegateQueue: nil)
    }()

    static var authorizeURL: URL? {
        URL(string: "https://oauth.vk.ru/authorize?client_id=\(clientID)&scope=calls&response_type=token")
    }

    static func isCallback(_ url: URL) -> Bool {
        url.scheme == "https" && [redirectHost, "oauth.vk.com"].contains(url.host ?? "") &&
        url.path == redirectPath && url.user == nil && url.password == nil && url.port == nil
    }

    static func accessToken(from url: URL) -> String? {
        guard isCallback(url), let fragment = url.fragment else { return nil }
        var token: String?
        for part in fragment.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2, pair[0] == "access_token" {
                guard token == nil, let value = String(pair[1]).removingPercentEncoding,
                      validToken(value) else { return nil }
                token = value
            }
        }
        return token
    }

    static func validToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.count <= 4096 && !token.contains(where: \.isWhitespace) &&
        !token.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func createCall(accessToken: String) async throws -> String {
        try await createCall(accessToken: accessToken, session: session)
    }

    /// A token is sent only in a POST body to VK, never in a URL or diagnostics.
    /// A VK answer ends the attempt; only a transport failure tries the other host.
    static func createCall(accessToken: String, session: URLSession) async throws -> String {
        guard validToken(accessToken) else { throw VKCallURLCreatorError.vkError(5) }
        for host in ["api.vk.ru", "api.vk.com"] {
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: "https://\(host)/method/calls.start")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.httpShouldHandleCookies = false
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            let escaped = accessToken.addingPercentEncoding(withAllowedCharacters: allowed)!
            request.httpBody = Data("v=\(apiVersion)&access_token=\(escaped)".utf8)
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                continue
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw VKCallURLCreatorError.invalidResponse }
            guard http.statusCode == 200 else { throw VKCallURLCreatorError.http(http.statusCode) }
            guard data.count <= 512 * 1024,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw VKCallURLCreatorError.invalidResponse
            }
            if let error = object["error"] as? [String: Any] {
                // VK's message may echo request values. Keep only the numeric code.
                throw VKCallURLCreatorError.vkError(error["error_code"] as? Int ?? -1)
            }
            guard let result = object["response"] as? [String: Any],
                  let link = result["join_link"] as? String,
                  let cleanLink = CSQTTConnectionPreparation.canonicalCallLink(link) else {
                throw VKCallURLCreatorError.invalidResponse
            }
            return cleanLink
        }
        throw VKCallURLCreatorError.network
    }
}
