import asyncio, importlib.util, io, json, os, re, sys, tempfile, unittest
from unittest.mock import patch
import uuid
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
_root = tempfile.TemporaryDirectory()
profile = Path(_root.name).resolve()
env = patch.dict(os.environ, {"HERMES_HOME": str(profile),
    "ONEDAY_PLUGIN_DATA_DIR": str(profile / "plugin-data"),
    "ONEDAY_FILES_ROOT": str(profile / "files"), "ONEDAY_PUSH_SEAL_KEY": "",
    "ONEDAY_PUSH_RELAY_URL": "", "ONEDAY_SESSIONS_DB": ""})
env.start()
(profile / "workspace").mkdir()
(profile / "files").mkdir()
import core

def setUpModule():
    # Register at module execution, not discovery. Otherwise an earlier module
    # can run these cleanups before any tests in this module execute.
    unittest.addModuleCleanup(_root.cleanup)
    unittest.addModuleCleanup(env.stop)

class CoreTest(unittest.TestCase):
    def setUp(self):
        self.db = core.connect()
        self.addCleanup(self.db.close)
    def test_aes256_known_vector(self):
        out = core._aes256_block(bytes(range(32)),
            bytes.fromhex("00112233445566778899aabbccddeeff"))
        self.assertEqual(out.hex(), "8ea2b7ca516745bfeafc49904b496089")
    def test_seal_roundtrip_and_tamper(self):
        key = bytes(range(32))
        env = core.aes_gcm_seal(key, b"title/body secret", b"inst-1")
        self.assertNotIn("secret", str(env))
        self.assertEqual(core.aes_gcm_open(key, env, b"inst-1"), b"title/body secret")
        env["ciphertext"] = env["ciphertext"][:-4] + "AAAA"
        with self.assertRaises(ValueError): core.aes_gcm_open(key, env, b"inst-1")
    def test_context_operations_bound(self):
        ctx = core.context()
        self.assertEqual(ctx["notFoundSemantics"], "pluginRequired")
        self.assertEqual(ctx["pluginVersion"], core.PLUGIN_VERSION)
        self.assertEqual(ctx["identifier"], "oneday")
        self.assertEqual(ctx["minAppVersion"], core.MIN_APP_VERSION)
        self.assertEqual(ctx["recommendedAppVersion"],
                         core.RECOMMENDED_APP_VERSION)
        self.assertEqual(ctx["compatibleHermes"], core.COMPATIBLE_HERMES)
        self.assertFalse(set(ctx["features"]) & set(ctx["unavailable"]))
        # plugin.yaml / dashboard manifest versions stay in sync with core.
        base = Path(__file__).resolve().parent.parent
        self.assertRegex(core.PLUGIN_VERSION, r"^[0-9]+\.[0-9]+\.[0-9]+$")
        self.assertIn(f'version: "{core.PLUGIN_VERSION}"', (base / "plugin.yaml").read_text().splitlines())
        import json as _json
        manifest = _json.loads((base / "dashboard/manifest.json").read_text())
        self.assertEqual(manifest["version"], core.PLUGIN_VERSION)
        self.assertIn("push", ctx["unavailable"])  # no relay configured in test
        self.assertTrue(all(op in ctx["operations"] for op in
                            ("push.register", "files.catalog", "avatar.get")))
    def test_receipts_and_notifications(self):
        self.assertEqual(core.list_notifications(self.db)["unread"], 0)
        core.receipts(self.db, [], ["a"], ["b"])
        self.assertEqual(core.receipts(self.db, ["a", "b", "c"], [], []),
                         {"read": ["a"], "removed": ["b"]})
    def test_avatar_and_push_registration(self):
        core.avatar_put(self.db, {"currentId": "x", "items": []})
        self.assertEqual(core.avatar_get(self.db)["currentId"], "x")
        r = core.push_register(self.db, "inst-1", {"device_token": "t"})
        self.assertTrue(r["registered"]); self.assertFalse(r["sender_available"])
        self.assertEqual(r["delivery_status"], "relay_not_configured")
        core.push_remove(self.db, "inst-1")
        row = self.db.execute(
            "SELECT revoked, device_token FROM push_devices "
            "WHERE installation='inst-1'").fetchone()
        self.assertEqual((row["revoked"], row["device_token"]), (1, None))
    def test_catalog_and_path_guard(self):
        p = Path(os.environ["ONEDAY_FILES_ROOT"]) / "a.txt"; p.write_text("hi")
        fid = core.catalog_register(self.db, "a.txt")
        page = core.catalog_list(self.db)
        self.assertEqual(page["data"][0]["file_id"], fid)
        self.assertIn("/api/plugins/oneday/files/download",
                      core.catalog_ticket(self.db, fid)["download_url"])
        with self.assertRaises(ValueError): core._safe_path("../escape")
    def test_analytics_estimate_basis(self):
        self.assertEqual(core.analytics_usage()["basis"], "estimate")

    def test_analytics_reads_sessions_aggregate(self):
        import sqlite3, time as _t
        path = Path(tempfile.mkdtemp()) / "state.db"
        conn = sqlite3.connect(path)
        conn.execute("CREATE TABLE sessions(id TEXT, model TEXT, "
                     "billing_provider TEXT, started_at REAL, ended_at REAL, "
                     "input_tokens INT, output_tokens INT, cache_read_tokens INT, "
                     "reasoning_tokens INT, estimated_cost_usd REAL, api_call_count INT)")
        now = _t.time()
        conn.executemany("INSERT INTO sessions VALUES(?,?,?,?,?,?,?,?,?,?,?)", [
            ("s1", "m-a", "p1", now - 3600, now - 3500, 100, 50, 10, 5, 0.5, 2),
            ("s2", "m-b", "p2", now - 7200, None, 200, 80, 0, 0, 1.0, 3),
            ("old", "m-a", "p1", now - 40 * 86400, now, 999, 999, 0, 0, 9.0, 9)])
        conn.execute("CREATE TABLE messages(session_id TEXT, role TEXT, "
                     "tool_name TEXT, timestamp REAL)")
        conn.executemany("INSERT INTO messages VALUES(?,?,?,?)", [
            ("s1", "tool", "search", now - 3550), ("s1", "tool", "read", now - 3540),
            ("s2", "tool", "search", now - 7100)])
        conn.commit(); conn.close()
        os.environ["ONEDAY_SESSIONS_DB"] = str(path)
        try:
            usage = core.analytics_usage(7, "Asia/Shanghai")
            self.assertEqual(usage["totals"]["total_input"], 300)
            self.assertEqual(usage["totals"]["total_sessions"], 2)
            self.assertEqual(usage["month_to_date"]["attribution"],
                             "session_started_at_estimate")
            models = core.analytics_models(7)["models"]
            self.assertEqual([m["model"] for m in models], ["m-b", "m-a"])
            import feed_ideas
            page = feed_ideas.activity_runs(self.db)
            self.assertEqual(page["basis"], "approximate")
            self.assertEqual(len(page["items"]), 2)
            detail = feed_ideas.activity_run_detail(self.db, "plugin:s1")
            self.assertEqual(detail["run"]["tool_count"], 2)
            self.assertEqual(len(detail["events"]), 2)
        finally:
            del os.environ["ONEDAY_SESSIONS_DB"]



class PluginApiImportTest(unittest.TestCase):
    def test_router_registers_all_operations(self):
        import types
        fastapi = types.ModuleType("fastapi")
        routes = []
        class APIRouter:
            def _reg(self, method, path):
                def deco(fn): routes.append((method, path)); return fn
                return deco
            def get(self, p): return self._reg("GET", p)
            def post(self, p): return self._reg("POST", p)
            def put(self, p): return self._reg("PUT", p)
            def delete(self, p): return self._reg("DELETE", p)
            def patch(self, p): return self._reg("PATCH", p)
        fastapi.APIRouter = APIRouter
        fastapi.Body = lambda *a, **k: None
        fastapi.Query = lambda *a, **k: None
        fastapi.HTTPException = type("HTTPException", (Exception,),
            {"__init__": lambda s, code, msg="": setattr(s, "code", code)})
        responses = types.ModuleType("fastapi.responses")
        responses.FileResponse = object
        fastapi.responses = responses
        modules = patch.dict(sys.modules, {"fastapi": fastapi, "fastapi.responses": responses})
        modules.start()
        self.addCleanup(modules.stop)
        import importlib.util
        spec = importlib.util.spec_from_file_location(
            "plugin_api", Path(__file__).resolve().parent.parent
            / "dashboard" / "plugin_api.py")
        mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
        self.assertEqual(len(routes), 41)
        status = asyncio.run(mod.status())
        self.assertEqual(status["version"], core.PLUGIN_VERSION)
        self.assertEqual(len(status["tools"]), 22)
        self.assertIn("oneday_feed_manage", status["tools"])
        with patch.object(mod.feed_ideas, "_start_brief_worker", return_value=True) as start:
            for bad in ({}, {"text": None}, {"text": 3}, {"text": "  "}):
                with self.assertRaises(fastapi.HTTPException):
                    asyncio.run(mod.feed_brief_put(bad))
            start.assert_not_called()
            saved = asyncio.run(mod.feed_brief_put({"text": "建筑"}))
            self.assertEqual(saved["brief"]["polish_state"], "pending")
            self.assertEqual(asyncio.run(mod.feed_brief()), saved["brief"])
            self.assertEqual(asyncio.run(mod.feed_brief_put({"text": ""}))["brief"]["polish_state"], "idle")
            start.assert_called_once()
        self.assertEqual(status["device_protocol"], 2)
        self.assertIn(("POST", "/computers/ssh-target"), routes)
        with patch.object(mod.ssh_storage, "_home", return_value=profile):
            with self.assertRaises(fastapi.HTTPException) as e:
                asyncio.run(mod.save_key({"profile_home": "other"}))
            self.assertEqual(e.exception.code, 409)
        device, claim = uuid.uuid4().hex, uuid.uuid4().hex
        self.assertEqual(asyncio.run(mod.device_list(device, "calendar")), {"requests": []})
        self.addCleanup(mod.db().close)
        req = mod.phase3.device_request_create(mod.db(), "calendar", {"installation":device})
        body = {"installation":device, "claim_id":claim}
        claimed = asyncio.run(mod.device_claim(req["request_id"], body))
        self.assertEqual(claimed["claim_id"], claim)
        with self.assertRaises(fastapi.HTTPException) as e:
            asyncio.run(mod.device_claim(req["request_id"], body))
        self.assertEqual(e.exception.code, 409)
        done = asyncio.run(mod.device_result(req["request_id"], {**body, "result":{"ok":True}}))
        self.assertEqual(done["status"], "done")
        self.assertNotIn("claim_id", done)
        self.assertEqual(len(set(routes)), len(routes))
        self.assertIn(("GET", "/context"), routes)
        # Session writes belong to the host gateway.
        self.assertFalse(any(path.startswith("/sessions/") for _, path in routes))
        # 整删的零调用/重复路由不许回潮
        for gone in (("GET", "/files"),
                     ("GET", "/push/devices/{installation}"),
                     ("POST", "/push/send"),
                     ("GET", "/activity"),
                     ("POST", "/cards/validate"),
                     ("POST", "/memory/import"),
                     ("POST", "/device/requests"),
                     ("GET", "/device/requests/{request_id}"),
                     ("POST", "/device/requests/{request_id}/cancel"),
                     ("POST", "/notifications/read"),
                     ("GET", "/feed/units/{uid}/why"),
                     ("POST", "/ideas/{iid}/dismiss")):
            self.assertNotIn(gone, routes)
        ops = core.context()["operations"]
        self.assertNotIn("sessions", core.context()["features"])
        self.assertFalse(any(op.startswith("sessions.") for op in ops))
        for gone_op in ("files.list", "push.status", "push.send",
                        "activity.list", "cards.validate",
                        "memory.import", "device.create", "device.get",
                        "device.cancel", "notifications.read",
                        "ideas.dismiss"):
            self.assertNotIn(gone_op, ops)
        self.assertNotIn("cards", core.context()["features"])

# --- phase 2 feed/ideas/activity ---
import feed_ideas  # noqa: E402
class FeedIdeasTest(unittest.TestCase):
    def test_feed_ideas_roundtrip(self):
        db = core.connect()
        self.addCleanup(db.close)
        u = feed_ideas.feed_publish(db, {"title": "t", "body_md": "see https://a.example/x",
            "sources": [{"title": "A", "url": "https://a.example/x"},
                        {"url": "https://invented.example/y"}]})
        assert [s["url"] for s in u["sources"]] == ["https://a.example/x"]  # invented dropped
        assert feed_ideas.feed_status(db)["manual_idea_capture"] is True
        # An intent is not a scheduler receipt.
        assert feed_ideas.feed_status(db)["generating"] is False
        retry = feed_ideas.feed_regenerate(db)
        assert retry["status"] == "not_triggered"
        assert retry["canonical"]["method"] == "prompt.submit"
        assert feed_ideas.feed_status(db)["generating"] is False
        feed_ideas.feed_publish(db, {"title": "t2", "body_md": "b"})
        assert feed_ideas.feed_status(db)["generating"] is False
        feed_ideas.feed_love(db, u["id"], True); feed_ideas.feed_seen(db, u["id"])
        assert feed_ideas.feed_get(db, u["id"])["loved"] is True
        d = feed_ideas.feed_discuss(db, u["id"])
        assert d["canonical"]["method"] == "prompt.submit" and d["run_id"] is None
        assert d["session_id"] is None and "session_id" not in d["canonical"]
        assert d["canonical"]["text"]
        # deterministic intent key: repeat discuss = same submission_id
        assert d["canonical"]["submission_id"] == f"feed-{u['id']}"
        d2 = feed_ideas.feed_discuss(db, u["id"])
        assert d2["canonical"]["submission_id"] == d["canonical"]["submission_id"]
        i1 = feed_ideas.idea_create(db, {"request_id": "r1", "title": "idea", "body": "b"})
        i2 = feed_ideas.idea_create(db, {"request_id": "r1", "title": "idea", "body": "b"})
        assert i1["id"] == i2["id"]  # idempotent
        run = feed_ideas.idea_run(db, i1["id"])
        assert run["canonical"]["submission_id"] == f"idea-{i1['id']}"
        run2 = feed_ideas.idea_run(db, i1["id"])
        assert run2["canonical"]["submission_id"] == run["canonical"]["submission_id"]
        assert run["session_id"] is None
        # intent alone must not mark built; client confirms after admission
        assert feed_ideas.ideas_list(db)["ideas"][0]["status"] == "active"
        assert feed_ideas.idea_patch(db, i1["id"], {"status": "built"})["status"] == "built"
        feed_ideas.activity_record(db, "tool", "s1", "search")
        act = feed_ideas.activity_runs(db)
        assert act["basis"] == "approximate" and act["items"]
        # brief 保存不触发、不假报 queued
        with patch.object(feed_ideas, "_start_brief_worker", return_value=True):
            put = feed_ideas.feed_brief_put(db, "多看科技")
        assert put["generation"]["status"] == "not_triggered"
        assert feed_ideas.feed_brief_get(db)["text"] == "多看科技"
        assert "feed" in core.context()["features"] and "ideas" in core.context()["features"]

class Phase3Test(unittest.TestCase):
    def setUp(self):
        self.db = core.connect()
        self.addCleanup(self.db.close)
        import phase3
        self.p3 = phase3
    def test_connection_and_static_preview_contract(self):
        import phase3
        def emit(kind, **fields):
            return phase3.card_fence({"kind": kind, "id": "test", "data": fields})
        self.assertIn("connect", emit("connect", service="资料", permission_summary="查看",
                                      auth_url="https://example.com/auth"))
        self.assertIn("html_ref", emit("html_ref", delivery_id="a" * 64))
        self.assertIn("<p>", emit("html", html="<p>日程</p>"))
        for url in ["javascript:alert(1)", "https://example.com@host.cn", "http://example.com",
                    "https://127.0.0.1", "https://example.org/?access_token=x"]:
            with self.assertRaises(ValueError):
                emit("connect", service="资料", permission_summary="查看", auth_url=url)
        for html in ["<form></form>", "<script>x()</script>", "<p onclick='go()'>", "<iframe>"]:
            with self.assertRaises(ValueError):
                emit("html", html=html)
        with self.assertRaises(ValueError):
            emit("html_ref", delivery_id="../../test.html")

    def test_card_fence_validation(self):
        fence = self.p3.card_fence(
            {"id": "c1", "kind": "file",
             "data": {"delivery_id": "a1" * 32, "name": "a.pdf"}})
        self.assertIn("```oneday-card", fence)
        self.assertIn("a1" * 32, fence)
        # legacy dlv_ delivery_id also resolves client-side
        self.p3.card_fence(
            {"id": "c2", "kind": "file",
             "data": {"delivery_id": "dlv_0123456789abcdef0123"}})
        for bad in ({"id": "x", "kind": "options", "data": {}},
                    {"id": "x", "kind": "connect", "data": {}},
                    {"id": "x", "kind": "list",
                     "data": {"url": "javascript:alert(1)"}},
                    # file card without delivery_id: registering
                    # alone shows no card, fence must carry the sha
                    {"id": "x", "kind": "file", "data": {"name": "a.pdf"}},
                    {"id": "x", "kind": "file",
                     "data": {"delivery_id": "/opt/data/a.pdf"}},
                    {"id": "x", "kind": "file",
                     "data": {"delivery_id": "A1" * 32}}):
            with self.assertRaises(ValueError):
                self.p3.card_fence(bad)
    def test_memory_crud_idempotent_by_id(self):
        e = self.p3.memory_create(self.db, "memory", "likes tea")
        self.assertEqual(self.p3.memory_get(self.db, e["id"])["content"],
                         "likes tea")
        self.p3.memory_create(self.db, "user", "name", entry_id="m1")
        self.p3.memory_create(self.db, "user", "name", entry_id="m1")
        self.assertEqual(
            len(self.p3.memory_list(self.db, "user")["entries"]), 1)
        self.p3.memory_delete(self.db, e["id"])
        self.assertIsNone(self.p3.memory_get(self.db, e["id"]))
    def test_device_lease_wait_claim_result_idempotent(self):
        dev, other, claim, bad = [uuid.uuid4().hex for _ in range(4)]
        p, db = self.p3, self.db
        for d in (dev, other):
            p.device_request_list(db, d, ["location"])
        with self.assertRaisesRegex(ValueError, "choose_installation"):
            p.device_request_create(db, "location", {})
        req = p.device_request_create(db, "location", {"installation":dev})
        rid = req["request_id"]
        self.assertEqual(req["status"], "waiting")
        self.assertEqual(p.device_request_list(db, other, ["location"])["requests"], [])
        self.assertIsNone(p.device_request_claim(db, rid, other, claim))
        claimed = p.device_request_claim(db, rid, dev, claim)
        self.assertEqual(claimed["status"], "claimed")
        self.assertIsNone(p.device_request_claim(db, rid, dev, bad))
        self.assertIsNone(p.device_request_result(db, rid, dev, bad, {"ok": True}))
        self.assertIsNone(p.device_request_result(db, rid, other, claim, {"ok": True}))
        done = p.device_request_result(db, rid, dev, claim, {"ok": True, "lat": 1})
        again = p.device_request_result(db, rid, dev, claim, {"ok": True, "lat": 2})
        self.assertEqual(done["result"], {"ok": True, "lat": 1})
        self.assertEqual(again["result"], done["result"])
        with self.assertRaises(ValueError):
            p.device_request_create(db, "camera", {})

    def test_grants_and_write_idempotency(self):
        dev, claim = uuid.uuid4().hex, uuid.uuid4().hex
        p, db = self.p3, self.db
        p.device_request_list(db, dev, ["reminders"])
        create = {"installation": dev, "action": "create", "title": "tea",
                  "idempotency_key": "take-tea", "confirm": True}
        with self.assertRaisesRegex(ValueError, "grant_required"):
            p.device_request_create(db, "reminders", create)
        p.device_request_list(db, dev, ["reminders_write"])
        for key in ("idempotency_key", "confirm", "title"):
            with self.assertRaises(ValueError):
                p.device_request_create(db, "reminders", {k:v for k,v in create.items() if k!=key})
        req = p.device_request_create(db, "reminders", create)
        self.assertEqual(p.device_request_create(db, "reminders", create), req)
        with self.assertRaisesRegex(ValueError, "idempotency_key_conflict"):
            p.device_request_create(db, "reminders", {**create, "title":"other"})
        self.assertNotIn("confirm", req["params"])
        self.assertEqual(p.device_request_list(db, dev, [])["requests"], [])
        rid = req["request_id"]
        self.assertIsNone(p.device_request_claim(db, rid, dev, claim))
        self.assertFalse(p.device_request_get(db, rid)["result"]["ok"])

    def test_interval_geocoding_and_expiry(self):
        dev = uuid.uuid4().hex
        p, db = self.p3, self.db
        p.device_request_list(db, dev, ["calendar", "location"])
        start = "2026-12-12T10:00:00+08:00"
        for end in ("2026-12-31T04:00:00Z", start, "2026-12-12", "tomorrow"):
            with self.assertRaises(ValueError):
                p.device_request_create(db, "calendar", {"installation":dev, "start":start, "end":end})
        with self.assertRaises(ValueError):
            p.device_request_create(db, "location", {"installation":dev, "action":"geocode", "latitude":31})
        req = p.device_request_create(db, "location",
                {"installation":dev, "action":"geocode", "address":"杭州"})
        with patch.object(p.time, "time", return_value=req["expires_at"]+1):
            self.assertIsNone(p.device_request_claim(db, req["request_id"], dev, uuid.uuid4().hex))
            self.assertEqual(p.device_request_get(db, req["request_id"])["status"], "expired")

class Route3ProducerTest(unittest.TestCase):
    def setUp(self):
        self.db = core.connect()
        self.addCleanup(self.db.close)
    def test_avatar_intent_builds_full_state(self):
        state = core.avatar_put(self.db, {"kind": "preset", "preset_id": "cat"})
        self.assertEqual(state["items"][0]["presetId"], "cat")
        self.assertEqual(state["currentId"], state["items"][0]["id"])
        state2 = core.avatar_put(self.db, {"kind": "image", "sha256": "ab" * 32})
        self.assertEqual(state2["items"][0]["id"], "img-" + "ab" * 32)
        self.assertGreaterEqual(len(state2["items"]), 2)
        self.assertFalse(state2["items"][1]["current"])
        self.assertEqual(core.avatar_get(self.db)["currentId"],
                         state2["currentId"])
    def test_avatar_get_repairs_intent_row(self):
        import json as _json
        self.db.execute(
            "INSERT INTO kv VALUES('avatar_state',?) ON CONFLICT(key) "
            "DO UPDATE SET value=excluded.value",
            (_json.dumps({"kind": "preset", "preset_id": "dog"}),))
        self.db.commit()
        self.assertEqual(core.avatar_get(self.db)["items"][0]["presetId"], "dog")
    def test_deliver_file_registers_catalog_and_notification(self):
        src = profile / "workspace" / "report.txt"
        src.write_text("delivered-bytes")
        out = core.deliver_file(self.db, str(src))
        self.assertTrue(out["delivered"])
        self.assertEqual(out["delivery_id"], out["sha256"])
        self.assertIn("oneday_post_card", out["next_step"])
        self.assertEqual(core.catalog_list(self.db)["data"][0]["file_id"],
                         out["file_id"])
        # the sequence the agent is told to run must validate
        import phase3
        fence = phase3.card_fence(
            {"id": "file-" + out["sha256"], "kind": "file",
             "title": out["file_name"],
             "data": {"delivery_id": out["sha256"],
                      "name": out["file_name"]}})
        self.assertIn(out["sha256"], fence)
        ticket = core.catalog_ticket(self.db, out["sha256"])
        self.assertIn("ticket=" + out["sha256"], ticket["download_url"])
        notes = core.list_notifications(self.db)
        self.assertGreaterEqual(notes["unread"], 1)
        self.assertEqual(notes["notifications"][0]["kind"], "file")
        missing = core.deliver_file(self.db, "/no/such/file.txt")
        self.assertFalse(missing["delivered"])
    def test_push_send_records_notification_without_relay(self):
        before = core.list_notifications(self.db)["unread"]
        out = core.push_send(self.db, "标题", "正文")
        self.assertFalse(out["sent"]); self.assertTrue(out["recorded"])
        self.assertEqual(core.list_notifications(self.db)["unread"], before + 1)

class SweepDeleteTest(unittest.TestCase):
    def setUp(self):
        self.db = core.connect()
        self.addCleanup(self.db.close)
    def test_notifications_no_read_at_unread_via_receipts(self):
        cols = {r[1] for r in self.db.execute(
            "PRAGMA table_info(notifications)")}
        self.assertNotIn("read_at", cols)
        before = core.list_notifications(self.db)["unread"]
        nid = core.notify(self.db, "push", "t", "b")
        self.assertEqual(core.list_notifications(self.db)["unread"],
                         before + 1)
        core.receipts(self.db, [], [f"hub:{nid}"], [])
        self.assertEqual(core.list_notifications(self.db)["unread"], before)
    def test_plugin_yaml_declares_all_registered_tools(self):
        yaml_text = (Path(__file__).resolve().parent.parent
                     / "plugin.yaml").read_text()
        for tool in ("oneday_push_send", "oneday_feed_publish", "oneday_feed_manage",
                     "oneday_idea_propose", "oneday_post_card",
                     "oneday_device_location", "oneday_device_calendar",
                     "oneday_device_reminders", "oneday_device_appearance",
                     "oneday_memory_list", "oneday_memory_save",
                     "oneday_deliver_file", "oneday_feed_brief"):
            self.assertIn(f"- {tool}", yaml_text)

class HodieContracts(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.home = Path(root.name).resolve()
        env = patch.dict(os.environ, {"HERMES_HOME":str(self.home),
            "ONEDAY_FILES_ROOT":"", "ONEDAY_PLUGIN_DATA_DIR":""})
        env.start()
        self.addCleanup(env.stop)
        self.db = core.connect()
        self.addCleanup(self.db.close)

    def test_computers_are_whitelisted_and_profile_scoped(self):
        base = self.home / "workspace" / "oneday"
        base.mkdir(parents=True)
        private = "secret.example.org"
        record = {"id":"vps_ssh-123", "provider":"vps_ssh", "name":"书房", "configured":True,
                  "host":private, "meta":{"username":private, "password":private}}
        inventory = base / "computers.json"
        inventory.write_text(json.dumps([record, {"provider":"invalid", "id":"bad"}]))
        current = base / "computer-selection.json"
        current.write_text(json.dumps({"selected_id":record["id"], "version":1}))
        result = core.computers()
        self.assertEqual(result["configured_count"], 2)
        self.assertEqual(result["configured_external_count"], 1)
        self.assertEqual(result["selected_id"], record["id"])
        self.assertNotIn(private, json.dumps(result))
        self.assertEqual(set(result["computers"][1]),
            {"name", "id", "provider", "configured", "selected", "capabilities"})
        current.write_text('{"selected_id":"gone"}')
        self.assertIsNone(core.computers()["selected_id"])
        with patch.dict(os.environ, {"HERMES_HOME":str(self.home/"other")}):
            self.assertEqual(len(core.computers()["computers"]), 1)
        current.unlink()
        current.symlink_to(inventory)
        self.assertFalse(core.computers()["ok"])

    def test_private_delivery_refused(self):
        root = self.home / "workspace"
        root.mkdir()
        key = self.home / "vault" / "private"
        key.parent.mkdir()
        key.write_text("synthetic")
        (root/"alias").symlink_to(key)
        (root/"fake").write_text("-----BEGIN OPENSSH PRIVATE KEY-----")
        for path in (str(key), "../vault/private", "alias", "fake"):
            self.assertFalse(core.deliver_file(self.db, path)["delivered"])

    def test_push_relay_receipts_and_single_target(self):
        import base64
        key = bytes(range(32))
        for installation in ("phone-a", "phone-b"):
            core.push_register(self.db, installation, {"device_token":"synthetic"})
        self.assertFalse(core.push_send(self.db, "title", "secret")["recorded"])
        self.assertFalse(core.push_send(self.db, "title", "secret", "other")["recorded"])
        def relay(request, timeout):
            packet = json.loads(request.data)
            self.assertEqual(packet["installation"], "phone-b")
            self.assertNotIn(b"secret", request.data)
            payload = json.loads(core.aes_gcm_open(key, packet["envelope"], b"phone-b"))
            if request.full_url.endswith("/register"):
                self.assertEqual(payload["device_token"], "synthetic")
                value = {"registered": True}
            else:
                self.assertEqual(payload["body"], "secret")
                value = {"status":"delivered"}
            result = io.BytesIO(json.dumps(value).encode())
            result.status = 200
            return result
        with patch.dict(os.environ, {"ONEDAY_PUSH_RELAY_URL":"https://relay.invalid",
                    "ONEDAY_PUSH_SEAL_KEY":base64.b64encode(key).decode()}), \
             patch.object(core.urllib.request, "urlopen", side_effect=relay) as mock:
            result = core.push_send(self.db, "title", "secret", "phone-b")
            self.assertTrue(result["sent"])
            self.assertFalse(result["delivery_confirmed"])
            self.assertEqual(mock.call_count, 2)

    def test_feed_manage_edits_in_place_and_rejects_removed_ids(self):
        db = self.db
        with patch.object(feed_ideas, "_start_brief_worker", return_value=True):
            brief = feed_ideas.feed_brief_put(db, "技术周报")["brief"]
        first = feed_ideas.feed_publish(db, {"title": "第一条", "body_md": "原文", "category": "技术"})
        other = feed_ideas.feed_publish(db, {"title": "第二条", "body_md": "新文章"})
        uid = first["id"]

        def manage(action, **kwargs):
            return feed_ideas.feed_manage(db, {"action": action, **kwargs})

        self.assertEqual(manage("list", limit=1)["units"], [other])
        self.assertEqual(manage("get", id=uid), {"ok": True, **first})
        for _ in range(2):
            self.assertTrue(manage("seen", id=uid)["seen"])
        for loved in (True, True, False, False, True):
            self.assertIs(manage("love", id=uid, loved=loved)["loved"], loved)
            self.assertIs(feed_ideas.feed_get(db, uid)["loved"], loved)
        url = "https://news.example/report"
        fields = dict(title="新版", summary="摘要", body_md="原文见 " + url, sources=[{"url": url}])
        expected = {**first, **fields, "seen": True, "loved": True,
                    "sources": [{"url": url, "title": url}]}
        for _ in range(2):
            self.assertEqual(manage("update", id=uid, confirm=True, **fields),
                             {"ok": True, **expected})
        manage("update", id=uid, confirm=True, title="最终版")
        self.assertEqual(manage("list")["units"], [other, {**expected, "title": "最终版"}])
        self.assertEqual(feed_ideas.feed_status(db)["unread_notifications"], 1)
        self.assertTrue(manage("delete", id=uid, confirm=True)["deleted"])
        self.assertIsNone(feed_ideas.feed_get(db, uid))
        self.assertEqual(db.execute("SELECT deleted FROM feed_units WHERE id=?", (uid,)).fetchone()[0], 1)
        for missing in (uid, other["id"] + 1):
            for action, args in (("get", {}), ("seen", {}), ("love", {"loved": True}),
                                 ("update", {"confirm": True, "title": "x"}), ("delete", {"confirm": True})):
                with self.subTest(action=action, id=missing), self.assertRaisesRegex(ValueError, "feed_item_not_found"):
                    manage(action, id=missing, **args)
        self.assertEqual(manage("list")["units"], [other])
        self.assertEqual(feed_ideas.feed_brief_get(db), brief)
        self.assertEqual(db.execute("SELECT COUNT(*) FROM generation_runs").fetchone()[0], 2)

    def test_feed_images_roundtrip_confirm_and_source_consistency(self):
        db = self.db
        source = "https://news.example.org/report"
        article = {"title": "报道", "body_md": source, "sources": [{"url": source}]}
        first = {"url": "https://cdn.example.org/photo.jpg?w=800", "source_url": source}
        duplicate = {**first, "url": "https://CDN.example.org:443/photo.jpg?w=800"}
        second = {**first, "url": "https://cdn.example.org/photo-2?format=webp"}
        with patch("socket.getaddrinfo", side_effect=AssertionError("no DNS")), \
             patch("urllib.request.urlopen", side_effect=AssertionError("no fetch")):
            post = feed_ideas.feed_publish(db, {**article, "images": [first, duplicate, second]})
            uid = post["id"]
            self.assertEqual(post["images"], [first, second])
            self.assertEqual(feed_ideas.feed_get(db, uid), post)
            self.assertEqual(feed_ideas.feed_list(db)["units"], [post])
            update = {"action": "update", "id": uid, "confirm": True}
            other = "https://news.example.org/next"
            replacement = {"sources": [{"url": other}], "body_md": other}
            for patch_args in ({"images": [], "confirm": False}, replacement,
                               {"title": "勿写入", "images": [{**first, "source_url": source + "-suffix"}]}):
                with self.assertRaises(ValueError):
                    feed_ideas.feed_manage(db, {**update, **patch_args})
                self.assertFalse(db.in_transaction)
                self.assertEqual(feed_ideas.feed_get(db, uid), post)
            edited = feed_ideas.feed_manage(db, {**update, "summary": "摘要"})
            self.assertEqual(edited["images"], [first, second])
            revised = {**second, "source_url": other}
            edited = feed_ideas.feed_manage(db, {**update, **replacement, "images": [revised]})
            self.assertEqual(edited["images"], [revised])
            self.assertEqual(edited["created_at"], post["created_at"])
            self.assertEqual(feed_ideas.feed_manage(db, {**update, "images": []})["images"], [])
            self.assertEqual(feed_ideas.feed_get(db, uid)["images"], [])
            self.assertEqual(db.execute("SELECT COUNT(*) FROM generation_runs").fetchone()[0], 1)

    def test_feed_images_reject_unsafe_links_and_invalid_payloads_before_publish(self):
        db = self.db
        source = "https://news.example.org/story"
        image = {"url": "https://cdn.example.org/cover.webp", "source_url": source}
        article = {"title": "封面", "body_md": source, "sources": [{"url": source}]}
        invalid = [None, "url", {}, ["url"], [{}], [{**image, "extra": True}], [image] * 4,
                   [{**image, "source_url": [source]}], [{**image, "source_url": source + "/"}],
                   [{"url": image["url"], "sourceUrl": source}]]
        links = ["http://cdn.example.org/a.jpg", "file:///tmp/image.jpg", "data:image/png;base64,x",
                 "https://localhost/a.jpg", "https://nas.local/a.jpg", "https://app.internal/a.jpg",
                 "https://10.0.0.1/a.jpg", "https://[::1]/a.jpg", "https://127.1/a.jpg",
                 "https://2130706433/a.jpg", "https://0x7f000001/a.jpg", "https://127.0.0.1.nip.io/a.jpg",
                 "https://cdn.example.org:8080/img", "https://u:p@cdn.example.org/a.jpg",
                 "https://cdn.example.org/a.jpg?access_token=example", "https://cdn.example.org/a.jpg?%73ig=test",
                 "https://cdn.example.org/a.jpg?X-Amz-Credential=example", "https://cdn.example.org/img%0a.png",
                 "https://cdn.example.org\\@127.0.0.1/img", "https://cdn.example.org/img\n",
                 "https://cdn.example.org/" + "a" * 2048]
        for link in links:
            invalid.append([{**image, "url": link}])
            with self.subTest(source=link), self.assertRaises(ValueError):
                feed_ideas.feed_publish(db, {**article, "body_md": link, "sources": [{"url": link}],
                                             "images": [{**image, "source_url": link}]})
        for link in ("https://cdn.example.org/", "https://cdn.example.org/article.html",
                     "https://cdn.example.org/asset.svg", "https://cdn.example.org/cover.jpg#part"):
            invalid.append([{**image, "url": link}])
        for images in invalid:
            with self.subTest(images=images), self.assertRaises(ValueError):
                feed_ideas.feed_publish(db, {**article, "images": images})
        with self.assertRaises(ValueError):
            feed_ideas.feed_publish(db, {**article, "sources": [], "images": [image]})
        self.assertEqual(feed_ideas.feed_list(db)["units"], [])
        self.assertEqual(db.execute("SELECT COUNT(*) FROM generation_runs").fetchone()[0], 0)

    def test_feed_images_read_legacy_source_and_suppress_unsafe_rows_without_rewriting(self):
        source = "https://news.example.org/report"
        db = self.db
        uid = feed_ideas.feed_publish(db, {"title": "旧动态", "body_md": source,
                                           "sources": [{"url": source}]})["id"]
        url = "https://cdn.example.org/logo.png"
        old = json.dumps([{"url": url, "sourceUrl": source},
                          {"url": "https://localhost/x.jpg", "sourceUrl": source}])
        with db:
            db.execute("UPDATE feed_units SET images=? WHERE id=?", (old, uid))
        post = feed_ideas.feed_manage(db, {"action": "update", "confirm": True, "id": uid, "title": "新标题"})
        self.assertEqual(post["images"], [{"url": url, "source_url": source}])
        self.assertEqual(db.execute("SELECT images FROM feed_units WHERE id=?", (uid,)).fetchone()[0], old)
        with db:
            db.execute("UPDATE feed_units SET images='malformed' WHERE id=?", (uid,))
        self.assertEqual(feed_ideas.feed_list(db)["units"][0]["images"], [])

    def test_feed_manage_rejects_invalid_arguments_before_editing(self):
        db = self.db
        post = feed_ideas.feed_publish(db, {"title": "原题", "body_md": "原文"})
        uid = post["id"]
        update = {"action": "update", "id": uid, "title": "勿写入"}
        cases = [{}, {"action": "other"}, {"action": "list", "id": uid}, {"action": "get"},
                 {"action": "seen", "id": uid, "loved": False}, {"action": "love", "id": uid},
                 {"action": "love", "id": uid, "loved": 1}, {"action": "delete", "id": uid},
                 update, {"action": "update", "id": uid, "confirm": True}]
        cases.extend({"action": "list", "limit": limit} for limit in (0, 201, 1.0, True, "1"))
        cases.extend({"action": "seen", "id": item} for item in (0, -1, 1.0, True, "1", 2**63))
        for confirm in (False, 1, "true", None):
            cases.extend(({**update, "confirm": confirm}, {"action": "delete", "id": uid, "confirm": confirm}))
        for patch in ({"title": " "}, {"summary": []}, {"body_md": " "}, {"deleted": True}, {"loved": False}):
            cases.append({**update, "confirm": True, **patch})
        for sources in ([], "url", ["url"], [{}], [{"url": "file:///file"}], [{"url": "https://"}],
                        [{"url": "https://uncited.example"}], [{"url": "https://user@example.org", "title": "x"}],
                        [{"url": "https://example.org", "title": ""}]):
            cases.append({**update, "confirm": True, "sources": sources})
        for args in cases:
            with self.subTest(args=args), self.assertRaises(ValueError):
                feed_ideas.feed_manage(db, args)
            self.assertFalse(db.in_transaction)
            self.assertEqual(feed_ideas.feed_get(db, uid), post)

    def test_register_new_tools(self):
        base = Path(__file__).resolve().parents[1]
        spec = importlib.util.spec_from_file_location("hodie_test", base/"__init__.py")
        plugin = importlib.util.module_from_spec(spec)
        sys.modules["hodie_test"] = plugin
        self.addCleanup(sys.modules.pop, "hodie_test")
        spec.loader.exec_module(plugin)
        tools, hooks = {}, []
        class Ctx:
            def register_tool(self, **kw):
                tools[kw["name"]] = kw
            def register_hook(self, name, handler):
                hooks.append(name)
        plugin.register(Ctx())
        declared = set(re.findall(r"- (oneday_\w+)", (base / "plugin.yaml").read_text()))
        self.assertEqual(set(tools), declared)
        self.assertEqual(len(tools), 22)
        for name, tool in tools.items():
            self.assertEqual(set(tool["default_platforms"]), {"cli", "desktop", "api_server", "cron"}, name)
        self.assertIn("oneday_post_card", tools)
        self.assertEqual(len(hooks), 4)
        self.assertNotIn("ensure_named_job", (base / "__init__.py").read_text())

        def call(name, **args):
            raw = tools["oneday_" + name]["handler"](args)
            self.assertIsInstance(raw, str)
            return json.loads(raw)
        idea = call("idea_save", title="写书", request_id="seed")
        self.assertIsNone(idea["expires_at"])
        self.assertEqual(idea["source"], "manual")
        self.assertIsNotNone(call("idea_propose", title="做甜品")["expires_at"])
        self.assertFalse(call("idea_propose", title="做甜品", source="manual")["ok"])
        self.assertEqual(len(call("ideas_list")["ideas"]), 2)
        def manage(action, **args):
            return call("idea_manage", action=action, id=idea["id"], **args)
        self.assertEqual(manage("get")["title"], "写书")
        for action in ("delete", "archive", "restore", "done"):
            self.assertFalse(manage(action)["ok"])
        self.assertFalse(manage("update", title=" ", confirm=True)["ok"])
        self.assertFalse(manage("get", title="误改")["ok"])
        self.assertFalse(call("idea_manage", action="get", id=True)["ok"])
        self.assertEqual(manage("update", body="第一章", confirm=True)["body"], "第一章")
        self.assertEqual(manage("archive", confirm=True)["status"], "dismissed")
        self.assertEqual(len(call("ideas_list")["ideas"]), 1)
        self.assertEqual(manage("restore", confirm=True)["status"], "active")
        self.assertEqual(manage("done", confirm=True)["status"], "done")
        self.assertTrue(manage("delete", confirm=True)["deleted"])
        self.assertFalse(manage("get")["ok"])
        entry = call("memory_save", content="喜欢喝茶")
        self.assertFalse(call("memory_delete", id=entry["id"], confirm=False)["ok"])
        self.assertTrue(call("memory_delete", id=entry["id"], confirm=True)["deleted"])
        self.assertEqual(call("memory_list")["entries"], [])
        for name in core.FEED_TOOLS:
            self.assertIn("动态", tools[name]["description"])
            self.assertIn("feed", tools[name]["schema"]["description"])
        params = tools["oneday_feed_manage"]["schema"]["parameters"]
        self.assertEqual(params["required"], ["action"])
        self.assertEqual(set(params["properties"]["action"]["enum"]),
                         {"list", "get", "seen", "love", "update", "delete"})
        for name in ("oneday_feed_publish", "oneday_feed_manage"):
            images = tools[name]["schema"]["parameters"]["properties"]["images"]
            self.assertEqual(images["maxItems"], 3)
            self.assertEqual(set(images["items"]["required"]), {"url", "source_url"})
            self.assertFalse(images["items"]["additionalProperties"])
        post = call("feed_publish", title="标题", body_md="原文")
        self.assertEqual(call("feed_manage", action="list")["units"], [post])
        uid = post["id"]
        self.assertFalse(call("feed_manage", action="update", id=uid, body_md="修改")["ok"])
        self.assertFalse(call("feed_manage", action="love", id=uid, loved="false")["ok"])
        self.assertFalse(call("feed_manage", action="delete", id=uid, confirm=False)["ok"])
        self.assertEqual(call("feed_manage", action="get", id=uid)["body_md"], "原文")
        self.assertTrue(call("feed_manage", action="update", id=uid, body_md="修改", confirm=True)["ok"])
        self.assertTrue(call("feed_manage", action="delete", id=uid, confirm=True)["deleted"])
        self.assertEqual(call("feed_manage", action="get", id=uid)["error"], "feed_item_not_found")
        source = "https://news.example.org/item"
        image = {"url": "https://cdn.example.org/photo.jpg", "source_url": source}
        illustrated = call("feed_publish", title="图文", body_md=source, sources=[{"url": source}], images=[image])
        self.assertEqual(illustrated["images"], [image])
        self.assertFalse(call("feed_manage", action="update", id=illustrated["id"], images=[])["ok"])
        self.assertEqual(call("feed_manage", action="update", id=illustrated["id"], images=[],
                              confirm=True)["images"], [])
        text = "每天看技术新闻"
        self.assertFalse(call("feed_brief_update", text=text)["ok"])
        with patch.object(plugin.feed_ideas, "_start_brief_worker", return_value=True) as start:
            saved = call("feed_brief_update", text=text, confirm=True)
            self.assertTrue(saved["changed"])
            self.assertEqual(saved["brief"]["polish_state"], "pending")
            self.assertEqual(call("feed_brief")["text"], text)
            self.assertFalse(call("feed_brief_update", text="", confirm=False)["ok"])
            self.assertEqual(call("feed_brief_update", text="", confirm=True)["brief"]["raw_text"], "")
            start.assert_called_once()
        (self.home / "workspace").mkdir()
        (self.home / "workspace" / "file.md").write_text("ok")
        file = call("deliver_file", path="file.md")
        self.assertEqual(call("files_list")["data"][0]["file_id"], file["sha256"])
        self.assertNotIn(str(self.home), str(call("files_list")))
        fid = file["sha256"]
        rel = f"deliveries/{fid}/file.md"
        self.assertIsNone(core.catalog_download(self.db, "other", fid))
        self.assertEqual(core.catalog_download(self.db, rel, fid).read_text(), "ok")
        core.catalog_hide(self.db, fid)
        self.assertIsNone(core.catalog_download(self.db, rel, fid))


if __name__ == "__main__":
    unittest.main()
