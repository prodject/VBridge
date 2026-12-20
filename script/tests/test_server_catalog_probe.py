import importlib.util
import io
import json
from pathlib import Path
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[2] / "wireguard-apple/Sources/WireGuardKitGo/vbridge_server_catalog_probe.py"
spec = importlib.util.spec_from_file_location("catalog_probe", SOURCE)
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


class ServerCatalogProbeTests(unittest.TestCase):
    def test_ports_from_systemd_and_ipv6_socket(self):
        with patch.object(probe, "run", return_value='ExecStart={ path=/server ; argv[]=/server -listen [::]:58765 ; }'):
            self.assertEqual(probe.service_port("vbridge-srtp", "vbridge-srtp"), 58765)
        def run(args):
            if args[0] == "ss":
                return 'UNCONN 0 0 [::]:59876 [::]:* users:(("vbridge-srtp",pid=1,fd=2))'
            raise OSError()
        with patch.object(probe, "run", side_effect=run), patch("builtins.open", side_effect=FileNotFoundError):
            self.assertEqual(probe.service_port("vbridge-srtp", "vbridge-srtp"), 59876)

    def test_independent_protocols_and_real_config(self):
        config = {"peer_port": 48123, "web_port": 48124, "web_user": "owner", "web_password": "secret"}
        with patch.object(probe.os, "access", return_value=False), patch("builtins.open", return_value=io.StringIO(json.dumps(config))):
            result = probe.discover()
        self.assertIn("error", result["srtp"])
        self.assertEqual(result["csqtt"]["peerPort"], 48123)
        self.assertEqual(result["csqtt"]["webPort"], 48124)
        self.assertEqual(result["csqtt"]["webUser"], "owner")

    def test_partial_failure_does_not_hide_srtp(self):
        with patch.object(probe.os, "access", return_value=True), patch.object(probe, "service_port", return_value=59999), patch.object(probe, "run", return_value='{"ok":true,"clients":[]}'), patch("builtins.open", side_effect=FileNotFoundError):
            result = probe.discover()
        self.assertEqual(result["srtp"]["clients"], [])
        self.assertEqual(result["srtp"]["peerPort"], 59999)
        self.assertIn("error", result["csqtt"])

    def test_failures_do_not_echo_secret_output(self):
        with patch.object(probe.os, "access", return_value=True), patch.object(probe, "service_port", return_value=0), patch.object(probe, "run", side_effect=RuntimeError("private-key")), patch("builtins.open", side_effect=RuntimeError("web-password")):
            result = probe.discover()
        self.assertIn("error", result["srtp"])
        self.assertIn("error", result["csqtt"])
        self.assertNotIn("private-key", json.dumps(result))
        self.assertNotIn("web-password", json.dumps(result))


if __name__ == "__main__":
    unittest.main()
