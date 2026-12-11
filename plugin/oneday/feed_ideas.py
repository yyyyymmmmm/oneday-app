"""Feed + ideas + approximate activity, plugin-owned (phase 2 items 2/3/9).

Generation is agent-driven: a native cron job prompts an agent session which
calls the oneday_feed_publish / oneday_idea_propose tools; deterministic
link filtering lives here, not in the prompt. Storage is the plugin sqlite.
Discuss/run do NOT dispatch runs: they return a canonical intent
(session_id + submission_id + text) the client submits via prompt.submit,
so submission_id idempotency replaces the old reserved-session trick.
"""
from __future__ import annotations
import json, re, time, uuid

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
    return {"manual_idea_capture": True, "post_count": n, "generating": False,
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

def feed_seen(db, uid):
    ensure(db); db.execute("UPDATE feed_units SET seen=1 WHERE id=?", (uid,)); db.commit()
    return {"ok": True}

def feed_love(db, uid, loved):
    ensure(db); db.execute("UPDATE feed_units SET loved=? WHERE id=?", (1 if loved else 0, uid)); db.commit()
    return {"ok": True, "loved": bool(loved)}

def feed_delete(db, uid):
    ensure(db); db.execute("UPDATE feed_units SET deleted=1 WHERE id=?", (uid,)); db.commit()
    return {"ok": True}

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
    return {"changed": True, "brief": v, "generation": {"status": "queued_cron"}}

def feed_regenerate(db):
    """No in-plugin model call: generation is the native cron agent job.
    Recording the request keeps status honest instead of faking a run."""
    ensure(db); now = time.time()
    db.execute("INSERT INTO generation_runs(trigger_kind,status,started_at,finished_at,unit_id) VALUES('manual','queued_cron',?,?,NULL)",
               (now, now)); db.commit()
    return {"status": "queued_cron",
            "note": "native cron agent job publishes via oneday_feed_publish"}

def _intent(kind, ref_id, text):
    sid = f"oneday-{kind}-{ref_id}"
    return {"session_id": sid, "run_id": None,
            "canonical": {"method": "prompt.submit", "session_id": sid,
                          "submission_id": f"oneday-{kind}-{ref_id}-{uuid.uuid4().hex[:12]}",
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
        if not include_archive and r["status"] in ("dismissed", "expired") and not include_done: continue
        out.append(_idea(r))
    return {"ideas": out}

def idea_create(db, body):
    ensure(db)
    rid = body.get("request_id") or uuid.uuid4().hex
    r = db.execute("SELECT * FROM ideas WHERE request_id=?", (rid,)).fetchone()
    if r: return _idea(r)  # idempotent manual capture
    now = time.time()
    exp = body.get("expires_at")
    cur = db.execute(
        "INSERT INTO ideas(request_id,title,body,why,status,source,category,goal_id,legacy_id,created_at,expires_at)"
        " VALUES(?,?,?,?,?,?,?,?,?,?,?)",
        (rid, body.get("title", ""), body.get("body", ""), body.get("why"),
         "active", body.get("source", "manual"), body.get("category"),
         body.get("goal_id"), body.get("legacy_id"), now,
         exp if isinstance(exp, (int, float)) else (now + 14*86400 if body.get("source") == "generated" else None)))
    db.commit()
    return _idea(db.execute("SELECT * FROM ideas WHERE id=?", (cur.lastrowid,)).fetchone())

def idea_patch(db, iid, body):
    ensure(db)
    allowed = {"status", "task_id", "result_goal_id", "result_board", "dismiss_reason", "title", "body", "category"}
    sets = {k: v for k, v in body.items() if k in allowed}
    if sets:
        db.execute(f"UPDATE ideas SET {','.join(k+'=?' for k in sets)} WHERE id=?",
                   (*sets.values(), iid)); db.commit()
    r = db.execute("SELECT * FROM ideas WHERE id=?", (iid,)).fetchone()
    return _idea(r) if r else None

def idea_dismiss(db, iid, reason=None):
    return idea_patch(db, iid, {"status": "dismissed", "dismiss_reason": reason})

def idea_delete(db, iid):
    ensure(db); db.execute("DELETE FROM ideas WHERE id=?", (iid,)); db.commit()
    return {"ok": True}

def idea_run(db, iid):
    ensure(db)
    r = db.execute("SELECT * FROM ideas WHERE id=?", (iid,)).fetchone()
    if not r: return None
    idea_patch(db, iid, {"status": "built"})
    return _intent("idea", iid, f"开工这个点子：{r['title']}\n\n{r['body'] or ''}")

# ---- approximate activity (0007 downgrade, labelled) -----------------------
def activity_record(db, kind, session_id=None, detail=None):
    ensure(db)
    db.execute("INSERT INTO activity(kind,session_id,detail,at) VALUES(?,?,?,?)",
               (kind, session_id, detail, time.time())); db.commit()
    return {"ok": True, "basis": "approximate"}

def activity_list(db, limit=100):
    ensure(db)
    rows = db.execute("SELECT * FROM activity ORDER BY id DESC LIMIT ?", (limit,)).fetchall()
    return {"basis": "approximate",
            "note": "hook-approximated ledger; a turn may be missing under abrupt disconnect",
            "events": [dict(r) for r in rows]}
