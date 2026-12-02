"""Read-only credential boundary checks; protocol behavior is tested in Go."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
GO = ROOT / "wireguard-apple/Sources/WireGuardKitGo"


class VKAuthBoundaryTests(unittest.TestCase):
    def test_cookie_is_not_persisted_in_provider_preferences(self):
        source = (ROOT / "TurnBridge/TunnelBackend.swift").read_text()
        preferences = source.split("var providerConfiguration:", 1)[1].split("final class", 1)[0]
        self.assertIn('"useVKCookieAuth": useVKCookieAuth', preferences)
        self.assertNotIn('"vkCookieHeader"', preferences)
        self.assertNotIn('"vkCookieExpiry"', preferences)
        self.assertIn('options = ["vkCookieHeader": stored.cookieHeader', source)
        self.assertIn("session.startVPNTunnel(options: options)", source)

    def test_extension_requires_valid_session_and_expiry(self):
        source = (ROOT / "network-extension/PacketTunnelProvider.swift").read_text()
        self.assertIn('options?["vkCookieHeader"] as? String', source)
        self.assertIn('options?["vkCookieExpiry"] as? NSNumber', source)
        self.assertIn('stage: "vk_session_required"', source)
        self.assertNotIn('providerConfiguration["vkCookieHeader"]', source)
        self.assertIn('ProviderVKSessionStore.load(authorizationID: authorizationID)', source)
        self.assertIn('options?["vkCookieHeader"] == nil, options?["vkCookieExpiry"] == nil', source)
        self.assertIn('session.isValid(for: authorizationID)', (ROOT / "network-extension/ProviderVKSessionStore.swift").read_text())

    def test_account_mode_does_not_consume_anonymous_cache(self):
        source = (ROOT / "TurnBridge/ContentView.swift").read_text()
        self.assertIn("if !useAccount, let cached = CredCache.loadValidCred()", source)
        proxy = (GO / "pkg/proxy/proxy.go").read_text()
        self.assertIn("cfg.CredCacheMode = VKCredentialCacheMode()", proxy)
        self.assertIn("cfg.SeededTURN = nil", proxy)

    def test_vk_session_validation_uses_runtime_transport(self):
        settings = (ROOT / "TurnBridge/GlobalSettingsView.swift").read_text()
        self.assertIn("VBridgeWGValidateVKSession", settings)
        bridge = (GO / "vbridge_bridge.go").read_text()
        self.assertIn("proxy.ValidateVKCookieSession", bridge)
        cookie = (GO / "pkg/proxy/creds_cookie.go").read_text()
        self.assertIn("client := newFreshSessionClient()", cookie)
        self.assertIn("client.SetFollowRedirect(false)", cookie)
        self.assertIn('req.URL.Hostname() == "login.vk.ru" || req.URL.Hostname() == "api.vk.ru"', cookie)


if __name__ == "__main__":
    unittest.main()
