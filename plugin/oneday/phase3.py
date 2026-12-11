"""Phase 3 plugin surfaces: card fence validation, memory CRUD,
device-tool wait-v1 leases. Stdlib only, documented context only.
"""
from __future__ import annotations
import json, time, uuid

ALLOWED_CARD_KINDS = {"file", "list", "map", "schedule", "letter",
                      "image_pick", "product", "hotel", "flight"}
DEVICE_TOOLS = ("location", "calendar", "reminders", "appearance")
MAX_CARD_BYTES = 64 * 1024


def ensure(db):
    db.executescript("""
    CREATE TABLE IF NOT EXISTS memory_entries(
      id TEXT PRIMARY KEY, target TEXT NOT NULL, content TEXT NOT NULL,
      created_at REAL NOT NULL, updated_at REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS device_requests(
      request_id TEXT PRIMARY KEY, tool TEXT NOT NULL, params TEXT NOT NULL,
      status TEXT NOT NULL, result TEXT, created_at REAL NOT NULL,
      expires_at REAL NOT NULL, claimed_at REAL);
    """)
    db.commit()


# ---- card fence -------------------------------------------------------------
def _unsafe(value):
    if isinstance(value, str):
        low = value.lower()
        return low.startswith("javascript:") or low.startswith("data:text/html")
    if isinstance(value, dict):
        return any(_unsafe(v) for v in value.values())
    if isinstance(value, list):
        return any(_unsafe(v) for v in value)
    return False


def validate_card(card):
    if not isinstance(card, dict):
        raise ValueError("card must be an object")
    cid, kind, data = card.get("id"), card.get("kind"), card.get("data")
    if not isinstance(cid, str) or not cid or len(cid) > 128:
        raise ValueError("card id required (<=128 chars)")
    if kind not in ALLOWED_CARD_KINDS:
        raise ValueError(
            f"kind {kind!r} is not a static card; options go through "
            "clarify, connect through connection.request")
    if not isinstance(data, dict) or _unsafe(data):
        raise ValueError("card data must be a safe object")
    if kind == "file":
        # A file card without a resolvable delivery_id
        # renders as generic key/value lines, not a
        # downloadable card. The id is the sha256
        # oneday_deliver_file returned (catalog) or a
        # legacy dlv_ registry id.
        did = data.get("delivery_id")
        ok = isinstance(did, str) and (
            (len(did) == 64
             and all(c in "0123456789abcdef" for c in did))
            or (did.startswith("dlv_") and len(did) == 24
                and all(c in "0123456789abcdef" for c in did[4:])))
        if not ok:
            raise ValueError(
                "file card requires data.delivery_id: call "
                "oneday_deliver_file first and pass its sha256 "
                "as delivery_id (plus name=file_name)")
    body = json.dumps(card, ensure_ascii=False, sort_keys=True)
    if len(body.encode()) > MAX_CARD_BYTES:
        raise ValueError("card too large")
    return card


def card_fence(card):
    validate_card(card)
    body = json.dumps(card, ensure_ascii=False, sort_keys=True)
    return f"```oneday-card\n{body}\n```"


# ---- memory CRUD (native learning graph stays the read surface) -------------
def memory_create(db, target, content, entry_id=None):
    ensure(db)
    if target not in ("memory", "user"):
        raise ValueError("target must be memory or user")
    content = (content or "").strip()
    if not content:
        raise ValueError("content required")
    eid = entry_id or uuid.uuid4().hex
    now = time.time()
    db.execute(
        "INSERT INTO memory_entries VALUES(?,?,?,?,?) "
        "ON CONFLICT(id) DO UPDATE SET content=excluded.content,"
        "updated_at=excluded.updated_at",
        (eid, target, content, now, now))
    db.commit()
    return memory_get(db, eid)


def memory_get(db, entry_id):
    ensure(db)
    r = db.execute("SELECT * FROM memory_entries WHERE id=?",
                   (entry_id,)).fetchone()
    return dict(r) if r else None


def memory_list(db, target=None, limit=200):
    ensure(db)
    if target:
        rows = db.execute(
            "SELECT * FROM memory_entries WHERE target=? "
            "ORDER BY created_at LIMIT ?", (target, limit)).fetchall()
    else:
        rows = db.execute(
            "SELECT * FROM memory_entries ORDER BY created_at LIMIT ?",
            (limit,)).fetchall()
    return {"entries": [dict(r) for r in rows]}


def memory_delete(db, entry_id):
    ensure(db)
    db.execute("DELETE FROM memory_entries WHERE id=?", (entry_id,))
    db.commit()
    return {"ok": True}


def memory_import(db, entries):
    """Stock-memory migration: import exported structured entries
    idempotently by id (or target+content hash when id absent)."""
    import hashlib
    imported = 0
    for e in entries or []:
        eid = e.get("id") or hashlib.sha256(
            f"{e.get('target')}\0{e.get('content')}".encode()).hexdigest()
        memory_create(db, e.get("target", "memory"),
                      e.get("content", ""), entry_id=eid)
        imported += 1
    return {"imported": imported}


# ---- device tools: wait-v1 leases -------------------------------------------
def device_request_create(db, tool, params=None, ttl_seconds=300):
    ensure(db)
    if tool not in DEVICE_TOOLS:
        raise ValueError(f"unknown device tool {tool!r}")
    rid = uuid.uuid4().hex
    now = time.time()
    db.execute("INSERT INTO device_requests VALUES(?,?,?,?,NULL,?,?,NULL)",
               (rid, tool, json.dumps(params or {}), "waiting",
                now, now + max(10, min(ttl_seconds, 3600))))
    db.commit()
    return device_request_get(db, rid)


def device_request_get(db, request_id):
    ensure(db)
    r = db.execute("SELECT * FROM device_requests WHERE request_id=?",
                   (request_id,)).fetchone()
    if not r:
        return None
    out = dict(r)
    out["params"] = json.loads(out["params"])
    out["result"] = json.loads(out["result"]) if out["result"] else None
    if out["status"] in ("waiting", "claimed") \
            and out["expires_at"] < time.time():
        out["status"] = "expired"
        out["result"] = {"error": "device_unreachable", "retryable": True}
    return out


def device_request_list(db, status="waiting", limit=50):
    """Phone discovery: unexpired requests in one status."""
    ensure(db)
    rows = db.execute(
        "SELECT request_id FROM device_requests WHERE status=? "
        "AND expires_at>? ORDER BY created_at LIMIT ?",
        (status, time.time(), limit)).fetchall()
    return {"requests": [device_request_get(db, r[0]) for r in rows]}


def device_request_claim(db, request_id):
    """Phone claims a waiting request; idempotent for the same id."""
    ensure(db)
    cur = device_request_get(db, request_id)
    if not cur or cur["status"] == "expired":
        return cur
    if cur["status"] == "waiting":
        db.execute("UPDATE device_requests SET status='claimed',"
                   "claimed_at=? WHERE request_id=?",
                   (time.time(), request_id))
        db.commit()
    return device_request_get(db, request_id)


def device_request_result(db, request_id, result):
    """First result wins; repeat delivery returns the stored one."""
    ensure(db)
    cur = device_request_get(db, request_id)
    if not cur:
        return None
    if cur["status"] == "done":
        return cur
    if cur["status"] == "expired":
        return cur
    db.execute("UPDATE device_requests SET status='done',result=? "
               "WHERE request_id=?",
               (json.dumps(result or {}), request_id))
    db.commit()
    return device_request_get(db, request_id)


def device_request_cancel(db, request_id):
    ensure(db)
    db.execute("UPDATE device_requests SET status='cancelled' "
               "WHERE request_id=? AND status IN ('waiting','claimed')",
               (request_id,))
    db.commit()
    return device_request_get(db, request_id)


def device_tool_call(db, tool, params=None, wait_seconds=0):
    """Create a lease and optionally wait for the phone. Grants live
    on the phone: an ungranted tool answers grant_required there,
    never a silent success here."""
    req = device_request_create(db, tool, params)
    deadline = time.time() + max(0, min(wait_seconds, 120))
    while time.time() < deadline:
        cur = device_request_get(db, req["request_id"])
        if cur["status"] in ("done", "expired", "cancelled"):
            return cur
        time.sleep(0.5)
    return device_request_get(db, req["request_id"])
