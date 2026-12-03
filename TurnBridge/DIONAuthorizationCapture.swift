import Foundation

/// Only public DION auth endpoints may supply session material to the bridge.
enum DIONAuthorizationCapture {
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    // The passport is separate from the video client and its browser/WebRTC gate.
    static let signInURL = URL(string: "https://dion.vc/auth/login?referrer=https%3A%2F%2Fdion.vc%2F")!
    static let messageName = "vbridgeDIONAuthorization"

    static func trustedHost(_ host: String) -> Bool {
        ["dion.vc", "api.dion.vc", "api-clients.dion.vc", "auth.dion.vc"].contains(host.lowercased())
    }

    static func authEndpoint(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host, trustedHost(host) else { return false }
        return ["/v2/users/login/web", "/platform/v1/auth/refresh/web",
                "/platform/v1/auth/login/qr-code/hash", "/platform/v2/auth/auth-providers/dion/login/password",
                "/platform/v1/auth/auth-providers/dion/login", "/platform/v1/auth/auth-providers/dion/login/hash",
                "/platform/v2/auth/auth-providers/dion/login",
                "/platform/v2/auth/auth-providers/dion/login/hash", "/platform/v2/auth/login/hash/mobile"].contains(url.path)
    }

    struct Tokens: Equatable {
        let access: String
        let refresh: String?
    }

    struct Candidate: Equatable {
        let access: String
        let refresh: String
        let refreshExpiresAt: Double?
    }

    static func token(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 65_536 &&
            !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func tokens(from body: [String: Any]) -> Tokens? {
        guard let source = body["endpoint"] as? String, let url = URL(string: source), authEndpoint(url),
              let access = body["access_token"] as? String, token(access) else { return nil }
        let refresh = body["refresh_token"] as? String
        if let refresh, !token(refresh) { return nil }
        return Tokens(access: access, refresh: refresh)
    }

    static func candidate(cookies: [HTTPCookie], captured: Tokens?, now: Date = Date()) -> Candidate? {
        let trusted = trustedCookies(cookies, now: now)
        // Login/refresh responses precede the SPA writing vc-access-token.
        // A refresh token may be delivered only in an HttpOnly Set-Cookie.
        let refreshCookie = trusted.first { $0.name == "vc-refresh-token" }
        guard let access = captured?.access ?? trusted.first(where: { $0.name == "vc-access-token" })?.value,
              let refresh = captured?.refresh ?? refreshCookie?.value else { return nil }
        return Candidate(access: access, refresh: refresh,
            refreshExpiresAt: refreshCookie?.value == refresh ? refreshCookie?.expiresDate?.timeIntervalSince1970 : nil)
    }

    static func refreshCookie(_ cookies: [HTTPCookie]) -> HTTPCookie? {
        trustedCookies(cookies).first { $0.name == "vc-refresh-token" }
    }

    private static func trustedCookies(_ cookies: [HTTPCookie], now: Date = Date()) -> [HTTPCookie] {
        cookies.filter {
            trustedHost($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) &&
                ($0.expiresDate.map { $0 > now } ?? true) && token($0.value)
        }.sorted {
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).count <
                $1.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).count
        }
    }

    // Observe successful auth responses without reading passwords, consuming
    // response bodies, changing requests or scanning arbitrary browser storage.
    static let tokenCaptureScript = #"""
    (() => {
      if (window.__vbridgeDIONAuthCapture) return;
      window.__vbridgeDIONAuthCapture = true;
      const hosts = new Set(['dion.vc', 'api.dion.vc', 'api-clients.dion.vc', 'auth.dion.vc']);
      if (!hosts.has(location.hostname)) return;
      // DION also checks platform/maxTouchPoints when detecting iOS/iPadOS.
      // Keep those signals consistent with WKWebView's desktop content mode.
      try { Object.defineProperty(navigator, 'platform', {get: () => 'MacIntel', configurable: true}); } catch (_) {}
      try { Object.defineProperty(navigator, 'maxTouchPoints', {get: () => 0, configurable: true}); } catch (_) {}
      const paths = new Set(['/v2/users/login/web', '/platform/v1/auth/refresh/web',
        '/platform/v1/auth/login/qr-code/hash', '/platform/v2/auth/auth-providers/dion/login/password',
        '/platform/v1/auth/auth-providers/dion/login', '/platform/v1/auth/auth-providers/dion/login/hash',
        '/platform/v2/auth/auth-providers/dion/login',
        '/platform/v2/auth/auth-providers/dion/login/hash', '/platform/v2/auth/login/hash/mobile']);
      function allowed(source) {
        try {
          const u = new URL(source, location.href);
          return u.protocol === 'https:' && !u.username && !u.password &&
            (!u.port || u.port === '443') && hosts.has(u.hostname) && paths.has(u.pathname);
        } catch (_) { return false; }
      }
      function capture(source, body) {
        if (!allowed(source) || !body || typeof body.access_token !== 'string' || !body.access_token) return;
        const result = {endpoint: source, access_token: body.access_token};
        if (typeof body.refresh_token === 'string' && body.refresh_token) result.refresh_token = body.refresh_token;
        try { window.webkit.messageHandlers.vbridgeDIONAuthorization.postMessage(result); } catch (_) {}
      }
      if (typeof window.fetch === 'function') {
        const original = window.fetch;
        window.fetch = function() {
          return original.apply(this, arguments).then(response => {
            if (response.ok && allowed(response.url)) {
              response.clone().json().then(body => capture(response.url, body)).catch(() => {});
            }
            return response;
          });
        };
      }
      if (typeof XMLHttpRequest !== 'undefined') {
        const send = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.send = function() {
          this.addEventListener('load', () => {
            if (this.status < 200 || this.status >= 300 || !allowed(this.responseURL)) return;
            try {
              const body = this.responseType === 'json' ? this.response :
                (!this.responseType || this.responseType === 'text') ? JSON.parse(this.responseText) : null;
              capture(this.responseURL, body);
            } catch (_) {}
          }, {once: true});
          return send.apply(this, arguments);
        };
      }
    })();
    """#
}
