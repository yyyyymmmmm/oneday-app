"""Dashboard routes, mounted by the host at /api/plugins/oneday/ behind auth.
404 here = plugin not installed/enabled; clients map it to pluginRequired."""
import hashlib
import importlib.util
import sys
import threading
from pathlib import Path
from typing import Optional

from fastapi import APIRouter, Body, HTTPException, Query
from fastapi.responses import FileResponse


def _package():
    # Hermes imports dashboard entry points by path. Do not shadow other plugins' core.py.
    base = Path(__file__).resolve().parents[1]
    name = "_hodie_" + hashlib.sha256(str(base).encode()).hexdigest()[:16]
    spec = importlib.util.spec_from_file_location(name, base / "__init__.py")
    package = importlib.util.module_from_spec(spec)
    sys.modules[name] = package
    spec.loader.exec_module(package)
    return package


plugin = _package()
core, phase3, feed_ideas = plugin.core, plugin.phase3, plugin.feed_ideas
ssh_storage = importlib.import_module(plugin.__name__ + ".ssh_storage")
router = APIRouter()
_local = threading.local()


def db():
    # A dashboard may switch profiles in-process. Never reuse a different profile's connection.
    key = (core.home(), core._data_dir())
    if getattr(_local, "key", None) != key:
        if hasattr(_local, "conn"):
            _local.conn.close()
            del _local.key, _local.conn
        _local.conn = core.connect()
        _local.key = key
    return _local.conn


@router.get("/status")
async def status():
    names = sorted(tool["name"] for tool in plugin._tools())
    try:
        from tools.registry import registry
        registered = sorted(set(registry.get_tool_names_for_toolset("oneday")).intersection(names))
    except Exception:
        # A detached dashboard cannot attest the gateway's active registry.
        registered = []
    return {"ok": True, "id": "oneday", "product": "Hodie", "version": core.PLUGIN_VERSION,
            "dashboard_ready": True, "device_protocol": 2, "tools": names,
            "tool_registry_verified": bool(names) and registered == names,
            "registered_tools": registered}


def _identity(profile_home, fn, *args):
    try:
        if profile_home != str(ssh_storage._home()):
            raise HTTPException(409, "Profile changed")
        return fn(*args)
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(400, "SSH identity unavailable") from None


@router.post("/computers/ssh-key")
async def save_key(body: dict = Body(...)):
    return _identity(body.get("profile_home"), ssh_storage.save_key, body.get("id"), body.get("private_key"))


@router.get("/computers/ssh-key/{id}")
async def key_status(id: str, profile_home: str):
    return _identity(profile_home, ssh_storage.key_status, id)


@router.delete("/computers/ssh-key/{id}")
async def delete_key(id: str, profile_home: str):
    return _identity(profile_home, ssh_storage.delete_key, id)


@router.post("/computers/ssh-target")
async def save_target(body: dict = Body(...)):
    return _identity(body.get("profile_home"), ssh_storage.save_target, body.get("id"),
                     body.get("host"), body.get("port"), body.get("username"), body.get("public_key"))


@router.get("/context")  # operation context.get / feature context
async def get_context(): return core.context()

@router.get("/notifications")
async def notifications(limit: int = 50): return core.list_notifications(db(), limit)

@router.post("/notifications/receipts")
async def notifications_receipts(body: dict = Body(...)):
    return core.receipts(db(), body.get("lookup", []), body.get("read", []),
                         body.get("removed", []))

@router.get("/analytics/usage")
async def analytics_usage(days: int = 7, calendar_tz: Optional[str] = None):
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

@router.get("/files/download")
async def files_download(path: str = Query(...), ticket: str = Query(...)):
    try:
        artifact = core.catalog_download(db(), path, ticket)
    except ValueError:
        raise HTTPException(400, "bad path")
    if artifact is None:
        raise HTTPException(404, "catalog file unavailable")
    return FileResponse(artifact, filename=artifact.name)

@router.get("/files/catalog")
async def catalog(before: Optional[int] = None): return core.catalog_list(db(), before)

@router.post("/files/catalog/{file_id}/ticket")
async def catalog_ticket(file_id: str):
    part = core.catalog_ticket(db(), file_id)
    if part is None: raise HTTPException(404, "no such catalog file")
    return part

@router.delete("/files/catalog/{file_id}")
async def catalog_hide(file_id: str): return core.catalog_hide(db(), file_id)

@router.put("/push/devices/{installation}")
def push_register(installation: str, body: dict = Body(...)):
    return core.push_register(db(), installation, body)

@router.delete("/push/devices/{installation}")
async def push_remove(installation: str): return core.push_remove(db(), installation)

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
@router.post("/feed/units/{uid}/discuss")
async def feed_discuss(uid: int):
    r = feed_ideas.feed_discuss(db(), uid)
    if r is None: raise HTTPException(404, "no such unit")
    return r
@router.get("/feed/brief")
async def feed_brief(): return feed_ideas.feed_brief_get(db())
@router.put("/feed/brief")
async def feed_brief_put(body: dict = Body(...)):
    if not isinstance(body.get("text"), str):
        raise HTTPException(400, "text must be a string")
    try:
        return feed_ideas.feed_brief_put(db(), body["text"])
    except ValueError:
        raise HTTPException(400, "invalid feed preferences") from None
@router.post("/feed/regenerate")
async def feed_regenerate(): return feed_ideas.feed_regenerate(db())
@router.get("/ideas")
async def ideas(include_done: bool = True, include_archive: bool = False):
    return feed_ideas.ideas_list(db(), include_done, include_archive)
@router.post("/ideas")
async def idea_create(body: dict = Body(...)):
    try:
        return feed_ideas.idea_create(db(), body)
    except ValueError as e:
        raise HTTPException(409, str(e))
@router.patch("/ideas/{iid}")
async def idea_patch(iid: int, body: dict = Body(...)):
    r = feed_ideas.idea_patch(db(), iid, body)
    if r is None: raise HTTPException(404, "no such idea")
    return r
@router.delete("/ideas/{iid}")
async def idea_delete(iid: int): return feed_ideas.idea_delete(db(), iid)
@router.post("/ideas/{iid}/run")
async def idea_run(iid: int):
    r = feed_ideas.idea_run(db(), iid)
    if r is None: raise HTTPException(404, "no such idea")
    return r
@router.get("/activity/runs")
async def activity_runs(cursor: Optional[str] = None, limit: int = 100):
    return feed_ideas.activity_runs(db(), cursor, limit)
@router.get("/activity/runs/{run_id}")
async def activity_run_detail(run_id: str):
    r = feed_ideas.activity_run_detail(db(), run_id)
    if r is None: raise HTTPException(404, "no such activity run")
    return r

@router.get("/memory")
async def memory_list(target: Optional[str] = None):
    return phase3.memory_list(db(), target)
@router.post("/memory")
async def memory_create(body: dict = Body(...)):
    try:
        return phase3.memory_create(db(), body.get("target", "memory"),
                                    body.get("content", ""), body.get("id"))
    except ValueError as e: raise HTTPException(422, str(e))
@router.delete("/memory/{entry_id}")
async def memory_delete(entry_id: str):
    return phase3.memory_delete(db(), entry_id)
@router.get("/device/requests")
async def device_list(installation: str, grants: str, status: str = "waiting"):
    if status != "waiting":
        raise HTTPException(422, "Only waiting requests can be polled")
    try:
        return phase3.device_request_list(db(), installation, grants.split(","))
    except ValueError as e:
        raise HTTPException(422, str(e))


@router.post("/device/requests/{request_id}/claim")
async def device_claim(request_id: str, body: dict = Body(...)):
    try:
        result = phase3.device_request_claim(db(), request_id, body.get("installation"), body.get("claim_id"))
    except ValueError as e:
        raise HTTPException(422, str(e))
    if result is None:
        raise HTTPException(409, "Request unavailable")
    return result


@router.post("/device/requests/{request_id}/result")
async def device_result(request_id: str, body: dict = Body(...)):
    try:
        result = phase3.device_request_result(db(), request_id, body.get("installation"),
                                              body.get("claim_id"), body.get("result"))
    except ValueError as e:
        raise HTTPException(422, str(e))
    if result is None:
        raise HTTPException(409, "Claim unavailable")
    return result
