"""Phase 3 plugin surfaces: card fence (agent tool), memory CRUD,
targeted device leases. Stdlib only, documented context only.
"""
from __future__ import annotations
from urllib.parse import parse_qsl, urlsplit
from datetime import datetime
import json, re, time, uuid

ALLOWED_CARD_KINDS = {"file", "list", "map", "schedule", "letter",
                      "image_pick", "product", "hotel", "flight", "connect", "html", "html_ref"}
DEVICE_TOOLS = ("location", "calendar", "reminders", "appearance")
MAX_CARD_BYTES = 64 * 1024


def ensure(db):
    db.executescript("""
    CREATE TABLE IF NOT EXISTS memory_entries(
      id TEXT PRIMARY KEY, target TEXT NOT NULL, content TEXT NOT NULL,
      created_at REAL NOT NULL, updated_at REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS device_installations(
      installation TEXT PRIMARY KEY, grants TEXT NOT NULL, last_seen REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS device_leases(
      request_id TEXT PRIMARY KEY, installation TEXT NOT NULL, tool TEXT NOT NULL,
      params TEXT NOT NULL, status TEXT NOT NULL, result TEXT, created_at REAL NOT NULL,
      expires_at REAL NOT NULL, claim_id TEXT, write_key TEXT, required_grant TEXT NOT NULL,
      UNIQUE(installation, write_key));
    CREATE INDEX IF NOT EXISTS leases_by_device ON device_leases(installation,status,created_at);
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


def _connection_url(raw):
    if not isinstance(raw, str) or len(raw) > 2048 or "\\" in raw or re.search(r"[\s\x00-\x1f\x7f]", raw):
        return False
    try:
        u = urlsplit(raw)
        host = u.hostname or ""
        labels = host.split(".")
        if (u.scheme != "https" or u.username is not None or u.password is not None
                or u.port not in (None, 443) or len(host) > 253 or len(labels) < 2
                or labels[-1] in ("internal", "localhost", "local") or not labels[-1].isalpha()
                or any(label.startswith("xn--") or not re.fullmatch(
                    r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in labels)):
            return False
        return not any(re.search(r"pass(word|wd)?|token|secret|credential|api[_-]?key", k, re.I)
                       for k, _ in parse_qsl(u.query, keep_blank_values=True)
                       + parse_qsl(u.fragment, keep_blank_values=True))
    except ValueError:
        return False


def _validate_preview(kind, data):
    fields = {"connect": {"service", "permission_summary", "auth_url"},
              "html": {"html"}, "html_ref": {"delivery_id"}}[kind]
    if set(data) - {"title"} != fields or not all(isinstance(data[k], str) and data[k].strip() for k in fields):
        raise ValueError("invalid card fields")
    if kind == "connect" and (len(data["service"]) > 80 or len(data["permission_summary"]) > 500
                              or not _connection_url(data["auth_url"])):
        raise ValueError("invalid service or authorization URL")
    if kind == "html_ref" and not re.fullmatch("[0-9a-f]{64}", data["delivery_id"]):
        raise ValueError("html_ref requires a registered HTML delivery sha256")
    if kind == "html" and re.search(
            r"<\s*(?:script|form|input|textarea|button|select|iframe|frame|object|embed|base|applet|link)\b"
            r"|<\s*meta\b[^>]*http-equiv|\bon[a-z]+\s*=|javascript\s*:|\bcontenteditable\b",
            data["html"], re.I):
        raise ValueError("only static HTML previews are available")


def validate_card(card):
    if not isinstance(card, dict):
        raise ValueError("card must be an object")
    cid, kind, data = card.get("id"), card.get("kind"), card.get("data")
    if not isinstance(cid, str) or not cid or len(cid) > 128:
        raise ValueError("card id required (<=128 chars)")
    if kind not in ALLOWED_CARD_KINDS:
        raise ValueError(
            f"kind {kind!r} is not a static card; interactive choices use clarify")
    if not isinstance(data, dict) or _unsafe(data):
        raise ValueError("card data must be a safe object")
    if kind in ("html", "connect", "html_ref"):
        _validate_preview(kind, data)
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
    removed = db.execute("DELETE FROM memory_entries WHERE id=?", (entry_id,)).rowcount
    db.commit()
    return {"ok": bool(removed), "deleted": bool(removed), "id": entry_id}


# Device leases belong to one installation. Legacy untargeted rows are never executed.
DURATION_SECONDS = 300
GRANTS = {*DEVICE_TOOLS, "calendar_write", "reminders_write", "appearance_write"}
ACTIONS = {
    "location": {"current": (), "search_places": ("query", "limit"),
                 "geocode": ("latitude", "longitude", "address")},
    "calendar": {"list": ("start", "end"),
                 "create": ("title", "start", "end", "allDay", "calendarName", "location", "notes"),
                 "update": ("eventId", "title", "start", "end", "location", "notes")},
    "reminders": {"list": (), "create": ("title", "due", "listName", "notes"),
                  "complete": ("reminderId",)},
    "appearance": {"get": (), "set": ("mode",)},
}
WRITES = {"create", "update", "complete", "set"}


def identifier(value):
    if not isinstance(value, str) or not re.fullmatch("[A-Za-z0-9_-]{16,100}", value):
        raise ValueError("invalid or missing identifier")
    return value


def _validate_request(tool, args):
    if tool not in ACTIONS:
        raise ValueError("unknown device tool")
    actions = ACTIONS[tool]
    action = args.get("action", next(iter(actions)))
    if not isinstance(action, str) or action not in actions:
        raise ValueError("unknown device action")
    fields = actions[action]
    write = action in WRITES
    control = {"action", "installation", "wait_seconds"}
    if write:
        control |= {"confirm", "idempotency_key"}
    if set(args) - set(fields) - control:
        raise ValueError("fields incompatible with action")
    params = {"action": action, **{k: args[k] for k in fields if k in args}}
    if write:
        key = args.get("idempotency_key")
        if args.get("confirm") is not True:
            raise ValueError("explicit user confirmation required")
        if not isinstance(key, str) or not key.strip() or len(key) > 128:
            raise ValueError("idempotency_key required")
        params["idempotency_key"] = key
    dates = {}
    for k in fields:
        if k not in args:
            continue
        value = args[k]
        if k in ("latitude", "longitude"):
            bound = 90 if k == "latitude" else 180
            if type(value) not in (float, int) or not -bound <= value <= bound:
                raise ValueError("invalid coordinate")
        elif k == "limit":
            if type(value) is not int or not 1 <= value <= 20:
                raise ValueError("limit must be 1 to 20")
        elif k == "allDay":
            if type(value) is not bool:
                raise ValueError("invalid allDay")
        elif not isinstance(value, str) or not value.strip() or len(value) > 4096:
            raise ValueError("invalid " + k)
        elif k in ("start", "end", "due"):
            try:
                stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
                if stamp.tzinfo is None:
                    raise ValueError
            except ValueError:
                raise ValueError("date needs ISO 8601 and timezone")
            dates[k] = stamp
    if action == "search_places" and "query" not in params:
        raise ValueError("query required")
    if action == "geocode" and set(params) not in (
            {"action", "address"}, {"action", "latitude", "longitude"}):
        raise ValueError("pass address or a coordinate pair")
    if action == "create" and "title" not in params:
        raise ValueError("title required")
    if action == "complete" and "reminderId" not in params:
        raise ValueError("reminderId required")
    if action == "set" and params.get("mode") not in ("light", "dark", "system"):
        raise ValueError("mode must be light, dark or system")
    if tool == "calendar":
        if action == "update" and ("eventId" not in params or len(params) <= 3):
            raise ValueError("eventId and an edit required")
        if (action == "create" or (action == "list" and dates)) and len(dates) != 2:
            raise ValueError("start and end required together")
        if len(dates) == 2:
            seconds = (dates["end"] - dates["start"]).total_seconds()
            if seconds <= 0 or (action == "list" and seconds > 14 * 86400):
                raise ValueError("invalid date range (list max 14 days)")
    return params, tool + ("_write" if write else "")


def device_list(db):
    ensure(db)
    now = time.time()
    items = [{"installation": row["installation"], "grants": json.loads(row["grants"]),
              "last_seen": row["last_seen"], "recent": row["last_seen"] >= now - 60}
             for row in db.execute("SELECT * FROM device_installations ORDER BY last_seen DESC")]
    return {"devices": items}


def device_request_create(db, tool, params=None, ttl_seconds=DURATION_SECONDS):
    args = params or {}
    payload, grant = _validate_request(tool, args)
    devices = device_list(db)["devices"]
    if not devices:
        raise ValueError("device_not_registered")
    target = args.get("installation")
    if target is None:
        if len(devices) != 1:
            raise ValueError("choose_installation_from_oneday_device_list")
        target = devices[0]["installation"]
    device = next((d for d in devices if d["installation"] == target), None)
    if not device:
        raise ValueError("unknown_installation")
    if grant not in device["grants"]:
        raise ValueError("grant_required:" + grant)
    key = payload.get("idempotency_key")
    rid = uuid.uuid4().hex
    now = time.time()
    encoded = json.dumps(payload, sort_keys=True)
    with db:
        db.execute("""INSERT INTO device_leases
            (request_id,installation,tool,params,status,created_at,expires_at,write_key,required_grant)
            VALUES(?,?,?,?,'waiting',?,?,?,?)
            ON CONFLICT(installation,write_key) DO NOTHING""",
            (rid, target, tool, encoded, now, now + max(10, min(ttl_seconds, 3600)), key, grant))
        if key:
            row = db.execute("SELECT * FROM device_leases WHERE installation=? AND write_key=?",
                             (target, key)).fetchone()
            if row["params"] != encoded or row["tool"] != tool:
                raise ValueError("idempotency_key_conflict")
            rid = row["request_id"]
    return device_request_get(db, rid)


def device_request_get(db, request_id):
    ensure(db)
    row = db.execute("""SELECT request_id,installation,tool,params,status,result,created_at,expires_at
                        FROM device_leases WHERE request_id=?""", (request_id,)).fetchone()
    if not row:
        return None
    out = dict(row)
    out["params"] = json.loads(out["params"])
    out["result"] = json.loads(out["result"]) if out["result"] else None
    if out["status"] in ("waiting", "claimed") and out["expires_at"] <= time.time():
        out["status"] = "expired"
        out["result"] = {"ok": False, "error": "device_unreachable",
                         "retryable": out["params"]["action"] not in WRITES}
    return out


def device_request_list(db, installation, grants, limit=50):
    """Refresh the phone-scoped grant snapshot. Revoked jobs must never resume."""
    identifier(installation)
    ensure(db)
    allowed = sorted(GRANTS.intersection(grants))
    now = time.time()
    with db:
        db.execute("""INSERT INTO device_installations VALUES(?,?,?)
            ON CONFLICT(installation) DO UPDATE SET grants=excluded.grants,last_seen=excluded.last_seen""",
            (installation, json.dumps(allowed), now))
        rows = db.execute("""SELECT request_id,required_grant FROM device_leases
            WHERE installation=? AND status='waiting' AND expires_at>? ORDER BY created_at""",
            (installation, now)).fetchall()
        waiting = []
        for row in rows:
            if row["required_grant"] in allowed:
                waiting.append(row["request_id"])
            else:
                db.execute("UPDATE device_leases SET status='done',result=? WHERE request_id=? AND status='waiting'",
                           (json.dumps({"ok": False, "error": "grant_required"}), row["request_id"]))
        db.execute("DELETE FROM device_leases WHERE expires_at<?", (now - 86400,))
    return {"requests": [device_request_get(db, rid) for rid in waiting[:limit]]}


def device_request_claim(db, request_id, installation, claim_id):
    """Compare and set before returning any job. A second claimant gets no details."""
    identifier(installation)
    identifier(claim_id)
    ensure(db)
    now = time.time()
    with db:
        cur = db.execute("""UPDATE device_leases SET status='claimed',claim_id=?
            WHERE request_id=? AND installation=? AND expires_at>? AND status='waiting'""",
            (claim_id, request_id, installation, now))
        if not cur.rowcount:
            return None
    return {**device_request_get(db, request_id), "claim_id": claim_id}


def device_request_result(db, request_id, installation, claim_id, result):
    """Same claimant may retry a receipt without repeating a side effect."""
    identifier(installation)
    identifier(claim_id)
    if not isinstance(result, dict) or type(result.get("ok")) is not bool:
        raise ValueError("expected result.ok")
    ensure(db)
    where = "request_id=? AND installation=? AND claim_id=?"
    args = (request_id, installation, claim_id)
    with db:
        cur = db.execute("UPDATE device_leases SET status='done',result=? WHERE " + where
                         + " AND status='claimed' AND expires_at>?",
                         (json.dumps(result), *args, time.time()))
        if not cur.rowcount and not db.execute(
                "SELECT 1 FROM device_leases WHERE " + where + " AND status='done'", args).fetchone():
            return None
    return device_request_get(db, request_id)


def device_tool_call(db, tool, params=None, wait_seconds=0):
    if type(wait_seconds) not in (int, float) or not 0 <= wait_seconds <= 30:
        raise ValueError("wait_seconds must be in 0..30")
    req = device_request_create(db, tool, params)
    deadline = time.monotonic() + wait_seconds
    while req["status"] in ("waiting", "claimed") and time.monotonic() < deadline:
        time.sleep(min(0.25, max(0, deadline - time.monotonic())))
        req = device_request_get(db, req["request_id"])
    return req
