"""Dashboard routes, mounted by the host at /api/plugins/oneday/ behind auth.
404 here = plugin not installed/enabled; clients map it to pluginRequired."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import core  # noqa: E402
import feed_ideas  # noqa: E402
import phase3  # noqa: E402
from fastapi import APIRouter, Body, HTTPException, Query  # noqa: E402
from fastapi.responses import FileResponse  # noqa: E402

router = APIRouter()
_db = None
def db():
    global _db
    if _db is None: _db = core.connect()
    return _db

@router.get("/context")  # operation context.get / feature context
async def get_context(): return core.context()

@router.get("/notifications")
async def notifications(limit: int = 50): return core.list_notifications(db(), limit)

@router.post("/notifications/read")
async def notifications_read(body: dict = Body(...)):
    return core.mark_read(db(), body.get("ids", []))

@router.post("/notifications/receipts")
async def notifications_receipts(body: dict = Body(...)):
    return core.receipts(db(), body.get("lookup", []), body.get("read", []),
                         body.get("removed", []))

@router.get("/analytics/usage")
async def analytics_usage(days: int = 7, calendar_tz: str | None = None):
    return core.analytics_usage(days, calendar_tz)

@router.get("/analytics/models")
async def analytics_models(days: int = 7): return core.analytics_models(days)

@router.get("/identity/avatar")
async def avatar_get():
    state = core.avatar_get(db())
    if state is None: raise HTTPException(404, "no avatar state")
    return state

@router.put("/identity/avatar")
async def avatar_put(body: dict = Body(...)):
    try: return core.avatar_put(db(), body)
    except ValueError as e: raise HTTPException(400, str(e))

@router.get("/files")
async def files(path: str = ""):
    try: return core.files_list(path)
    except ValueError: raise HTTPException(400, "bad path")

@router.get("/files/download")
async def files_download(path: str = Query(...), ticket: str | None = None):
    try: p = core._safe_path(path)
    except ValueError: raise HTTPException(400, "bad path")
    if not p.is_file(): raise HTTPException(404, "no such file")
    if ticket is not None:
        import hashlib
        if hashlib.sha256(p.read_bytes()).hexdigest() != ticket:
            raise HTTPException(403, "bad ticket")
    return FileResponse(p, filename=p.name)

@router.get("/files/catalog")
async def catalog(before: int | None = None): return core.catalog_list(db(), before)

@router.post("/files/catalog/{file_id}/ticket")
async def catalog_ticket(file_id: str):
    part = core.catalog_ticket(db(), file_id)
    if part is None: raise HTTPException(404, "no such catalog file")
    return part

@router.delete("/files/catalog/{file_id}")
async def catalog_hide(file_id: str): return core.catalog_hide(db(), file_id)

@router.put("/push/devices/{installation}")
async def push_register(installation: str, body: dict = Body(...)):
    return core.push_register(db(), installation, body)

@router.get("/push/devices/{installation}")
async def push_status(installation: str): return core.push_status(db(), installation)

@router.delete("/push/devices/{installation}")
async def push_remove(installation: str): return core.push_remove(db(), installation)

@router.post("/push/send")
async def push_send(body: dict = Body(...)):
    return core.push_send(db(), body.get("title", ""), body.get("body", ""),
                          body.get("installation"))


# ---- feed / ideas / activity (phase 2; canonical intent for discuss/run) ----
@router.get("/feed/status")
async def feed_status(): return feed_ideas.feed_status(db())
@router.get("/feed/units")
async def feed_units(limit: int = 50): return feed_ideas.feed_list(db(), limit)
@router.get("/feed/units/{uid}")
async def feed_unit(uid: int):
    u = feed_ideas.feed_get(db(), uid)
    if u is None: raise HTTPException(404, "no such unit")
    return u
@router.post("/feed/units/{uid}/seen")
async def feed_seen(uid: int): return feed_ideas.feed_seen(db(), uid)
@router.post("/feed/units/{uid}/love")
async def feed_love(uid: int, body: dict = Body(...)):
    return feed_ideas.feed_love(db(), uid, body.get("loved", True))
@router.delete("/feed/units/{uid}")
async def feed_delete(uid: int): return feed_ideas.feed_delete(db(), uid)
@router.get("/feed/units/{uid}/why")
async def feed_why(uid: int):
    u = feed_ideas.feed_get(db(), uid)
    if u is None: raise HTTPException(404, "no such unit")
    return {"why": u.get("why"), "sources": u.get("sources", [])}
@router.post("/feed/units/{uid}/discuss")
async def feed_discuss(uid: int):
    r = feed_ideas.feed_discuss(db(), uid)
    if r is None: raise HTTPException(404, "no such unit")
    return r
@router.get("/feed/brief")
async def feed_brief(): return feed_ideas.feed_brief_get(db())
@router.put("/feed/brief")
async def feed_brief_put(body: dict = Body(...)):
    return feed_ideas.feed_brief_put(db(), body.get("text", ""))
@router.post("/feed/regenerate")
async def feed_regenerate(): return feed_ideas.feed_regenerate(db())
@router.get("/ideas")
async def ideas(include_done: bool = True, include_archive: bool = False):
    return feed_ideas.ideas_list(db(), include_done, include_archive)
@router.post("/ideas")
async def idea_create(body: dict = Body(...)): return feed_ideas.idea_create(db(), body)
@router.patch("/ideas/{iid}")
async def idea_patch(iid: int, body: dict = Body(...)):
    r = feed_ideas.idea_patch(db(), iid, body)
    if r is None: raise HTTPException(404, "no such idea")
    return r
@router.post("/ideas/{iid}/dismiss")
async def idea_dismiss(iid: int, body: dict = Body(default={})):
    return feed_ideas.idea_dismiss(db(), iid, body.get("dismiss_reason"))
@router.delete("/ideas/{iid}")
async def idea_delete(iid: int): return feed_ideas.idea_delete(db(), iid)
@router.post("/ideas/{iid}/run")
async def idea_run(iid: int):
    r = feed_ideas.idea_run(db(), iid)
    if r is None: raise HTTPException(404, "no such idea")
    return r
@router.get("/activity")
async def activity(limit: int = 100): return feed_ideas.activity_list(db(), limit)
@router.get("/activity/runs")
async def activity_runs(cursor: str | None = None, limit: int = 100):
    return feed_ideas.activity_runs(db(), cursor, limit)
@router.get("/activity/runs/{run_id}")
async def activity_run_detail(run_id: str):
    r = feed_ideas.activity_run_detail(db(), run_id)
    if r is None: raise HTTPException(404, "no such activity run")
    return r

@router.post("/cards/validate")
async def card_validate(body: dict = Body(...)):
    try: return {"fence": phase3.card_fence(body)}
    except ValueError as e: raise HTTPException(422, str(e))
@router.get("/memory")
async def memory_list(target: str | None = None):
    return phase3.memory_list(db(), target)
@router.post("/memory")
async def memory_create(body: dict = Body(...)):
    try:
        return phase3.memory_create(db(), body.get("target", "memory"),
                                    body.get("content", ""), body.get("id"))
    except ValueError as e: raise HTTPException(422, str(e))
@router.post("/memory/import")
async def memory_import(body: dict = Body(...)):
    return phase3.memory_import(db(), body.get("entries", []))
@router.delete("/memory/{entry_id}")
async def memory_delete(entry_id: str):
    return phase3.memory_delete(db(), entry_id)
@router.post("/device/requests")
async def device_create(body: dict = Body(...)):
    try:
        return phase3.device_request_create(
            db(), body.get("tool", ""), body.get("params"),
            body.get("ttl_seconds", 300))
    except ValueError as e: raise HTTPException(422, str(e))
@router.get("/device/requests")
async def device_list(status: str = "waiting"):
    return phase3.device_request_list(db(), status)
@router.get("/device/requests/{request_id}")
async def device_get(request_id: str):
    r = phase3.device_request_get(db(), request_id)
    if r is None: raise HTTPException(404, "no such request")
    return r
@router.post("/device/requests/{request_id}/claim")
async def device_claim(request_id: str):
    r = phase3.device_request_claim(db(), request_id)
    if r is None: raise HTTPException(404, "no such request")
    return r
@router.post("/device/requests/{request_id}/result")
async def device_result(request_id: str, body: dict = Body(...)):
    r = phase3.device_request_result(db(), request_id, body)
    if r is None: raise HTTPException(404, "no such request")
    return r
@router.post("/device/requests/{request_id}/cancel")
async def device_cancel(request_id: str):
    r = phase3.device_request_cancel(db(), request_id)
    if r is None: raise HTTPException(404, "no such request")
    return r
