"""Dashboard routes, mounted by the host at /api/plugins/oneday/ behind auth.
404 here = plugin not installed/enabled; clients map it to pluginRequired."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import core  # noqa: E402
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
async def avatar_put(body: dict = Body(...)): return core.avatar_put(db(), body)

@router.get("/files")
async def files(path: str = ""):
    try: return core.files_list(path)
    except ValueError: raise HTTPException(400, "bad path")

@router.get("/files/download")
async def files_download(path: str = Query(...), ticket: str | None = None):
    try: p = core._safe_path(path)
    except ValueError: raise HTTPException(400, "bad path")
    if not p.is_file(): raise HTTPException(404, "no such file")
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
