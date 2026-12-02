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

    def test_uninstaller_retains_failed_undo_and_rejects_old_helper(self):
        source = (ROOT / "packaging/macos-helper-uninstaller/postinstall").read_text()
        self.assertIn('"$CLEANER" --cleanup', source)
        self.assertNotIn('"$HELPER" --cleanup', source)
        self.assertNotIn("/sbin/route", source)
        self.assertLess(source.index('if [ "$cleaned" != yes ]'), source.index('/bin/rm -rf "$STATE_DIR"'))
        self.assertIn('CLEANER="$HELPER"', source)
        self.assertIn("/usr/bin/grep -a -q 'network-state.json'", source)

    def test_release_workflow_has_no_added_network_test_gate(self):
        source = (ROOT / ".github/workflows/ios-unsigned-ipa-release.yml").read_text()
        self.assertEqual(source.count("needs: [prepare-version, test-simple-backups]"), 2)
        self.assertNotIn("test-csqtt-network", source)
        self.assertNotIn("Test owned routes", source)
        self.assertNotIn("test_macos_network_safety.py", source)

    def test_both_csqtt_relay_transports_have_pre_dial_hooks(self):
        source = (GO / "vbridge_csqtt_relay.go").read_text()
        self.assertIn("proxy.BeforeDialUDP(address)", source)
        self.assertIn("Control: proxy.DialControl", source)
        for filename in ("vk_turn_creds.go", "vk_captcha.go"):
            self.assertIn("Control: proxy.DialControl", (GO / filename).read_text())

if __name__ == "__main__":
    unittest.main()
