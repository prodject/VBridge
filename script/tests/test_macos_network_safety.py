"""Read-only boundary checks; kernel route tests run with fakes in Go CI."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
GO = ROOT / "wireguard-apple/Sources/WireGuardKitGo"

class MacOSNetworkSafetyTests(unittest.TestCase):
    def test_installer_does_not_edit_network(self):
        source = (ROOT / "packaging/macos-helper/postinstall").read_text()
        for command in ("/sbin/route", "ipconfig", "networksetup", "jot 32"):
            self.assertNotIn(command, source)

    def test_helper_has_no_unowned_route_sweep_or_gateway_repair(self):
        source = (GO / "vbridge_helper_main.go").read_text()
        for operation in ("cleanupStaleVBridgeSplitRoutes", "repairDefaultGatewayIfMissing", '"route", "change"', '"route", "add", "default"'):
            self.assertNotIn(operation, source)
        self.assertIn("netguard.Recover(", source)
        self.assertIn("server.cancelSetup()", source)
        self.assertIn("waitHelperHandshake(ctx, dev", source)

    def test_uninstaller_uses_bundled_cleaner_and_retains_failed_undo(self):
        source = (ROOT / "packaging/macos-helper-uninstaller/postinstall").read_text()
        self.assertIn('"$CLEANER" --cleanup', source)
        self.assertNotIn('"$HELPER" --cleanup', source)
        self.assertNotIn("/sbin/route", source)
        self.assertLess(source.index('if [ "$cleaned" != yes ]'), source.index('/bin/rm -rf "$STATE_DIR"'))
        workflow = (ROOT / ".github/workflows/ios-unsigned-ipa-release.yml").read_text()
        self.assertIn('"$UNINSTALLER_ROOT/Library/Application Support/VBridge Uninstall/network-cleanup"', workflow)

    def test_release_keeps_only_fast_network_checks(self):
        source = (ROOT / ".github/workflows/ios-unsigned-ipa-release.yml").read_text()
        self.assertEqual(source.count("needs: [prepare-version, test-simple-backups]"), 1)
        self.assertIn("needs: [prepare-version, test-simple-backups, build-ios]", source)
        self.assertNotIn("for attempt in {1..60}", source)
        self.assertNotIn("test-csqtt-network", source)
        self.assertIn("test -race ./pkg/netguard", source)
        self.assertIn('test_macos_network_safety.py', source)
        extended = (ROOT / ".github/workflows/csqtt-extended-checks.yml").read_text()
        self.assertIn("  workflow_dispatch:", extended)
        self.assertNotIn("  push:", extended)
        self.assertNotIn("  pull_request:", extended)
        for check in ("sh script/test_csqtt_authorization.sh", "sh script/test_csqtt_link_import.sh", "go test -race ./pkg/netguard ./pkg/csqtt25 ./pkg/proxy", "go build -tags vbridge_helper"):
            self.assertIn(check, extended)

    def test_both_csqtt_relay_transports_have_pre_dial_hooks(self):
        source = (GO / "vbridge_csqtt_relay.go").read_text()
        self.assertIn("proxy.BeforeDialUDP(address)", source)
        self.assertIn("Control: proxy.DialControl", source)
        for filename in ("vk_turn_creds.go", "vk_captcha.go"):
            self.assertIn("Control: proxy.DialControl", (GO / filename).read_text())

if __name__ == "__main__":
    unittest.main()
