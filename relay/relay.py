"""OneDay sealed push relay (stdlib only, no spend, no card).

Contract: plugin POSTs {installation, envelope} to /v1/push; the relay
only ever receives AES-256-GCM ciphertext for title/body. Device tokens
arrive sealed the same way via /v1/register {installation, envelope}
(plaintext {"device_token":..., "environment":..., "bundle_id":...}).
The relay holds ONEDAY_PUSH_SEAL_KEY (base64 32B) to open envelopes and
the APNs credentials; APNs delivery itself is delegated to
ONEDAY_APNS_SENDER_CMD (argv template with {token} {environment}
{bundle_id} placeholders, payload JSON on stdin) because stdlib has no
HTTP/2 + ES256 JWT stack. Without it, /v1/push returns
503 apns_sender_not_configured instead of faking delivery.
"""
from __future__ import annotations
import base64, json, os, sqlite3, subprocess, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "plugin" / "oneday"))
import core  # noqa: E402  (seal/open, shared envelope format)

DB_PATH = os.environ.get("ONEDAY_RELAY_DB", "relay.db")
def db():
    d = sqlite3.connect(DB_PATH); d.row_factory = sqlite3.Row
    d.execute("CREATE TABLE IF NOT EXISTS devices(installation TEXT PRIMARY KEY,"
              " device_token TEXT, environment TEXT, bundle_id TEXT, updated_at REAL)")
    d.execute("CREATE TABLE IF NOT EXISTS deliveries(id INTEGER PRIMARY KEY AUTOINCREMENT,"
              " installation TEXT, status TEXT, at REAL)")
    d.commit(); return d

def open_envelope(installation, envelope):
    return json.loads(core.aes_gcm_open(core.seal_key(), envelope,
                                        aad=installation.encode()))

def register(installation, envelope):
    payload = open_envelope(installation, envelope)
    d = db()
    d.execute("INSERT INTO devices VALUES(?,?,?,?,?) ON CONFLICT(installation) DO UPDATE SET"
              " device_token=excluded.device_token, environment=excluded.environment,"
              " bundle_id=excluded.bundle_id, updated_at=excluded.updated_at",
              (installation, payload["device_token"], payload.get("environment"),
               payload.get("bundle_id"), time.time())); d.commit()
    return {"registered": True}

def push(installation, envelope):
    payload = open_envelope(installation, envelope)  # {title, body}
    d = db(); row = d.execute("SELECT * FROM devices WHERE installation=?",
                               (installation,)).fetchone()
    if row is None:
        return 404, {"error": "unknown_installation"}
    cmd = os.environ.get("ONEDAY_APNS_SENDER_CMD", "").strip()
    if not cmd:
        d.execute("INSERT INTO deliveries(installation,status,at) VALUES(?,?,?)",
                  (installation, "apns_sender_not_configured", time.time())); d.commit()
        return 503, {"error": "apns_sender_not_configured",
                     "note": "envelope opened ok; APNs sender not configured"}
    argv = [a.format(token=row["device_token"], environment=row["environment"] or "production",
                     bundle_id=row["bundle_id"] or "") for a in cmd.split()]
    apns = {"aps": {"alert": {"title": payload.get("title", ""),
                               "body": payload.get("body", "")}, "sound": "default"}}
    r = subprocess.run(argv, input=json.dumps(apns).encode(), capture_output=True, timeout=20)
    status = "delivered" if r.returncode == 0 else f"sender_exit_{r.returncode}"
    d.execute("INSERT INTO deliveries(installation,status,at) VALUES(?,?,?)",
              (installation, status, time.time())); d.commit()
    return (200 if r.returncode == 0 else 502), {"status": status}

class Handler(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        if self.path == "/healthz":
            self._send(200, {"ok": True, "apns_sender": bool(os.environ.get("ONEDAY_APNS_SENDER_CMD"))})
        else: self._send(404, {"error": "not_found"})
    def do_POST(self):
        try:
            n = int(self.headers.get("Content-Length", 0))
            body = json.loads(self.rfile.read(n) or b"{}")
            inst, env = body["installation"], body["envelope"]
            if self.path == "/v1/register": self._send(200, register(inst, env))
            elif self.path == "/v1/push":
                code, obj = push(inst, env); self._send(code, obj)
            else: self._send(404, {"error": "not_found"})
        except Exception as e:
            self._send(400, {"error": type(e).__name__})
    def log_message(self, *a): pass

if __name__ == "__main__":
    port = int(os.environ.get("ONEDAY_RELAY_PORT", "8791"))
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
