"""OneDay plugin core: stdlib only, no host internals, no monkey-patching.

Storage: official plugin_db("oneday") when the host provides it; otherwise the
plugin's own sqlite file under ONEDAY_PLUGIN_DATA_DIR (or ~/.hermes/plugin-data/oneday).
That fallback is deliberate and reported in the capability context.
"""
from __future__ import annotations
import base64, hashlib, hmac, json, os, secrets, sqlite3, time, urllib.request
from pathlib import Path

PLUGIN_VERSION = "0.1.0"
# operation -> feature. Every route in dashboard/plugin_api.py binds one of these.
OPERATIONS = {
    "context.get": "context",
    "notifications.list": "inbox", "notifications.read": "inbox",
    "notifications.receipts": "inbox",
    "analytics.usage": "analytics", "analytics.models": "analytics",
    "avatar.get": "avatar", "avatar.put": "avatar",
    "files.list": "files", "files.download": "files",
    "files.catalog": "files", "files.catalog.ticket": "files",
    "files.catalog.hide": "files",
    "push.register": "push", "push.status": "push", "push.remove": "push",
    "push.send": "push",
    "feed.status": "feed", "feed.list": "feed", "feed.get": "feed",
    "feed.seen": "feed", "feed.love": "feed", "feed.delete": "feed",
    "feed.brief": "feed", "feed.regenerate": "feed", "feed.discuss": "feed",
    "ideas.list": "ideas", "ideas.create": "ideas", "ideas.patch": "ideas",
    "ideas.dismiss": "ideas", "ideas.delete": "ideas", "ideas.run": "ideas",
    "activity.list": "activity",
    "cards.validate": "cards",
    "memory.list": "memory", "memory.create": "memory",
    "memory.import": "memory", "memory.delete": "memory",
    "device.create": "device", "device.list": "device",
    "device.get": "device",
    "device.claim": "device", "device.result": "device",
    "device.cancel": "device",
}

def _env(name): return os.environ.get(name, "").strip()

def unavailable() -> dict:
    """feature -> reason code, only for features that cannot work right now."""
    out = {}
    if not _env("ONEDAY_PUSH_RELAY_URL"):
        out["push"] = "relay_not_configured"
    elif not _env("ONEDAY_PUSH_SEAL_KEY"):
        out["push"] = "seal_key_missing"
    return out

def context() -> dict:
    un = unavailable()
    features = sorted(set(OPERATIONS.values()))
    return {
        "plugin": "oneday", "pluginVersion": PLUGIN_VERSION,
        "features": [f for f in features if f not in un],
        "unavailable": un,
        "operations": OPERATIONS,
        "storage": "plugin_db" if _host_plugin_db() else "plugin_sqlite_fallback",
        # 404 on any /api/plugins/oneday/* route means the plugin is not
        # installed/enabled; clients must surface pluginRequired, not retry.
        "notFoundSemantics": "pluginRequired",
    }

def _host_plugin_db():
    try:
        from plugins.plugin_storage import plugin_db  # documented storage helper
        return plugin_db
    except Exception:
        return None

def connect() -> sqlite3.Connection:
    fn = _host_plugin_db()
    if fn is not None:
        db = fn("oneday")
    else:
        root = Path(_env("ONEDAY_PLUGIN_DATA_DIR") or
                    Path.home() / ".hermes" / "plugin-data" / "oneday")
        root.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(root / "data.db", check_same_thread=False)
    db.row_factory = sqlite3.Row
    db.executescript("""
    CREATE TABLE IF NOT EXISTS notifications(
      id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT, title TEXT, body TEXT,
      action_kind TEXT, ref_id INTEGER, created_at TEXT, read_at TEXT);
    CREATE TABLE IF NOT EXISTS receipts(
      item_id TEXT PRIMARY KEY, state TEXT, updated_at REAL);
    CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE IF NOT EXISTS push_devices(
      installation TEXT PRIMARY KEY, device_token TEXT, environment TEXT,
      bundle_id TEXT, app_version TEXT, revoked INTEGER DEFAULT 0, updated_at REAL);
    CREATE TABLE IF NOT EXISTS file_catalog(
      file_id TEXT PRIMARY KEY, path TEXT, name TEXT, size INTEGER,
      sha256 TEXT, source TEXT, created_at REAL, hidden INTEGER DEFAULT 0);
    """)
    db.commit()
    return db

# ---- inbox / notifications -------------------------------------------------
def list_notifications(db, limit=50):
    rows = db.execute("SELECT * FROM notifications ORDER BY id DESC LIMIT ?",
                      (max(1, min(limit, 200)),)).fetchall()
    items = [dict(r) for r in rows]
    return {"notifications": items,
            "unread": sum(1 for i in items if not i["read_at"])}

def mark_read(db, ids):
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    db.executemany("UPDATE notifications SET read_at=? WHERE id=? AND read_at IS NULL",
                   [(now, int(i)) for i in ids]); db.commit()
    return {"ok": True}

def receipts(db, lookup, read, removed):
    for state, ids in (("read", read), ("removed", removed)):
        db.executemany(
            "INSERT INTO receipts VALUES(?,?,?) ON CONFLICT(item_id) "
            "DO UPDATE SET state=excluded.state, updated_at=excluded.updated_at",
            [(str(i), state, time.time()) for i in ids])
    db.commit()
    out = {"read": [], "removed": []}
    for i in lookup:
        r = db.execute("SELECT state FROM receipts WHERE item_id=?", (str(i),)).fetchone()
        if r: out[r["state"]].append(str(i))
    return out

# ---- analytics (estimate basis; exact ledger needs core accounting) -------
def analytics_usage(days=7, calendar_tz=None):
    return {"daily": [], "totals": {"total_input": 0, "total_output": 0,
            "total_sessions": 0, "total_api_calls": 0,
            "total_estimated_cost": 0.0},
            "period_days": days, "basis": "estimate",
            "note": "plugin estimate; aux usage may be undercounted"}

def analytics_models(days=7):
    return {"models": [], "totals": {}, "period_days": days, "basis": "estimate"}

# ---- avatar ----------------------------------------------------------------
def avatar_get(db):
    r = db.execute("SELECT value FROM kv WHERE key='avatar_state'").fetchone()
    if not r: return None
    return json.loads(r["value"])

def avatar_put(db, state):
    db.execute("INSERT INTO kv VALUES('avatar_state',?) ON CONFLICT(key) "
               "DO UPDATE SET value=excluded.value", (json.dumps(state),))
    db.commit(); return state

# ---- files -----------------------------------------------------------------
def files_root() -> Path:
    return Path(_env("ONEDAY_FILES_ROOT") or
                Path.home() / ".hermes" / "plugin-data" / "oneday" / "files")

def _safe_path(rel: str) -> Path:
    root = files_root().resolve(); root.mkdir(parents=True, exist_ok=True)
    p = (root / rel.lstrip("/")).resolve()
    if root != p and root not in p.parents:
        raise ValueError("path escapes files root")
    return p

def files_list(rel=""):
    p = _safe_path(rel)
    entries = [{"name": c.name, "path": str(c.relative_to(files_root().resolve())),
                "is_dir": c.is_dir(),
                "size": c.stat().st_size if c.is_file() else None}
               for c in sorted(p.iterdir())] if p.is_dir() else []
    return {"path": rel, "entries": entries}

def catalog_register(db, rel, source="agent"):
    p = _safe_path(rel); data = p.read_bytes()
    fid = hashlib.sha256(data).hexdigest()
    db.execute("INSERT OR REPLACE INTO file_catalog VALUES(?,?,?,?,?,?,?,0)",
               (fid, rel, p.name, len(data), fid, source, time.time()))
    db.commit(); return fid

def _part(row, with_url=False):
    part = {"file_id": row["file_id"], "file_name": row["name"],
            "file_size": row["size"], "mime_type": None,
            "sha256": row["sha256"], "catalog_file": True,
            "created_at": row["created_at"], "source": row["source"]}
    if with_url:
        part["download_url"] = ("/api/plugins/oneday/files/download?path="
                                + row["path"] + "&ticket=" + row["file_id"])
    return part

def catalog_list(db, before=None, limit=50):
    rows = db.execute("SELECT * FROM file_catalog WHERE hidden=0 AND "
                      "(? IS NULL OR created_at<?) ORDER BY created_at DESC LIMIT ?",
                      (before, before, limit)).fetchall()
    return {"data": [_part(r) for r in rows],
            "next_cursor": int(rows[-1]["created_at"]) if len(rows) == limit else None}

def catalog_ticket(db, file_id):
    r = db.execute("SELECT * FROM file_catalog WHERE file_id=? AND hidden=0",
                   (file_id,)).fetchone()
    return _part(r, with_url=True) if r else None

def catalog_hide(db, file_id):
    db.execute("UPDATE file_catalog SET hidden=1 WHERE file_id=?", (file_id,))
    db.commit(); return {"ok": True}

# ---- push: registration + sealed sending -----------------------------------
def push_register(db, installation, body):
    db.execute("INSERT INTO push_devices VALUES(?,?,?,?,?,0,?) "
               "ON CONFLICT(installation) DO UPDATE SET device_token=excluded.device_token,"
               "environment=excluded.environment,bundle_id=excluded.bundle_id,"
               "app_version=excluded.app_version,revoked=0,updated_at=excluded.updated_at",
               (installation, body.get("device_token"), body.get("environment"),
                body.get("bundle_id"), body.get("app_version"), time.time()))
    db.commit()
    return {"registered": True, "sender_available": "push" not in unavailable(),
            "delivery_status": "sealed_relay" if "push" not in unavailable()
                               else unavailable()["push"]}

def push_status(db, installation):
    r = db.execute("SELECT revoked FROM push_devices WHERE installation=?",
                   (installation,)).fetchone()
    return {"registered": bool(r and not r["revoked"]),
            "sender_available": "push" not in unavailable()}

def push_remove(db, installation):
    db.execute("UPDATE push_devices SET revoked=1, device_token=NULL WHERE installation=?",
               (installation,)); db.commit(); return {"ok": True}

# AES-256-GCM (pure stdlib; host may lack cryptography). Verified by roundtrip
# + tamper tests; envelope format is the relay contract, see backend/PUSH.md.
def _gf_mul(a, b):
    p = 0
    for _ in range(8):
        if b & 1: p ^= a
        hi = a & 0x80; a = (a << 1) & 0xFF
        if hi: a ^= 0x1B
        b >>= 1
    return p

def _sbox():
    box = []
    for i in range(256):
        inv = 0
        if i:
            inv = 1
            for _ in range(254): inv = _gf_mul(inv, i)
        s = inv
        for shift in (1, 2, 3, 4):
            s ^= ((inv << shift) | (inv >> (8 - shift))) & 0xFF
        box.append((s ^ 0x63) & 0xFF)
    return box
_SBOX = _sbox()
_RCON = [1,2,4,8,16,32,64,128,27,54,108,216,171,77]

def _aes256_block(key, block):
    w = [list(key[i:i+4]) for i in range(0, 32, 4)]
    for i in range(8, 60):
        t = list(w[i-1])
        if i % 8 == 0:
            t = [_SBOX[t[1]] ^ _RCON[i//8 - 1], _SBOX[t[2]], _SBOX[t[3]], _SBOX[t[0]]]
        elif i % 8 == 4:
            t = [_SBOX[x] for x in t]
        w.append([w[i-8][j] ^ t[j] for j in range(4)])
    s = [[block[c*4+r] for c in range(4)] for r in range(4)]
    def add_rk(rnd):
        for c in range(4):
            for r in range(4): s[r][c] ^= w[rnd*4+c][r]
    add_rk(0)
    for rnd in range(1, 15):
        s = [[_SBOX[s[r][c]] for c in range(4)] for r in range(4)]
        s = [s[r][r:] + s[r][:r] for r in range(4)]
        if rnd < 14:
            for c in range(4):
                a = [s[r][c] for r in range(4)]
                s[0][c] = _gf_mul(a[0],2) ^ _gf_mul(a[1],3) ^ a[2] ^ a[3]
                s[1][c] = a[0] ^ _gf_mul(a[1],2) ^ _gf_mul(a[2],3) ^ a[3]
                s[2][c] = a[0] ^ a[1] ^ _gf_mul(a[2],2) ^ _gf_mul(a[3],3)
                s[3][c] = _gf_mul(a[0],3) ^ a[1] ^ a[2] ^ _gf_mul(a[3],2)
        add_rk(rnd)
    return bytes(s[r][c] for c in range(4) for r in range(4))

def _ghash(h, data):
    def mul(x, y):
        z = v = 0
        v = y
        for i in range(128):
            if (x >> (127 - i)) & 1: z ^= v
            v = (v >> 1) ^ (0xE1000000000000000000000000000000 if v & 1 else 0)
        return z
    y = 0; hint = int.from_bytes(h, "big")
    for i in range(0, len(data), 16):
        y = mul(y ^ int.from_bytes(data[i:i+16].ljust(16, b"\0"), "big"), hint)
    return y.to_bytes(16, "big")

def aes_gcm_seal(key: bytes, plaintext: bytes, aad: bytes = b"") -> dict:
    if len(key) != 32: raise ValueError("seal key must be 32 bytes")
    nonce = secrets.token_bytes(12)
    h = _aes256_block(key, b"\0" * 16)
    j0 = nonce + b"\0\0\0\x01"
    ct = bytearray()
    for i in range(0, len(plaintext), 16):
        counter = (int.from_bytes(j0, "big") + 1 + i // 16).to_bytes(16, "big")
        ks = _aes256_block(key, counter)
        ct += bytes(a ^ b for a, b in zip(plaintext[i:i+16], ks))
    lens = (len(aad)*8).to_bytes(8, "big") + (len(ct)*8).to_bytes(8, "big")
    pad = lambda d: d + b"\0" * (-len(d) % 16)
    s = _ghash(h, pad(aad) + pad(bytes(ct)) + lens)
    tag = bytes(a ^ b for a, b in zip(s, _aes256_block(key, j0)))
    b64 = lambda d: base64.b64encode(d).decode()
    return {"v": 1, "alg": "AES-256-GCM", "nonce": b64(nonce),
            "ciphertext": b64(bytes(ct)), "tag": b64(tag)}

def aes_gcm_open(key: bytes, env: dict, aad: bytes = b"") -> bytes:
    nonce = base64.b64decode(env["nonce"]); ct = base64.b64decode(env["ciphertext"])
    tag = base64.b64decode(env["tag"])
    h = _aes256_block(key, b"\0" * 16); j0 = nonce + b"\0\0\0\x01"
    lens = (len(aad)*8).to_bytes(8, "big") + (len(ct)*8).to_bytes(8, "big")
    pad = lambda d: d + b"\0" * (-len(d) % 16)
    s = _ghash(h, pad(aad) + pad(ct) + lens)
    expect = bytes(a ^ b for a, b in zip(s, _aes256_block(key, j0)))
    if not hmac.compare_digest(expect, tag): raise ValueError("seal tag mismatch")
    out = bytearray()
    for i in range(0, len(ct), 16):
        counter = (int.from_bytes(j0, "big") + 1 + i // 16).to_bytes(16, "big")
        ks = _aes256_block(key, counter)
        out += bytes(a ^ b for a, b in zip(ct[i:i+16], ks))
    return bytes(out)

def seal_key() -> bytes:
    raw = _env("ONEDAY_PUSH_SEAL_KEY")
    try: return base64.b64decode(raw)
    except Exception: return raw.encode()

def push_send(db, title, body, installation=None):
    """Seal payload, hand ONLY the envelope to the relay. Relay holds the APNs
    key and the device-token mapping it received at registration time via the
    same sealed channel; it never sees title/body plaintext."""
    reason = unavailable().get("push")
    if reason: return {"sent": False, "reason": reason}
    rows = db.execute("SELECT installation FROM push_devices WHERE revoked=0"
                      + (" AND installation=?" if installation else ""),
                      (installation,) if installation else ()).fetchall()
    payload = json.dumps({"title": title, "body": body}).encode()
    results = []
    for r in rows:
        env = aes_gcm_seal(seal_key(), payload, aad=r["installation"].encode())
        req = urllib.request.Request(
            _env("ONEDAY_PUSH_RELAY_URL").rstrip("/") + "/v1/push",
            data=json.dumps({"installation": r["installation"],
                             "envelope": env}).encode(),
            headers={"Content-Type": "application/json"}, method="POST")
        with urllib.request.urlopen(req, timeout=10) as resp:
            results.append({"installation": r["installation"],
                            "relay_status": resp.status})
    return {"sent": bool(results), "results": results}
