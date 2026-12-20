"""VBridge subscription administration. Executed transiently over SSH, never HTTP."""
import ast
import base64
import copy
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import socket
import subprocess
import sys
import time
import urllib.request

# Existing installations are managed in place; compatibility names never appear
# in the product UI or in newly installed resources.
SERVICES = ("vbridge-sub", "letstune-sub")
ROOT = Path("/opt/vbridge-sub")
UNIT = Path("/etc/systemd/system/vbridge-sub.service")
GLOBAL_LOCK = Path("/run/lock/vbridge-sub-admin.lock")


def run(args):
    return subprocess.run(args, capture_output=True, text=True, timeout=20, check=True).stdout


def configured_installation(service, unit):
    lines = unit.replace("\\\n", " ").splitlines()
    commands = [line.partition("=")[2].strip() for line in lines if line.startswith("ExecStart=") and line.partition("=")[2].strip()]
    if not commands:
        raise ValueError("unit")
    args = shlex.split(commands[-1])
    index = next(i for i, value in enumerate(args) if value.endswith(".py"))
    script = Path(args[index])
    code = script.read_text(encoding="utf-8")
    literals = {}
    for node in ast.parse(code).body:
        if isinstance(node, ast.Assign) and isinstance(node.value, ast.Constant):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    literals[target.id] = node.value.value
    root = Path(literals.get("BASE_DIR", ""))
    if not root.is_absolute():
        raise ValueError("root")
    path = Path(literals["STORE"]) if isinstance(literals.get("STORE"), str) else root / "subscriptions.json"
    if path.parent != root or path.is_symlink() or root.is_symlink():
        raise ValueError("store")
    remaining = args[index + 1:]
    if len(remaining) > 1:
        raise ValueError("port")
    port = int(remaining[0]) if remaining else 18080
    if port < 1 or port > 65535:
        raise ValueError("port")
    try:
        active = run(["systemctl", "is-active", service]).strip() == "active"
    except subprocess.CalledProcessError:
        active = False
    return {"serviceID": service, "root": root, "path": path, "script": script, "port": port,
            "active": active, "managed": service == "vbridge-sub" and "VBridge subscription HTTP service." in code}


def discover():
    installations = []
    for service in SERVICES:
        try:
            unit = run(["systemctl", "cat", service])
        except subprocess.CalledProcessError:
            # Never create a replacement service over an orphaned compatible store.
            root = ROOT if service == "vbridge-sub" else Path("/opt") / service
            marker = root / ".vbridge-sub-layout"
            if service == "vbridge-sub" and marker.exists():
                configuration = json.loads(marker.read_text())
                port = configuration.get("port")
                if type(port) is not int or not 1 <= port <= 65535:
                    raise ValueError("Invalid subscription installation marker")
                installations.append({"serviceID": service, "root": root, "path": root / "subscriptions.json", "script": root / "server.py", "port": port, "active": False, "managed": True})
                continue
            if root.exists() and (list(root.glob("*.json")) or (root / "server.py").exists()):
                raise ValueError("An existing subscription directory has no readable service unit")
            continue
        installations.append(configured_installation(service, unit))
    return installations


def api_url(host, port, token):
    host = host.strip("[]")
    if ":" in host:
        host = "[" + host + "]"
    return "http://%s:%d/sub/%s" % (host, port, token)


def describe(installations, host, library):
    result = []
    for installation in installations:
        store = library["SubscriptionStore"](installation["path"])
        values = store.load()
        subscriptions = []
        for token, value in values.items():
            if not library["TOKEN"].fullmatch(token) or value.get("revoked"):
                continue
            subscriptions.append({"token": token, "url": api_url(host, installation["port"], token),
                                  "revision": library["revision"](value), "payloadJSON": library["encoded"](value).decode()})
        result.append({"serviceID": installation["serviceID"], "managed": installation["managed"],
                       "active": installation["active"], "port": installation["port"], "subscriptions": subscriptions})
    return result


def health(port):
    # Never use proxy environment variables for a VPS-local readiness check.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    last_error = None
    for _ in range(10):
        try:
            with opener.open("http://127.0.0.1:%d/health" % port, timeout=2) as response:
                if response.status == 200 and json.loads(response.read(1024)).get("ok") is True:
                    return
        except Exception as error:
            last_error = error
        time.sleep(0.2)
    raise RuntimeError("Subscription service health check failed") from last_error


def install(request, installations, library, code):
    Error = library["SubscriptionError"]
    existing = next((item for item in installations if item["serviceID"] == "vbridge-sub"), None)
    if installations and existing is None:
        raise Error("existing_service", "A compatible subscription service already exists; manage it in place")
    if existing is not None and not existing["managed"]:
        raise Error("existing_service", "The existing subscription service cannot be replaced automatically")
    port = existing["port"] if existing else request.get("subPort", 18080)
    if type(port) is not int or not 1 <= port <= 65535:
        raise Error("invalid_port", "Invalid subscription service port")
    root = existing["root"] if existing else ROOT
    script = existing["script"] if existing else root / "server.py"
    if root.is_symlink() or script.is_symlink() or UNIT.is_symlink():
        raise Error("invalid_store", "Symbolic service paths are not supported")
    if existing is None:
        # Reserve-check before creating files; systemd startup remains the final
        # authority if another process acquires the port in the meantime.
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            try:
                listener.bind(("0.0.0.0", port))
            except OSError:
                raise Error("port_in_use", "Subscription TCP port is already in use")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    store = library["SubscriptionStore"](root / "subscriptions.json")
    values = store.load()  # Invalid data must never be replaced with an empty store.
    store.backup(values)
    library["atomic_write"](root / ".vbridge-sub-layout", json.dumps({"version": 1, "port": port}).encode())
    previous_code = script.read_bytes() if script.exists() else None
    previous_code_mode = script.stat().st_mode & 0o777 if script.exists() else None
    previous_unit = UNIT.read_bytes() if UNIT.exists() else None
    previous_unit_mode = UNIT.stat().st_mode & 0o777 if UNIT.exists() else None
    unit = ("[Unit]\nDescription=VBridge subscription API\nAfter=network.target\n\n[Service]\n"
            "ExecStart=/usr/bin/python3 /opt/vbridge-sub/server.py %d\nRestart=on-failure\nRestartSec=3\n"
            "UMask=0077\nNoNewPrivileges=true\nPrivateTmp=true\nProtectSystem=strict\nReadOnlyPaths=/opt/vbridge-sub\n"
            "Environment=PYTHONUNBUFFERED=1\n\n[Install]\nWantedBy=multi-user.target\n") % port
    try:
        deployed_code = code.replace('BASE_DIR = "/opt/vbridge-sub"', "BASE_DIR = " + repr(str(root)), 1)
        library["atomic_write"](script, deployed_code.encode())
        if previous_code_mode is not None:
            script.chmod(previous_code_mode)
        if not store.path.exists():
            store.write(values)
        if previous_unit is None:
            library["atomic_write"](UNIT, unit.encode())
        run(["systemctl", "daemon-reload"])
        run(["systemctl", "enable", "vbridge-sub"])
        run(["systemctl", "restart", "vbridge-sub"])
        run(["systemctl", "is-active", "--quiet", "vbridge-sub"])
        health(port)
        run(["systemctl", "is-active", "--quiet", "vbridge-sub"])
    except Exception:
        # Leave subscription data and backups intact; roll back code and unit.
        if previous_code is not None:
            library["atomic_write"](script, previous_code)
            script.chmod(previous_code_mode)
        elif script.exists():
            script.unlink()
        if previous_unit is not None:
            library["atomic_write"](UNIT, previous_unit)
            UNIT.chmod(previous_unit_mode)
        elif UNIT.exists():
            UNIT.unlink()
        try:
            run(["systemctl", "daemon-reload"])
            if existing and existing["active"]:
                run(["systemctl", "restart", "vbridge-sub"])
            else:
                run(["systemctl", "stop", "vbridge-sub"])
                if existing is None:
                    run(["systemctl", "disable", "vbridge-sub"])
        except Exception:
            pass
        raise Error("install_failed", "Subscription service installation failed; previous files were restored")


def mutate(request, installations, library):
    Error = library["SubscriptionError"]
    installation = next((item for item in installations if item["serviceID"] == request.get("serviceID")), None)
    if installation is None:
        raise Error("service_not_found", "Select an existing subscription service")
    token = request.get("token", "")
    if not isinstance(token, str) or not library["TOKEN"].fullmatch(token):
        raise Error("invalid_token", "Invalid subscription token")
    store = library["SubscriptionStore"](installation["path"])
    with store.locked():
        values = store.load()
        original = values.get(token)
        expected = request.get("expectedRevision")
        actual = library["revision"](original) if original is not None else "absent"
        if not isinstance(expected, str) or actual != expected:
            raise Error("conflict", "Subscription changed; reload it before saving")
        action = request["action"]
        if original is not None and original.get("revoked"):
            raise Error("revoked", "This subscription token has been revoked")
        if action != "sub.publish" and original is None:
            raise Error("not_found", "Subscription no longer exists")
        if original is None and not re.fullmatch(r"[a-f0-9]{32}", token):
            raise Error("invalid_token", "New subscription tokens must contain 128 random bits")
        updated = copy.deepcopy(original or {})
        if action == "sub.delete":
            updated["revoked"] = True  # A tombstone prevents legacy-file resurrection.
            # Older compatible handlers check expiry before revocation.
            updated.pop("expiresAt", None)
        elif action == "sub.patch":
            patch = request.get("patch", {})
            if not isinstance(patch, dict) or set(patch) - {"name", "expiresAt", "enabled"}:
                raise Error("invalid_payload", "Unsupported subscription edit")
            for key in ("name", "expiresAt"):
                if key in patch:
                    if patch[key] is None:
                        updated.pop(key, None)
                    else:
                        updated[key] = patch[key]
            flags = patch.get("enabled", {})
            if not isinstance(flags, dict) or any(type(value) is not bool for value in flags.values()):
                raise Error("invalid_payload", "Invalid client selection")
            available = {library["entry_id"](row) for row in updated.get("servers", [])}
            if set(flags) - available:
                raise Error("conflict", "Client list changed; reload before saving")
            for row in updated.get("servers", []):
                if library["entry_id"](row) in flags:
                    row["enabled"] = flags[library["entry_id"](row)]
        elif action == "sub.publish":
            payload = request.get("payload")
            library["validate_payload"](payload)
            if original is None and not payload["servers"]:
                raise Error("invalid_payload", "Select at least one client for a new subscription")
            previous_rows = {library["entry_id"](row): row for row in updated.get("servers", [])}
            for key in ("name", "expiresAt"):
                if payload.get(key) is None:
                    updated.pop(key, None)
                else:
                    updated[key] = payload[key]
            updated["servers"] = [dict(previous_rows.get(library["entry_id"](row), {}), **row) for row in payload["servers"]]
        else:
            raise Error("invalid_action", "Unsupported subscription action")
        updated["updatedAt"] = int(time.time() * 1000)
        if action != "sub.delete":
            library["validate_payload"](updated)
            # The global admin lock serializes changes across both stores on
            # this VPS. Other VPS require a separate preflight/shared registry.
            for other in installations:
                other_values = values if other is installation else library["SubscriptionStore"](other["path"]).load()
                own_token = token if other["path"] == installation["path"] else None
                library["ensure_unassigned"](other_values, own_token, updated)
        store.backup(values)
        values[token] = updated
        try:
            store.write(values)
            if action == "sub.delete":
                legacy = store.path.parent / (token + ".json")
                if legacy.exists():
                    legacy.unlink()
            # Re-read after the atomic write. Unknown results must be reconciled
            # by listing again, never by blindly replaying a mutation.
            current = store.load().get(token)
            if current != updated:
                raise ValueError("readback mismatch")
        except Exception as error:
            raise Error("unknown_outcome", "Unable to verify saved subscription; reload before retrying") from error
        return {"token": token, "url": api_url(request["host"], installation["port"], token),
                "revision": library["revision"](updated), "payloadJSON": library["encoded"](updated).decode()}


def execute(request):
    code = base64.b64decode(request.pop("serverCode")).decode()
    library = {"__name__": "vbridge_sub_library"}
    exec(compile(code, "vbridge_sub_server.py", "exec"), library)
    committed = False
    try:
        GLOBAL_LOCK.parent.mkdir(parents=True, exist_ok=True)
        descriptor = os.open(GLOBAL_LOCK, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        with os.fdopen(descriptor, "a+b") as lock:
            if os.fstat(lock.fileno()).st_uid != os.geteuid() or os.fstat(lock.fileno()).st_nlink != 1:
                raise ValueError("unsafe lock")
            os.fchmod(lock.fileno(), 0o600)
            fcntl.flock(lock, fcntl.LOCK_EX)
            installations = discover()
            if request["action"] == "sub.install":
                install(request, installations, library, code)
                return {"ok": True, "message": "Subscription service ready", "commitStatus": "committed", "installations": describe(discover(), request["host"], library)}
            if request["action"] == "sub.list":
                return {"ok": True, "message": "Subscriptions loaded", "installations": describe(installations, request["host"], library)}
            result = mutate(request, installations, library)
            committed = True
            return {"ok": True, "message": "Subscription saved", "commitStatus": "committed", "subscription": result}
    except library["SubscriptionError"] as error:
        status = "unknown" if error.code == "unknown_outcome" else ("committed" if committed else "not_committed")
        return {"ok": False, "code": error.code, "message": str(error), "commitStatus": status}
    except Exception:
        # An I/O error may occur after replace/fsync. Conservatively reconcile.
        return {"ok": False, "code": "admin_failed", "message": "Unable to manage subscriptions; reload the server catalog before retrying", "commitStatus": "unknown"}


if __name__ == "__main__":
    try:
        with open(sys.argv[1], "rb") as file:
            raw = file.read(16 * 1024 * 1024 + 1)
        if len(raw) > 16 * 1024 * 1024:
            raise ValueError("size")
        response = execute(json.loads(raw))
    except Exception:
        response = {"ok": False, "code": "invalid_request", "message": "Invalid subscription administration request", "commitStatus": "not_committed"}
    print(json.dumps(response, ensure_ascii=False))
