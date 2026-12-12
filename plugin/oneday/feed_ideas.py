"""Feed + ideas + approximate activity, plugin-owned (phase 2 items 2/3/9).

Generation is agent-driven: a native cron job prompts an agent session which
calls the oneday_feed_publish / oneday_idea_propose tools; deterministic
link filtering lives here, not in the prompt. Storage is the plugin sqlite.
Discuss/run do NOT dispatch runs: they return a canonical intent
(submission_id + text, session_id null -- never a fabricated id) the
client submits via prompt.submit into a real canonical session it
creates; submission_id idempotency replaces the reserved-session trick.
Idea status flips to built only after the client confirms admission
(PATCH from the client), never at intent time.
"""
from __future__ import annotations
import json, re, time, uuid
from urllib.parse import urlsplit

def ensure(db):
    db.executescript("""
    CREATE TABLE IF NOT EXISTS feed_units(
      id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT, kicker TEXT,
      category TEXT, title TEXT, summary TEXT, body_md TEXT, why TEXT,
      sources TEXT DEFAULT '[]', images TEXT DEFAULT '[]',
      loved INTEGER DEFAULT 0, seen INTEGER DEFAULT 0,
      deadline_at TEXT, action_required INTEGER DEFAULT 0,
      idea_id INTEGER, created_at REAL, deleted INTEGER DEFAULT 0);
    CREATE TABLE IF NOT EXISTS ideas(
      id INTEGER PRIMARY KEY AUTOINCREMENT, request_id TEXT UNIQUE,
      title TEXT, body TEXT, why TEXT, status TEXT DEFAULT 'active',
      source TEXT DEFAULT 'manual', category TEXT, goal_id TEXT,
      task_id TEXT, result_goal_id TEXT, result_board TEXT,
      dismiss_reason TEXT, legacy_id TEXT, created_at REAL, expires_at REAL);
    CREATE TABLE IF NOT EXISTS activity(
      id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT, session_id TEXT,
      detail TEXT, at REAL);
    CREATE TABLE IF NOT EXISTS generation_runs(
      id INTEGER PRIMARY KEY AUTOINCREMENT, trigger_kind TEXT,
      status TEXT, started_at REAL, finished_at REAL, unit_id INTEGER);
    """); db.commit()

def _iso(ts):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts)) if ts else None

def _unit(r):
    d = dict(r); d.pop("deleted", None)
    d["sources"] = json.loads(d.get("sources") or "[]")
    d["images"] = json.loads(d.get("images") or "[]")
    d["loved"] = bool(d["loved"]); d["seen"] = bool(d["seen"])
    d["action_required"] = bool(d["action_required"])
    d["created_at"] = _iso(d["created_at"]); d["run_id"] = None
    return d

def _idea(r):
    d = dict(r); d.pop("request_id", None)
    d["created_at"] = _iso(d["created_at"]); d["expires_at"] = _iso(d["expires_at"])
    d["built_session_id"] = None
    return d

_URL = re.compile(r"https?://[^\s)\]]+")
def clean_sources(sources, body=""):
    """Deterministic anti-fabrication: keep only sources whose URL literally
    appears in the body or was supplied with a title; drop bare invented URLs
    not present in body when body is non-empty."""
    out = []
    for s in sources or []:
        if isinstance(s, str): s = {"title": s, "url": s}
        url = (s.get("url") or "").strip()
        if not url.startswith(("http://", "https://")): continue
        if body and url not in body and not s.get("title"): continue
        out.append({"title": s.get("title") or url, "url": url})
    return out

def feed_status(db):
    ensure(db)
    n = db.execute("SELECT COUNT(*) c FROM feed_units WHERE deleted=0").fetchone()["c"]
    unread = db.execute("SELECT COUNT(*) c FROM feed_units WHERE deleted=0 AND seen=0").fetchone()["c"]
    last = db.execute("SELECT * FROM generation_runs ORDER BY id DESC LIMIT 1").fetchone()
    # The plugin records publications, not native scheduler state.
    generating = False
    return {"manual_idea_capture": True, "post_count": n, "generating": generating,
            "unread_notifications": unread,
            "last_generation": ({"status": last["status"], "trigger_kind": last["trigger_kind"],
                                 "started_at": _iso(last["started_at"]),
                                 "finished_at": _iso(last["finished_at"]),
                                 "unit_id": last["unit_id"]} if last else None),
            "last_success_at": _iso(last["finished_at"]) if last and last["status"] == "ok" else None,
            "next_generation_estimate": None, "basis": "plugin",
            "generation": "cron+agent-tool"}

def feed_list(db, limit=50):
    ensure(db)
    rows = db.execute("SELECT * FROM feed_units WHERE deleted=0 ORDER BY id DESC LIMIT ?",
                      (max(1, min(limit, 200)),)).fetchall()
    return {"units": [_unit(r) for r in rows]}

def feed_get(db, uid):
    ensure(db)
    return _feed_unit(db, uid)


def _feed_unit(db, uid):
    r = db.execute("SELECT * FROM feed_units WHERE id=? AND deleted=0", (uid,)).fetchone()
    return _unit(r) if r else None

def feed_publish(db, body, trigger="agent"):
    ensure(db); now = time.time()
    sources = clean_sources(body.get("sources"), body.get("body_md", ""))
    cur = db.execute(
        "INSERT INTO feed_units(kind,kicker,category,title,summary,body_md,why,sources,images,deadline_at,action_required,idea_id,created_at)"
        " VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (body.get("kind", "post"), body.get("kicker"), body.get("category"),
         body.get("title", ""), body.get("summary"), body.get("body_md", ""),
         body.get("why"), json.dumps(sources), json.dumps(body.get("images", [])),
         body.get("deadline_at"), 1 if body.get("action_required") else 0,
         body.get("idea_id"), now))
    db.execute("INSERT INTO generation_runs(trigger_kind,status,started_at,finished_at,unit_id) VALUES(?,?,?,?,?)",
               (trigger, "ok", now, now, cur.lastrowid)); db.commit()
    return feed_get(db, cur.lastrowid)

def _set_feed_flag(db, sql, params, *, require_active):
    # An app retry remains a no-op. Agent writes must also distinguish an absent
    # item from success even if a different client deleted it during the call.
    ensure(db)
    with db:
        changed = db.execute(sql, params).rowcount
        if require_active and not changed:
            raise ValueError("feed_item_not_found")


def feed_seen(db, uid, *, require_active=False):
    _set_feed_flag(db, "UPDATE feed_units SET seen=1 WHERE id=? AND deleted=0",
                   (uid,), require_active=require_active)
    return {"ok": True}


def feed_love(db, uid, loved, *, require_active=False):
    _set_feed_flag(db, "UPDATE feed_units SET loved=? WHERE id=? AND deleted=0",
                   (1 if loved else 0, uid), require_active=require_active)
    return {"ok": True, "loved": bool(loved)}


def feed_delete(db, uid, *, require_active=False):
    _set_feed_flag(db, "UPDATE feed_units SET deleted=1 WHERE id=? AND deleted=0",
                   (uid,), require_active=require_active)
    return {"ok": True}


_EDITABLE = ("title", "summary", "body_md", "sources")
FEED_ACTIONS = {
    "list": {"limit"},
    "get": {"id"},
    "seen": {"id"},
    "love": {"id", "loved"},
    "update": {"id", "confirm", *_EDITABLE},
    "delete": {"id", "confirm"},
}


def _checked_sources(items, body):
    if not isinstance(items, list) or not items:
        raise ValueError("invalid sources")
    for item in items:
        if not isinstance(item, dict) or set(item) - {"url", "title"}:
            raise ValueError("invalid source")
        if any(not isinstance(v, str) or not v.strip() for v in item.values()):
            raise ValueError("invalid source")
        raw = item.get("url", "")
        try:
            parsed = urlsplit(raw)
            valid = (raw.startswith(("https://", "http://")) and parsed.hostname
                     and parsed.username is None and parsed.password is None
                     and (parsed.port is None or parsed.port > 0)
                     and not any(c.isspace() or ord(c) < 32 or c == "\\" for c in raw))
        except ValueError:
            valid = False
        if not valid:
            raise ValueError("invalid source URL")
    cleaned = clean_sources(items, body)
    if len(cleaned) != len(items):
        raise ValueError("source needs a title or a citation in body_md")
    return cleaned


def _edit_feed_unit(db, uid, args):
    patch = {key: args[key] for key in _EDITABLE if key in args}
    if not patch:
        raise ValueError("at least one feed field is required")
    for name, value in patch.items():
        if name != "sources" and (not isinstance(value, str) or not value.strip()):
            raise ValueError("invalid " + name)
    ensure(db)
    with db:
        # Read, validate and replace a single row under one write lock. Do not
        # re-publish it, reorder it or overwrite unrelated metadata.
        db.execute("BEGIN IMMEDIATE")
        unit = _feed_unit(db, uid)
        if not unit:
            raise ValueError("feed_item_not_found")
        if "sources" in patch:
            patch["sources"] = _checked_sources(patch["sources"], patch.get("body_md", unit["body_md"]))
        unit.update(patch)
        db.execute("""UPDATE feed_units SET title=?, summary=?, body_md=?, sources=?
                      WHERE id=? AND deleted=0""",
                   (unit["title"], unit["summary"], unit["body_md"], json.dumps(unit["sources"]), uid))
        return {"ok": True, **_feed_unit(db, uid)}


def feed_manage(db, args):
    """Manage existing feed items in this profile. Mutations set values, never toggle or append."""
    action = args.get("action") if isinstance(args, dict) else None
    if not isinstance(action, str) or action not in FEED_ACTIONS:
        raise ValueError("invalid action")
    if set(args) - {"action"} - FEED_ACTIONS[action]:
        raise ValueError("invalid fields for " + action)
    if action == "list":
        limit = args.get("limit", 20)
        if type(limit) is not int or not 1 <= limit <= 200:
            raise ValueError("invalid limit")
        return {"ok": True, **feed_list(db, limit)}
    uid = args.get("id")
    if type(uid) is not int or not 0 < uid <= 2**63 - 1:
        raise ValueError("invalid id")
    if action in ("update", "delete") and args.get("confirm") is not True:
        raise ValueError("explicit user confirmation required")
    if action == "get":
        unit = feed_get(db, uid)
        if not unit:
            raise ValueError("feed_item_not_found")
        return {"ok": True, **unit}
    if action == "seen":
        return {**feed_seen(db, uid, require_active=True), "id": uid, "seen": True}
    if action == "love":
        if type(args.get("loved")) is not bool:
            raise ValueError("invalid loved")
        return {**feed_love(db, uid, args["loved"], require_active=True), "id": uid}
    if action == "update":
        return _edit_feed_unit(db, uid, args)
    if action == "delete":
        return {**feed_delete(db, uid, require_active=True), "id": uid, "deleted": True}
    raise ValueError("invalid action")


def feed_brief_get(db):
    ensure(db)
    r = db.execute("SELECT value FROM kv WHERE key='feed_brief'").fetchone()
    if not r: return {"text": "", "edited": False, "updated_at": None}
    v = json.loads(r["value"]); return v

def feed_brief_put(db, text):
    ensure(db)
    v = {"text": text, "edited": True, "updated_at": _iso(time.time())}
    db.execute("INSERT INTO kv VALUES('feed_brief',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
               (json.dumps(v),)); db.commit()
    return {"changed": True, "brief": v, "generation": {"status": "not_triggered"}}


def feed_regenerate(db):
    """Provide an admission intent only. A record in plugin SQLite cannot schedule a native job."""
    return {"status": "not_triggered",
            **_intent("feed-generation", uuid.uuid4().hex,
                      "先读取 oneday_feed_brief，再按订阅偏好检索真实来源，用 oneday_feed_publish 发布动态。")}


def _intent(kind, ref_id, text):
    # No session exists yet: session_id stays null. The client creates a
    # real canonical session and prompt.submits this text into it; a
    # fabricated id here used to be persisted client-side as if real.
    # submission_id is DETERMINISTIC per intent (feed-{uid} / idea-{iid}):
    # a random suffix made every double-tap / retry a brand-new intent
    # that dispatched a second run (dispatch double-run). Same key
    # resubmitted returns the same admission server-side.
    return {"session_id": None, "run_id": None,
            "canonical": {"method": "prompt.submit",
                          "submission_id": f"{kind}-{ref_id}",
                          "text": text}}

def feed_discuss(db, uid):
    u = feed_get(db, uid)
    if not u: return None
    return _intent("feed", uid, f"讨论这条动态：{u.get('title','')}\n\n{u.get('body_md','')}")

# ---- ideas -----------------------------------------------------------------
def ideas_list(db, include_done=True, include_archive=False):
    ensure(db); now = time.time()
    db.execute("UPDATE ideas SET status='expired' WHERE status='active' AND expires_at IS NOT NULL AND expires_at<?", (now,))
    db.commit()
    rows = db.execute("SELECT * FROM ideas ORDER BY id DESC LIMIT 500").fetchall()
    out = []
    for r in rows:
        if not include_archive and r["status"] in ("dismissed", "expired"): continue
        if not include_done and r["status"] in ("done", "built"): continue
        out.append(_idea(r))
    return {"ideas": out}

def idea_create(db, body):
    ensure(db)
    rid = body.get("request_id") or uuid.uuid4().hex
    r = db.execute("SELECT * FROM ideas WHERE request_id=?", (rid,)).fetchone()
    if r:
        if r["source"] != body.get("source", "manual"):
            raise ValueError("request_id_conflict")
        return _idea(r)
    now = time.time()
    exp = body.get("expires_at")
    db.execute(
        "INSERT INTO ideas(request_id,title,body,why,status,source,category,goal_id,legacy_id,created_at,expires_at)"
        " VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(request_id) DO NOTHING",
        (rid, body.get("title", ""), body.get("body", ""), body.get("why"),
         "active", body.get("source", "manual"), body.get("category"),
         body.get("goal_id"), body.get("legacy_id"), now,
         exp if isinstance(exp, (int, float)) else (now + 14*86400 if body.get("source") == "generated" else None)))
    db.commit()
    row = db.execute("SELECT * FROM ideas WHERE request_id=?", (rid,)).fetchone()
    if row["source"] != body.get("source", "manual"):
        raise ValueError("request_id_conflict")
    return _idea(row)

def idea_patch(db, iid, body):
    ensure(db)
    allowed = {"status", "task_id", "result_goal_id", "result_board", "dismiss_reason", "title", "body", "category"}
    sets = {k: v for k, v in body.items() if k in allowed}
    if sets:
        db.execute(f"UPDATE ideas SET {','.join(k+'=?' for k in sets)} WHERE id=?",
                   (*sets.values(), iid)); db.commit()
    r = db.execute("SELECT * FROM ideas WHERE id=?", (iid,)).fetchone()
    return _idea(r) if r else None


def idea_delete(db, iid):
    ensure(db); db.execute("DELETE FROM ideas WHERE id=?", (iid,)); db.commit()
    return {"ok": True}

IDEA_ACTIONS = ("get", "update", "archive", "restore", "done", "delete")


def idea_manage(db, args):
    action, iid = args.get("action"), args.get("id")
    if action not in IDEA_ACTIONS or type(iid) is not int or not 0 < iid < 2**63:
        raise ValueError("invalid idea action or id")
    fields = {k: args[k] for k in ("title", "body", "category") if k in args}
    if set(args) - {"id", "action", "confirm"} - set(fields) or bool(fields) != (action == "update"):
        raise ValueError("invalid edit fields")
    if action != "get" and args.get("confirm") is not True:
        raise ValueError("explicit user confirmation required")
    for k, v in fields.items():
        if not isinstance(v, str) or not v.strip() or len(v) > (32000 if k == "body" else 256):
            raise ValueError("invalid " + k)
    ensure(db)
    record = db.execute("SELECT * FROM ideas WHERE id=?", (iid,)).fetchone()
    if not record:
        raise ValueError("idea_not_found")
    if action == "get":
        return _idea(record)
    if action == "delete":
        with db:
            deleted = db.execute("DELETE FROM ideas WHERE id=?", (iid,)).rowcount
            if deleted != 1:
                raise ValueError("idea_not_found")
        return {"id": iid, "deleted": True}
    if action == "restore" and record["expires_at"] is not None and record["expires_at"] < time.time():
        raise ValueError("idea_expired")
    if action != "update":
        fields["status"] = {"archive": "dismissed", "restore": "active", "done": "done"}[action]
    changed = idea_patch(db, iid, fields)
    if not changed:
        raise ValueError("idea_not_found")
    return changed


def idea_run(db, iid):
    ensure(db)
    r = db.execute("SELECT * FROM ideas WHERE id=?", (iid,)).fetchone()
    if not r: return None
    # built is marked by the client only after prompt.submit admission;
    # marking it here left failed dispatches looking done forever.
    return _intent("idea", iid, f"开工这个点子：{r['title']}\n\n{r['body'] or ''}")

# ---- approximate activity (0007 downgrade, labelled) -----------------------
def activity_record(db, kind, session_id=None, detail=None):
    ensure(db)
    db.execute("INSERT INTO activity(kind,session_id,detail,at) VALUES(?,?,?,?)",
               (kind, session_id, detail, time.time())); db.commit()
    return {"ok": True, "basis": "approximate"}


# ---- activity runs face (0007 replacement, approximate basis) --------------
# The exact per-run ledger needed run-lifecycle hooks in core (patch 0007).
# The plugin derives run-shaped records from the stock sessions/messages
# tables (one record per session that did tool work) and falls back to its
# own hook events when no sessions DB is readable. Status is inferred from
# ended_at, tool counts from messages; a turn lost to an abrupt disconnect
# may be missing or mislabelled. Labelled approximate, never exact.
def _activity_records(db):
    if __package__:
        from . import core as _core
    else:
        import core as _core
    conn = _core._sessions_conn()
    if conn is not None:
        try:
            cols = {r[1] for r in conn.execute("PRAGMA table_info(sessions)")}
            has_msgs = bool(conn.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='messages'"
            ).fetchone())
            ended = "ended_at" if "ended_at" in cols else "NULL"
            rows = conn.execute(
                f"SELECT id, started_at, {ended} AS ended_at FROM sessions "
                "ORDER BY started_at DESC LIMIT 500").fetchall()
            records, details = [], {}
            for r in rows:
                tools, events = [], []
                if has_msgs:
                    for m in conn.execute(
                            "SELECT role, tool_name, timestamp FROM messages "
                            "WHERE session_id=? ORDER BY timestamp", (r["id"],)):
                        if m["tool_name"]:
                            tools.append(m["tool_name"])
                            events.append({"kind": "tool.completed",
                                           "at": m["timestamp"] or r["started_at"],
                                           "tool_name": m["tool_name"],
                                           "count": None})
                if not tools:
                    continue
                updated = r["ended_at"] or (events[-1]["at"] if events else r["started_at"])
                rec = {"run_id": f"plugin:{r['id']}", "session_id": r["id"],
                       "status": "completed" if r["ended_at"] else "running",
                       "created_at": r["started_at"], "updated_at": updated,
                       "category": "tool", "tool_name": tools[0],
                       "tool_names": tools, "tool_count": len(tools),
                       "file_count": 0, "approval_count": 0}
                records.append(rec)
                details[rec["run_id"]] = {"run": rec, "events": events}
            if records:
                return records, details
        except Exception:
            pass
        finally:
            conn.close()
    ensure(db)
    groups = {}
    for e in db.execute("SELECT * FROM activity ORDER BY at"):
        key = e["session_id"] or f"event-{e['id']}"
        g = groups.setdefault(key, {"events": [], "tools": []})
        g["events"].append({"kind": e["kind"], "at": e["at"],
                            "tool_name": e["detail"] if e["kind"] == "tool" else None,
                            "count": None})
        if e["kind"] == "tool" and e["detail"]:
            g["tools"].append(e["detail"])
    records, details = [], {}
    for key, g in groups.items():
        ats = [e["at"] for e in g["events"]]
        rec = {"run_id": f"plugin:{key}", "session_id": key,
               "status": "completed", "created_at": min(ats),
               "updated_at": max(ats), "category": "tool",
               "tool_name": g["tools"][0] if g["tools"] else None,
               "tool_names": g["tools"], "tool_count": len(g["tools"]),
               "file_count": 0, "approval_count": 0}
        records.append(rec)
        details[rec["run_id"]] = {"run": rec, "events": g["events"]}
    records.sort(key=lambda r: r["updated_at"], reverse=True)
    return records, details

def activity_runs(db, cursor=None, limit=100):
    records, _ = _activity_records(db)
    limit = max(1, min(int(limit or 100), 200))
    try:
        offset = max(0, int(cursor)) if cursor else 0
    except (TypeError, ValueError):
        offset = 0
    page = records[offset:offset + limit]
    return {"basis": "approximate",
            "note": "plugin-derived from sessions/messages or hooks; not the exact run ledger",
            "items": page,
            "next_cursor": str(offset + limit) if offset + limit < len(records) else None}

def activity_run_detail(db, run_id):
    _, details = _activity_records(db)
    return details.get(run_id)
