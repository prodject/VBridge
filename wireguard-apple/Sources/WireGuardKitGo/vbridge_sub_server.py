#!/usr/bin/env python3
"""VBridge subscription HTTP service. Administration is available only over SSH."""
import base64
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

BASE_DIR = "/opt/vbridge-sub"
STORE = os.path.join(BASE_DIR, "subscriptions.json")
TOKEN = re.compile(r"[A-Za-z0-9_-]{8,128}\Z")
MAX_BYTES = 8 * 1024 * 1024


class SubscriptionError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()


def revision(value):
    return hashlib.sha256(encoded(value)).hexdigest()


def read_json(path):
    path = Path(path)
    if path.is_symlink():
        raise SubscriptionError("invalid_store", "Symbolic subscription files are not supported")
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(descriptor, "rb") as file:
        data = file.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise SubscriptionError("invalid_store", "Subscription data exceeds the size limit")
    return json.loads(data)


def atomic_write(path, data):
    path = Path(path)
    if path.is_symlink():
        raise SubscriptionError("invalid_store", "Symbolic subscription files are not supported")
    previous = path.stat() if path.exists() else None
    fd, temporary = tempfile.mkstemp(prefix=".vbridge-sub-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as file:
            os.fchmod(file.fileno(), 0o600)
            current = os.fstat(file.fileno())
            if previous is not None and (current.st_uid, current.st_gid) != (previous.st_uid, previous.st_gid):
                os.fchown(file.fileno(), previous.st_uid, previous.st_gid)
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


class SubscriptionStore:
    def __init__(self, path):
        self.path = Path(path)

    @contextlib.contextmanager
    def locked(self):
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor = os.open(self.path.parent / ".vbridge-sub.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        with os.fdopen(descriptor, "a+b") as file:
            if os.fstat(file.fileno()).st_uid != os.geteuid() or os.fstat(file.fileno()).st_nlink != 1:
                raise SubscriptionError("invalid_store", "Unsafe subscription lock file")
            os.fchmod(file.fileno(), 0o600)
            fcntl.flock(file, fcntl.LOCK_EX)
            yield self

    def load(self):
        try:
            values = read_json(self.path)
        except FileNotFoundError:
            values = {}
        if not isinstance(values, dict) or any(not isinstance(value, dict) for value in values.values()):
            raise SubscriptionError("invalid_store", "Invalid subscription store; existing data was not reset")
        # Import old static subscription files only when no store entry or
        # revocation tombstone exists. Backups live in a separate subdirectory.
        for path in self.path.parent.glob("*.json"):
            token = path.stem
            if path == self.path or not TOKEN.fullmatch(token) or token in values:
                continue
            value = read_json(path)
            if not isinstance(value, dict):
                raise SubscriptionError("invalid_store", "Invalid legacy subscription file")
            values[token] = value
        return values

    def write(self, values):
        data = encoded(values)
        if len(data) > MAX_BYTES:
            raise SubscriptionError("invalid_store", "Subscription data exceeds the size limit")
        atomic_write(self.path, data)

    def backup(self, values):
        directory = self.path.parent / ".vbridge-backups"
        directory.mkdir(mode=0o700, exist_ok=True)
        atomic_write(directory / (str(time.time_ns()) + ".json"), encoded(values))


def entry_id(server):
    value = server.get("id")
    if isinstance(value, str) and value:
        return value
    return str(server.get("provider", "")) + ":" + hashlib.sha256(str(server.get("link", "")).encode()).hexdigest()[:12]


def validate_payload(payload):
    if not isinstance(payload, dict) or type(payload.get("version", 1)) is not int or payload.get("version", 1) != 1:
        raise SubscriptionError("invalid_payload", "Unsupported subscription version")
    if not isinstance(payload.get("name"), str) or not payload["name"].strip() or len(payload["name"]) > 256:
        raise SubscriptionError("invalid_payload", "A subscription name is required")
    expires = payload.get("expiresAt")
    if expires is not None and (type(expires) is not int or expires < 0):
        raise SubscriptionError("invalid_payload", "Expiry must be a Unix timestamp in milliseconds")
    rows = payload.get("servers")
    if not isinstance(rows, list) or len(rows) > 1000:
        raise SubscriptionError("invalid_payload", "A subscription may contain at most 1000 clients")
    seen = set()
    for row in rows:
        if not isinstance(row, dict) or row.get("provider") not in ("srtp", "csqtt"):
            raise SubscriptionError("invalid_payload", "Unsupported subscription client")
        link = row.get("link")
        if not isinstance(link, str) or len(link) > 256 * 1024 or not link.startswith(("vbridge://", "csqtt://")):
            raise SubscriptionError("invalid_payload", "Invalid client link")
        if not isinstance(row.get("peer"), str) or not row["peer"] or any(c in row["peer"] for c in "\r\n\x00"):
            raise SubscriptionError("invalid_payload", "Invalid client endpoint")
        identity = entry_id(row)
        if identity in seen:
            raise SubscriptionError("duplicate_client", "A client appears more than once")
        seen.add(identity)


def client_identity(row):
    identity = entry_id(row)
    # SRTP public keys identify a device globally; CSQTT tunnel IPs repeat on VPS.
    return identity if row.get("provider") == "srtp" else str(row.get("peer", "")).lower() + "|" + identity


def ensure_unassigned(values, token, payload):
    identities = {client_identity(row) for row in payload["servers"]}
    for other_token, other in values.items():
        if other_token == token or other.get("revoked"):
            continue
        for row in other.get("servers", []):
            if isinstance(row, dict) and client_identity(row) in identities:
                raise SubscriptionError("client_assigned", "A client is already assigned to another subscription on this VPS")


def public_payload(entry):
    if type(entry.get("version", 1)) is not int or entry.get("version", 1) != 1:
        raise SubscriptionError("invalid_payload", "Unsupported subscription version")
    payload = {"version": 1, "name": entry.get("name", ""), "updatedAt": entry.get("updatedAt", 0),
               "servers": [row for row in entry.get("servers", []) if isinstance(row, dict) and row.get("enabled") is not False]}
    if entry.get("expiresAt"):
        payload["expiresAt"] = entry["expiresAt"]
    return payload


class SubscriptionHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 32

    def __init__(self, address, handler):
        super().__init__(address, handler)
        self.slots = threading.BoundedSemaphore(16)

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            body = b'{"error":"server busy"}'
            try:
                request.sendall(b"HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Type: application/json\r\nContent-Length: " + str(len(body)).encode() + b"\r\n\r\n" + body)
            finally:
                self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()


class SubscriptionHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "VBridge-Sub/1"
    sys_version = ""

    def setup(self):
        super().setup()
        self.connection.settimeout(15)

    def log_message(self, *_):
        pass  # The default logger would expose capability URLs.

    def stats(self, token, code, fmt):
        ua = "".join(c if c.isprintable() else " " for c in self.headers.get("User-Agent", "-"))
        if token:
            ua = ua.replace(token, "<redacted>")
        fmt = fmt if fmt in ("", "json", "base64") else "invalid"
        print(json.dumps({"token": token[:min(8, len(token) - 4)] if TOKEN.fullmatch(token) else "-", "code": code, "format": fmt, "ua": ua[:80]}), file=sys.stderr, flush=True)

    def send(self, code, body, content_type="application/json; charset=utf-8", headers=None):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        for name, value in (headers or {"Cache-Control": "no-store"}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD" and code != 304:
            self.wfile.write(body)

    def do_GET(self):
        token, fmt = "", "json"
        try:
            url = urlsplit(self.path)
            if url.path == "/health":
                self.stats("", 200, "json")
                return self.send(200, b'{"ok":true}')
            match = re.fullmatch(r"/sub/([A-Za-z0-9_-]{8,128})/?|/([A-Za-z0-9_-]{8,128})\.json", url.path)
            if not match:
                self.stats("", 404, fmt)
                return self.send(404, b'{"error":"subscription not found"}')
            token = match.group(1) or match.group(2)
            fmt = parse_qs(url.query, keep_blank_values=True).get("format", ["json"])[0]
            if fmt not in ("", "json", "base64"):
                self.stats(token, 400, fmt)
                return self.send(400, b'{"error":"unsupported format"}')
            entry = SubscriptionStore(self.server.store_path).load().get(token)
            if entry is None or entry.get("revoked"):
                self.stats(token, 404, fmt)
                return self.send(404, b'{"error":"subscription not found"}')
            if entry.get("expiresAt") and int(entry["expiresAt"]) <= int(time.time() * 1000):
                self.stats(token, 410, fmt)
                return self.send(410, b'{"error":"subscription expired"}')
            raw = encoded(public_payload(entry))
            etag = '"' + hashlib.sha256(raw).hexdigest() + '"'
            headers = {"Cache-Control": "public, max-age=120", "ETag": etag}
            if self.headers.get("If-None-Match") == etag:
                self.stats(token, 304, fmt)
                return self.send(304, b"", headers=headers)
            self.stats(token, 200, fmt)
            if fmt == "base64":
                return self.send(200, base64.b64encode(raw), "text/plain; charset=utf-8", headers)
            return self.send(200, raw, headers=headers)
        except Exception:
            self.stats(token, 503, fmt)
            self.send(503, b'{"error":"subscription store unavailable"}')

    def do_HEAD(self):
        self.do_GET()

    def do_POST(self):
        self.close_connection = True
        self.stats("", 405, "json")
        self.send(405, b'{"error":"method not allowed"}')


def serve(port, store_path=STORE):
    server = SubscriptionHTTPServer(("0.0.0.0", port), SubscriptionHandler)
    server.store_path = store_path
    server.serve_forever()


if __name__ == "__main__":
    serve(int(sys.argv[1]) if len(sys.argv) > 1 else 18080)
