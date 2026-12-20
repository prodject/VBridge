import base64
import contextlib
import copy
import http.client
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

COMMON = Path(__file__).resolve().parents[2] / "wireguard-apple/Sources/WireGuardKitGo"


def load(name):
    spec = importlib.util.spec_from_file_location(name, COMMON / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


service = load("vbridge_sub_server")
admin = load("vbridge_sub_admin")
TOKEN = "a" * 32
OTHER = "b" * 32


def payload():
    return {"version": 1, "name": "Phone", "updatedAt": 1,
            "servers": [{"id": "srtp:key", "name": "Device", "provider": "srtp", "peer": "203.0.113.1:57000", "link": "vbridge://YQ==", "turn": "dion:auto", "useDION": True}]}


class SubscriptionHTTPTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.path = Path(self.directory.name) / "subscriptions.json"
        self.store = service.SubscriptionStore(self.path)
        self.store.write({TOKEN: payload()})
        self.http = service.SubscriptionHTTPServer(("127.0.0.1", 0), service.SubscriptionHandler)
        self.http.daemon_threads = True
        self.http.store_path = self.path
        self.thread = threading.Thread(target=self.http.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True)
        self.thread.start()
        self.logs = io.StringIO()
        self.capture = contextlib.redirect_stderr(self.logs)
        self.capture.__enter__()

    def tearDown(self):
        self.http.shutdown()
        self.http.server_close()
        self.thread.join()
        self.capture.__exit__(None, None, None)
        self.directory.cleanup()

    def request(self, path, headers=None, method="GET"):
        connection = http.client.HTTPConnection("127.0.0.1", self.http.server_port, timeout=3)
        connection.request(method, path, headers=headers or {})
        response = connection.getresponse()
        result = response.status, dict(response.getheaders()), response.read()
        connection.close()
        return result

    def test_wire_formats_cache_and_legacy(self):
        status, headers, raw = self.request("/sub/" + TOKEN)
        self.assertEqual(status, 200)
        self.assertEqual(headers["Cache-Control"], "public, max-age=120")
        self.assertIn("application/json", headers["Content-Type"])
        self.assertEqual(json.loads(raw), payload())
        self.assertEqual(self.request("/" + TOKEN + ".json")[2], raw)
        self.assertEqual(self.request("/sub/" + TOKEN + "?format=json")[2], raw)
        encoded = self.request("/sub/" + TOKEN + "?format=base64")
        self.assertIn("text/plain", encoded[1]["Content-Type"])
        self.assertEqual(base64.b64decode(encoded[2]), raw)
        self.assertEqual(self.request("/sub/" + TOKEN, {"If-None-Match": headers["ETag"]})[0], 304)
        self.assertEqual(self.request("/sub/" + TOKEN + "?format=invalid", {"If-None-Match": headers["ETag"]})[0], 400)
        self.assertEqual(self.request("/sub/" + TOKEN, method="HEAD")[2], b"")
        self.assertNotIn(TOKEN, self.logs.getvalue())
        self.assertNotIn("vbridge://", self.logs.getvalue())

    def test_capabilities_are_redacted_from_logs(self):
        self.request("/sub/" + TOKEN, {"User-Agent": "client " + TOKEN})
        self.request("/sub/" + TOKEN + "?format=" + TOKEN)
        short = "legacy12"
        self.store.write({short: payload()})
        self.request("/" + short + ".json", {"User-Agent": short})
        self.assertNotIn(TOKEN, self.logs.getvalue())
        self.assertNotIn(short, self.logs.getvalue())

    def test_bounded_connections_return_retryable_failure(self):
        slots = self.http.slots
        self.http.slots = threading.BoundedSemaphore(0)
        try:
            self.assertEqual(self.request("/health")[0], 503)
        finally:
            self.http.slots = slots
        self.assertEqual(self.request("/health")[0], 200)

    def test_publish_edit_and_revoke_through_both_http_routes(self):
        installation = {"serviceID": "vbridge-sub", "path": self.path, "port": self.http.server_port}
        published = payload()
        published["servers"][0]["id"] = "srtp:new-key"
        request = {"action": "sub.publish", "serviceID": "vbridge-sub", "host": "127.0.0.1", "token": OTHER,
                   "expectedRevision": "absent", "payload": published}
        result = admin.mutate(request, [installation], vars(service))
        canonical = "/sub/" + OTHER
        legacy = "/" + OTHER + ".json"
        self.assertEqual(self.request(canonical)[0], 200)
        self.assertEqual(self.request(canonical)[2], self.request(legacy)[2])
        value = json.loads(self.request(canonical)[2])
        self.assertEqual(value["version"], 1)
        self.assertTrue(value["servers"][0]["useDION"])
        self.assertEqual(value["servers"][0]["turn"], "dion:auto")
        request = dict(request, action="sub.patch", expectedRevision=result["revision"], patch={"name": "Updated", "expiresAt": 1})
        result = admin.mutate(request, [installation], vars(service))
        self.assertEqual(self.request(canonical)[0], 410)
        request = dict(request, action="sub.delete", expectedRevision=result["revision"])
        admin.mutate(request, [installation], vars(service))
        self.assertEqual(self.request(canonical)[0], 404)
        self.assertEqual(self.request(legacy)[0], 404)

    def test_expiry_revocation_filter_and_failure(self):
        value = payload()
        value["servers"].append(dict(value["servers"][0], id="disabled", enabled=False))
        self.store.write({TOKEN: value})
        _, headers, raw = self.request("/sub/" + TOKEN)
        self.assertEqual(len(json.loads(raw)["servers"]), 1)
        value["expiresAt"] = int(time.time() * 1000) - 1
        self.store.write({TOKEN: value})
        self.assertEqual(self.request("/sub/" + TOKEN, {"If-None-Match": headers["ETag"]})[0], 410)
        value["revoked"] = True
        self.store.write({TOKEN: value})
        self.assertEqual(self.request("/sub/" + TOKEN)[0], 404)
        self.assertEqual(self.request("/sub/" + OTHER)[0], 404)
        self.assertEqual(self.request("/health")[2], b'{"ok":true}')
        self.assertEqual(self.request("/subscriptions.json")[0], 404)
        self.assertEqual(self.request("/sub/" + TOKEN, method="POST")[0], 405)
        self.path.write_text("corrupt")
        self.assertEqual(self.request("/sub/" + TOKEN)[0], 503)
        self.assertEqual(self.path.read_text(), "corrupt")


class SubscriptionAdminTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        self.installation = {"serviceID": "vbridge-sub", "root": self.root, "path": self.root / "subscriptions.json", "script": self.root / "server.py", "port": 18080, "active": True, "managed": True}
        self.store = service.SubscriptionStore(self.installation["path"])
        self.library = vars(service)
        self.store.write({TOKEN: payload()})

    def tearDown(self):
        self.directory.cleanup()

    def request(self, action, token=TOKEN, **kwargs):
        value = self.store.load().get(token)
        request = {"action": action, "host": "2001:db8::1", "serviceID": "vbridge-sub", "token": token,
                   "expectedRevision": service.revision(value) if value is not None else "absent"}
        request.update(kwargs)
        return request

    def mutate(self, request, installations=None):
        return admin.mutate(request, installations or [self.installation], self.library)

    def test_patch_preserves_unknown_fields_token_and_urls(self):
        value = payload()
        value["future"] = {"nested": [1, "two"]}
        value["servers"][0]["futureClient"] = True
        self.store.write({TOKEN: value, OTHER: dict(payload(), servers=[dict(payload()["servers"][0], id="other")])})
        result = self.mutate(self.request("sub.patch", patch={"name": "Renamed", "expiresAt": 2000000000000, "enabled": {"srtp:key": False}}))
        updated = self.store.load()[TOKEN]
        self.assertEqual(updated["future"], value["future"])
        self.assertTrue(updated["servers"][0]["futureClient"])
        self.assertFalse(updated["servers"][0]["enabled"])
        self.assertEqual(updated["expiresAt"], 2000000000000)
        self.assertEqual(result["token"], TOKEN)
        self.assertEqual(result["url"], "http://[2001:db8::1]:18080/sub/" + TOKEN)
        self.assertIn(OTHER, self.store.load())
        self.assertTrue(list((self.root / ".vbridge-backups").glob("*.json")))
        self.mutate(self.request("sub.patch", patch={"expiresAt": None}))
        self.assertNotIn("expiresAt", self.store.load()[TOKEN])

    def test_existing_empty_subscription_can_be_managed(self):
        value = dict(payload(), servers=[], expiresAt=0)
        self.store.write({TOKEN: value})
        self.mutate(self.request("sub.patch", patch={"name": "Empty but active"}))
        updated = self.store.load()[TOKEN]
        self.assertEqual(service.public_payload(updated)["servers"], [])
        self.assertNotIn("expiresAt", service.public_payload(updated))
        with self.assertRaises(service.SubscriptionError):
            self.mutate(self.request("sub.publish", token=OTHER, payload=value))

    def test_conflict_and_duplicate_assignments_do_not_write(self):
        original = self.store.path.read_bytes()
        with self.assertRaises(service.SubscriptionError) as error:
            self.mutate(self.request("sub.patch", expectedRevision="outdated", patch={"name": "Bad"}))
        self.assertEqual(error.exception.code, "conflict")
        self.assertEqual(self.store.path.read_bytes(), original)
        with self.assertRaises(service.SubscriptionError) as error:
            self.mutate(self.request("sub.publish", token=OTHER, payload=payload()))
        self.assertEqual(error.exception.code, "client_assigned")
        self.assertEqual(self.store.path.read_bytes(), original)

    def test_legacy_revoke_cannot_resurrect(self):
        self.store.path.unlink()
        legacy = self.root / (TOKEN + ".json")
        legacy.write_text(json.dumps(payload()))
        self.assertIn(TOKEN, self.store.load())
        self.mutate(self.request("sub.delete"))
        self.assertFalse(legacy.exists())
        self.assertTrue(self.store.load()[TOKEN]["revoked"])
        legacy.write_text(json.dumps(payload()))
        self.assertTrue(self.store.load()[TOKEN]["revoked"])
        with self.assertRaises(service.SubscriptionError) as error:
            self.mutate(self.request("sub.publish", payload=payload()))
        self.assertEqual(error.exception.code, "revoked")

    def test_replace_preserves_extensions_and_other_store_assignments(self):
        original = payload()
        original["custom"] = "keep"
        original["servers"][0]["custom"] = "keep client"
        self.store.write({TOKEN: original})
        update = payload()
        update["servers"][0]["peer"] = "new.example:59999"
        self.mutate(self.request("sub.publish", payload=update))
        self.assertEqual(self.store.load()[TOKEN]["custom"], "keep")
        self.assertEqual(self.store.load()[TOKEN]["servers"][0]["custom"], "keep client")
        other_root = self.root / "compatible"
        other_root.mkdir()
        other_store = service.SubscriptionStore(other_root / "subscriptions.json")
        other_store.write({OTHER: payload()})
        installation = dict(self.installation, serviceID="compatible", path=other_store.path, root=other_root)
        with self.assertRaises(service.SubscriptionError) as error:
            self.mutate(self.request("sub.publish", payload=update), [self.installation, installation])
        self.assertEqual(error.exception.code, "client_assigned")

    def test_read_only_listing_and_existing_layout_discovery(self):
        before = self.store.path.read_bytes()
        result = admin.describe([self.installation], "host.example", self.library)
        self.assertEqual(result[0]["subscriptions"][0]["token"], TOKEN)
        self.assertEqual(before, self.store.path.read_bytes())
        script = self.root / "server.py"
        script.write_text('BASE_DIR = ' + repr(str(self.root)) + '\nSTORE = "' + str(self.store.path) + '"\n')
        unit = 'ExecStart=/usr/bin/python3 ' + shlex_quote(str(script)) + ' 18765\n'
        with patch.object(admin, "run", return_value="active\n"):
            installation = admin.configured_installation("letstune-sub", unit)
        self.assertFalse(installation["managed"])
        self.assertEqual(installation["path"], self.store.path)
        self.assertEqual(installation["port"], 18765)

    def test_corrupt_store_never_reset_and_symlink_refused(self):
        self.store.path.write_text("corrupt")
        with self.assertRaises(Exception):
            self.mutate(self.request("sub.publish", payload=payload()))
        self.assertEqual(self.store.path.read_text(), "corrupt")
        self.store.path.unlink()
        destination = self.root / "original"
        destination.write_text("keep")
        self.store.path.symlink_to(destination)
        with self.assertRaises(service.SubscriptionError):
            self.store.write({})
        self.assertEqual(destination.read_text(), "keep")

    def test_install_rollback_and_compatible_service_not_replaced(self):
        with self.assertRaises(service.SubscriptionError) as error:
            admin.install({}, [dict(self.installation, serviceID="letstune-sub", managed=False)], self.library, "code")
        self.assertEqual(error.exception.code, "existing_service")
        script = self.root / "server.py"
        unit = self.root / "unit.service"
        script.write_text("old code")
        unit.write_text("old unit")
        with patch.object(admin, "UNIT", unit), patch.object(admin, "run", return_value=""), patch.object(admin, "health", side_effect=RuntimeError()):
            with self.assertRaises(service.SubscriptionError) as error:
                admin.install({}, [self.installation], self.library, "new code")
        self.assertEqual(error.exception.code, "install_failed")
        self.assertEqual(script.read_text(), "old code")
        self.assertEqual(unit.read_text(), "old unit")

    def test_concurrent_stale_edits_have_one_winner(self):
        first = self.request("sub.patch", patch={"name": "First"})
        second = self.request("sub.patch", patch={"name": "Second"})
        outcomes = []
        def edit(request):
            try:
                self.mutate(request)
                outcomes.append("saved")
            except service.SubscriptionError as error:
                outcomes.append(error.code)
        threads = [threading.Thread(target=edit, args=(value,)) for value in (first, second)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(sorted(outcomes), ["conflict", "saved"])
        self.assertIn(self.store.load()[TOKEN]["name"], ("First", "Second"))

    def test_new_installation_uses_vbridge_resources(self):
        root = self.root / "fresh"
        unit = self.root / "fresh.service"
        commands = []
        with patch.object(admin, "ROOT", root), patch.object(admin, "UNIT", unit), patch.object(admin, "run", side_effect=lambda args: commands.append(args) or ""), patch.object(admin, "health") as health:
            admin.install({"subPort": 18765}, [], self.library, (COMMON / "vbridge_sub_server.py").read_text())
        self.assertIn("Description=VBridge", unit.read_text())
        self.assertIn(" 18765", unit.read_text())
        self.assertIn(["systemctl", "restart", "vbridge-sub"], commands)
        self.assertEqual(service.SubscriptionStore(root / "subscriptions.json").load(), {})
        health.assert_called_once_with(18765)

    def test_failed_fresh_installation_is_repairable_without_losing_store(self):
        root = self.root / "fresh"
        unit = self.root / "fresh.service"
        missing = subprocess.CalledProcessError(1, "systemctl")
        with patch.object(admin, "ROOT", root), patch.object(admin, "UNIT", unit), patch.object(admin, "run", return_value=""), patch.object(admin, "health", side_effect=RuntimeError()):
            with self.assertRaises(service.SubscriptionError):
                admin.install({"subPort": 18765}, [], self.library, (COMMON / "vbridge_sub_server.py").read_text())
        self.assertFalse(unit.exists())
        with patch.object(admin, "ROOT", root), patch.object(admin, "SERVICES", ("vbridge-sub",)), patch.object(admin, "run", side_effect=missing):
            discovered = admin.discover()
        self.assertEqual(len(discovered), 1)
        self.assertTrue(discovered[0]["managed"])
        with patch.object(admin, "UNIT", unit), patch.object(admin, "run", return_value=""), patch.object(admin, "health"):
            admin.install({}, discovered, self.library, (COMMON / "vbridge_sub_server.py").read_text())
        self.assertTrue(unit.exists())
        self.assertEqual(service.SubscriptionStore(root / "subscriptions.json").load(), {})

    def test_failure_after_replace_requires_reconciliation(self):
        request = self.request("sub.patch", patch={"name": "Saved"})
        original_write = service.SubscriptionStore.write
        def write_then_fail(store, values):
            original_write(store, values)
            raise service.SubscriptionError("invalid_store", "readback failed")
        with patch.object(service.SubscriptionStore, "write", write_then_fail):
            with self.assertRaises(service.SubscriptionError) as error:
                self.mutate(request)
        self.assertEqual(error.exception.code, "unknown_outcome")
        self.assertEqual(self.store.load()[TOKEN]["name"], "Saved")

    def test_execute_conflict_and_unknown_outcome(self):
        request = self.request("sub.patch", expectedRevision="stale", patch={"name": "Changed"})
        request["serverCode"] = base64.b64encode((COMMON / "vbridge_sub_server.py").read_bytes()).decode()
        with patch.object(admin, "GLOBAL_LOCK", self.root / "admin.lock"), patch.object(admin, "discover", return_value=[self.installation]):
            response = admin.execute(copy.deepcopy(request))
            self.assertEqual(response["code"], "conflict")
            self.assertEqual(response["commitStatus"], "not_committed")
            with patch.object(admin, "mutate", side_effect=OSError("secret token")):
                response = admin.execute(copy.deepcopy(request))
        self.assertEqual(response["commitStatus"], "unknown")
        self.assertNotIn("secret token", json.dumps(response))


def shlex_quote(value):
    import shlex
    return shlex.quote(value)


if __name__ == "__main__":
    unittest.main()
