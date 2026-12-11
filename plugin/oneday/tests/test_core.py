import os, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
os.environ["ONEDAY_PLUGIN_DATA_DIR"] = tempfile.mkdtemp()
os.environ["ONEDAY_FILES_ROOT"] = tempfile.mkdtemp()
import core

class CoreTest(unittest.TestCase):
    def setUp(self): self.db = core.connect()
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
        self.assertEqual(ctx["pluginVersion"], "0.2.0")
        self.assertEqual(ctx["identifier"],
                         "yyyyymmmmm/oneday-app/plugin/oneday")
        self.assertEqual(ctx["minAppVersion"], core.MIN_APP_VERSION)
        self.assertEqual(ctx["recommendedAppVersion"],
                         core.RECOMMENDED_APP_VERSION)
        self.assertEqual(ctx["compatibleHermes"], core.COMPATIBLE_HERMES)
        self.assertFalse(set(ctx["features"]) & set(ctx["unavailable"]))
        # plugin.yaml / dashboard manifest versions stay in sync with core.
        base = Path(__file__).resolve().parent.parent
        self.assertIn('version: "0.2.0"', (base / "plugin.yaml").read_text())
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

if __name__ == "__main__": unittest.main()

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
        responses.JSONResponse = object
        responses.StreamingResponse = object
        fastapi.responses = responses
        sys.modules["fastapi"] = fastapi
        sys.modules["fastapi.responses"] = responses
        import importlib.util
        spec = importlib.util.spec_from_file_location(
            "plugin_api", Path(__file__).resolve().parent.parent
            / "dashboard" / "plugin_api.py")
        mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
        self.assertEqual(len(routes), 37)
        self.assertIn(("GET", "/context"), routes)
        self.assertIn(("POST", "/sessions/{session_id}/chat/stream"), routes)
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
        u = feed_ideas.feed_publish(db, {"title": "t", "body_md": "see https://a.example/x",
            "sources": [{"title": "A", "url": "https://a.example/x"},
                        {"url": "https://invented.example/y"}]})
        assert [s["url"] for s in u["sources"]] == ["https://a.example/x"]  # invented dropped
        assert feed_ideas.feed_status(db)["manual_idea_capture"] is True
        # generating 真值：regenerate 受理后 True、发布后 False
        assert feed_ideas.feed_status(db)["generating"] is False
        feed_ideas.feed_regenerate(db)
        assert feed_ideas.feed_status(db)["generating"] is True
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
        put = feed_ideas.feed_brief_put(db, "多看科技")
        assert put["generation"]["status"] == "not_triggered"
        assert feed_ideas.feed_brief_get(db)["text"] == "多看科技"
        assert "feed" in core.context()["features"] and "ideas" in core.context()["features"]

class Phase3Test(unittest.TestCase):
    def setUp(self):
        self.db = core.connect()
        import phase3
        self.p3 = phase3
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
        req = self.p3.device_request_create(self.db, "location", {})
        self.assertEqual(req["status"], "waiting")
        claimed = self.p3.device_request_claim(
            self.db, req["request_id"])
        self.assertEqual(claimed["status"], "claimed")
        done = self.p3.device_request_result(
            self.db, req["request_id"], {"lat": 1})
        again = self.p3.device_request_result(
            self.db, req["request_id"], {"lat": 2})
        self.assertEqual(done["result"], {"lat": 1})
        self.assertEqual(again["result"], {"lat": 1})
        with self.assertRaises(ValueError):
            self.p3.device_request_create(self.db, "camera", {})

class Route3ProducerTest(unittest.TestCase):
    def setUp(self): self.db = core.connect()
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
        src = Path(tempfile.mkdtemp()) / "report.txt"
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

class FirstTurnTest(unittest.TestCase):
    def setUp(self): self.db = core.connect()
    def test_claim_lifecycle(self):
        self.assertEqual(core.first_turn_claim(self.db, "sub-1", "oneday-side-x"),
                         ("claimed", None))
        self.assertEqual(core.first_turn_claim(self.db, "sub-1", "oneday-side-x"),
                         ("running", None))
        self.assertEqual(core.first_turn_claim(self.db, "sub-1", "other"),
                         ("conflict", None))
        core.first_turn_finish(self.db, "sub-1", "pong")
        self.assertEqual(core.first_turn_claim(self.db, "sub-1", "oneday-side-x"),
                         ("completed", "pong"))
    def test_unknown_claim_parks_never_releases(self):
        core.first_turn_claim(self.db, "sub-2", "oneday-main-y")
        core.first_turn_unknown(self.db, "sub-2")
        # 同键只对账：恒 unknown，永不重新 claimed 跑第二遍
        self.assertEqual(core.first_turn_claim(self.db, "sub-2", "oneday-main-y"),
                         ("unknown", None))
        self.assertEqual(core.first_turn_claim(self.db, "sub-2", "other"),
                         ("conflict", None))
        # 泵迟到落终文后同键回放
        core.first_turn_finish(self.db, "sub-2", "late-pong")
        self.assertEqual(core.first_turn_claim(self.db, "sub-2", "oneday-main-y"),
                         ("completed", "late-pong"))
    def test_lease_expiry_marks_unknown_not_released(self):
        import time as _t
        core.first_turn_claim(self.db, "sub-3", "oneday-main-z")
        self.db.execute(
            "UPDATE api_first_turns SET updated_at=? WHERE submission_id='sub-3'",
            (_t.time() - core.FIRST_TURN_LEASE_SECONDS - 1,))
        self.db.commit()
        self.assertEqual(core.first_turn_claim(self.db, "sub-3", "oneday-main-z"),
                         ("unknown", None))
        row = self.db.execute(
            "SELECT status FROM api_first_turns WHERE submission_id='sub-3'"
        ).fetchone()
        self.assertEqual(row["status"], "unknown")
    def test_claim_atomic_across_connections(self):
        import sqlite3, threading
        path = str(Path(tempfile.mkdtemp()) / "claim.db")
        seed = sqlite3.connect(path); seed.row_factory = sqlite3.Row
        seed.execute("CREATE TABLE api_first_turns(submission_id TEXT "
                     "PRIMARY KEY, session_id TEXT, status TEXT, "
                     "content TEXT, created_at REAL, updated_at REAL)")
        seed.commit(); seed.close()
        results = []
        def claim():
            conn = sqlite3.connect(path, timeout=10)
            conn.row_factory = sqlite3.Row
            results.append(core.first_turn_claim(conn, "sub-race", "s1")[0])
            conn.close()
        threads = [threading.Thread(target=claim) for _ in range(8)]
        for th in threads: th.start()
        for th in threads: th.join()
        self.assertEqual(sorted(results), ["claimed"] + ["running"] * 7)
    def test_gateway_target_reads_profile_env(self):
        home = Path(tempfile.mkdtemp())
        (home / ".env").write_text("API_SERVER_KEY=profile-secret\n")
        old = {k: os.environ.get(k) for k in
               ("HERMES_HOME", "ONEDAY_GATEWAY_API_KEY", "ONEDAY_GATEWAY_API_URL",
                "API_SERVER_PORT", "API_SERVER_KEY")}
        try:
            os.environ["HERMES_HOME"] = str(home)
            for k in ("ONEDAY_GATEWAY_API_KEY", "ONEDAY_GATEWAY_API_URL",
                      "API_SERVER_PORT"):
                os.environ.pop(k, None)
            os.environ["API_SERVER_KEY"] = "stale-container-env"
            base, key = core.gateway_api_target()
            self.assertEqual(base, "http://127.0.0.1:8642")
            self.assertEqual(key, "profile-secret")
        finally:
            for k, v in old.items():
                if v is None: os.environ.pop(k, None)
                else: os.environ[k] = v


class SweepDeleteTest(unittest.TestCase):
    def setUp(self): self.db = core.connect()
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
        for tool in ("oneday_push_send", "oneday_feed_publish",
                     "oneday_idea_propose", "oneday_post_card",
                     "oneday_device_location", "oneday_device_calendar",
                     "oneday_device_reminders", "oneday_device_appearance",
                     "oneday_memory_list", "oneday_memory_save",
                     "oneday_deliver_file", "oneday_feed_brief"):
            self.assertIn(f"- {tool}", yaml_text)
    def test_ensure_named_job_failure_not_swallowed(self):
        import importlib.util, types
        base = Path(__file__).resolve().parent.parent
        pkg = types.ModuleType("oneday_pkg")
        pkg.__path__ = [str(base)]
        sys.modules["oneday_pkg"] = pkg
        for name in ("core", "feed_ideas", "phase3"):
            spec = importlib.util.spec_from_file_location(
                f"oneday_pkg.{name}", base / f"{name}.py")
            mod = importlib.util.module_from_spec(spec)
            sys.modules[f"oneday_pkg.{name}"] = mod
            spec.loader.exec_module(mod)
            setattr(pkg, name, mod)
        spec = importlib.util.spec_from_file_location(
            "oneday_pkg.__init__", base / "__init__.py")
        init = importlib.util.module_from_spec(spec)
        sys.modules["oneday_pkg.__init__"] = init
        spec.loader.exec_module(init)
        cron = types.ModuleType("cron")
        cron_api = types.ModuleType("cron.plugin_api")
        def boom(*a, **k): raise RuntimeError("cron down")
        cron_api.ensure_named_job = boom
        cron.plugin_api = cron_api
        sys.modules["cron"] = cron
        sys.modules["cron.plugin_api"] = cron_api
        class Ctx:
            def register_tool(self, **kw): pass
            def register_hook(self, *a): pass
        with self.assertLogs(init.log, level="ERROR") as logs:
            init.register(Ctx())
        self.assertTrue(any("ensure_named_job" in m for m in logs.output))
