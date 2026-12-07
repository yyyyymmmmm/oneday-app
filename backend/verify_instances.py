"""Exercise two disposable OneDay Hermes instances over real loopback HTTP.

Run with the Python environment used by backend/hermes. No containers, existing user
paths, provider credentials, live channels or external model calls are required.
"""

from __future__ import annotations

import asyncio
import base64
from contextlib import ExitStack
import http.client
from http.cookies import SimpleCookie
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
from unittest.mock import MagicMock, patch


SCRIPT = Path(__file__).resolve()
HERMES = SCRIPT.parent / "hermes"


async def serve_gateway():
    from gateway.config import PlatformConfig
    from gateway.platforms.api_server import APIServerAdapter

    config = PlatformConfig(enabled=True, extra={"host": "127.0.0.1", "port": int(os.environ["API_SERVER_PORT"])})
    gateway = APIServerAdapter(config)
    # Exercise the actual admission, tool callbacks, terminal status and HTTP
    # handlers without sending data to a model or invoking a real tool.
    def create_agent(**options):
        agent = MagicMock()
        def run_conversation(user_message, **_):
            if user_message == "activity-fixture":
                report = options["tool_progress_callback"]
                report("tool.started", "read_file", "private-preview", tool_call_id="fixture-call")
                report("tool.completed", "read_file", tool_call_id="fixture-call", result="private-result")
            return {"final_response": "fixture completed"}
        agent.run_conversation.side_effect = run_conversation
        return agent

    gateway._create_agent = create_agent
    if not await gateway.connect():
        raise RuntimeError("Gateway adapter failed to start")
    stopped = asyncio.Event()
    asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, stopped.set)
    try:
        await stopped.wait()
    finally:
        await gateway.disconnect()


def child(command, *args):
    sandbox = os.environ.get("ONEDAY_VERIFY_INSTANCE_HOME")
    if not sandbox or Path(sandbox) != Path(os.environ.get("HOME", "")) or (
        Path(os.environ.get("HERMES_HOME", "")) != Path(sandbox) / "data"
    ) or not (Path(sandbox) / ".oneday-test-instance").is_file():
        raise SystemExit("Run this script without arguments to create isolated instance homes.")
    sys.path.insert(0, str(HERMES))
    if command == "dashboard":
        from hermes_cli.plugins import discover_plugins
        discover_plugins()
        from hermes_cli.web_server import start_server
        start_server(host="127.0.0.1", port=int(os.environ["INSTANCE_PANEL_PORT"]), headless=True, open_browser=False)
    elif command == "gateway":
        asyncio.run(serve_gateway())
    elif command == "seed-usage":
        from hermes_constants import get_hermes_home
        from persistence.sqlite._holder import StoreHolder
        from persistence.sqlite.conversation._store.usage import record_auxiliary_usage, update_token_counts
        store = StoreHolder(get_hermes_home() / "state.db")
        try:
            update_token_counts(store, "private-session", input_tokens=9, output_tokens=6)
            record_auxiliary_usage(store, "private-session", "compression", input_tokens=3)
        finally:
            store.close()
    elif command == "pair":
        from gateway.pairing import PairingStore
        # Date only the fixture issuance, keeping the re-pair throttle and code TTL active.
        with patch("time.time", return_value=time.time() - int(args[0])):
            assert PairingStore().generate_code("telegram", "scratch-user")
    else:
        raise ValueError(command)


def request(port, path, *, cookie="", method="GET", body=None, expected=200):
    headers = {"Accept": "application/json", "Content-Type": "application/json"}
    if cookie:
        headers["Cookie"] = cookie
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
    try:
        conn.request(method, path, json.dumps(body).encode() if body is not None else None, headers)
        resp = conn.getresponse()
        raw = resp.read()
        if resp.status != expected:
            raise AssertionError(f"{method} {path} expected {expected}, received {resp.status}")
        data = json.loads(raw) if raw.startswith((b"{", b"[")) else raw
        return resp.getheaders(), data
    finally:
        conn.close()


def available_ports():
    # Reserve all four together so the OS allocates distinct listening addresses.
    with ExitStack() as stack:
        ports = []
        for _ in range(4):
            listener = stack.enter_context(socket.socket())
            listener.bind(("127.0.0.1", 0))
            ports.append(listener.getsockname()[1])
        return ports


class Instance:
    def __init__(self, root, name, dashboard, gateway):
        self.name = name
        self.home = root / name
        self.data = self.home / "data"
        (self.data / "workspace").mkdir(parents=True)
        (self.home / ".oneday-test-instance").touch()
        self.dashboard = dashboard
        self.gateway = gateway
        self.cookie = ""
        self.password = secrets.token_urlsafe(24)
        self.procs = []
        self.env = {
            "ONEDAY_VERIFY_INSTANCE_HOME": str(self.home),
            "HOME": str(self.home), "HERMES_HOME": str(self.data), "HERMES_RUNTIME_DIR": str(self.home / "runtime"),
            "PATH": os.defpath, "PYTHONUNBUFFERED": "1", "HERMES_SERVE_HEADLESS": "1",
            "API_SERVER_PORT": str(gateway), "INSTANCE_PANEL_PORT": str(dashboard),
            "HERMES_GATEWAY_URL": f"http://127.0.0.1:{gateway}",
            "HERMES_DASHBOARD_PUBLIC_URL": f"https://{name}.example.invalid",
            "HERMES_DASHBOARD_FILES_ROOT": str(self.data / "workspace"),
            "HERMES_DASHBOARD_BASIC_AUTH_USERNAME": "owner", "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD": self.password,
            "HERMES_DASHBOARD_BASIC_AUTH_SECRET": secrets.token_urlsafe(44),
            "HTTP_PROXY": "http://127.0.0.1:9", "HTTPS_PROXY": "http://127.0.0.1:9",
            "NO_PROXY": "127.0.0.1,localhost", "HERMES_DISABLE_TELEMETRY": "1",
        }

    def run_child(self, command, *args):
        subprocess.run([sys.executable, SCRIPT, command, *args], cwd=HERMES, env=self.env,
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, check=True)

    def start(self):
        for command in ("dashboard", "gateway"):
            with (self.home / f"{command}.log").open("ab") as log:
                proc = subprocess.Popen([sys.executable, SCRIPT, command], cwd=HERMES, env=self.env,
                                        stdin=subprocess.DEVNULL, stdout=log, stderr=log)
            self.procs.append(proc)
        for port, path in ((self.dashboard, "/api/auth/providers"), (self.gateway, "/health")):
            deadline = time.monotonic() + 45
            while time.monotonic() < deadline:
                if any(proc.poll() is not None for proc in self.procs):
                    raise RuntimeError(f"{self.name} service exited. Check Python dependencies in {HERMES}.")
                try:
                    request(port, path)
                    break
                except OSError:
                    time.sleep(.15)
            else:
                raise TimeoutError(f"{self.name} {path}")

    def stop(self):
        for proc in self.procs:
            if proc.poll() is None:
                proc.terminate()
        for proc in self.procs:
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        self.procs.clear()

    def login(self):
        headers, _ = request(self.dashboard, "/auth/password-login", method="POST",
                             body={"provider": "basic", "username": "owner", "password": self.password})
        jar = SimpleCookie()
        for name, value in headers:
            if name.lower() == "set-cookie":
                jar.load(value)
        assert "hermes_session_at" in jar
        self.cookie = "; ".join(f"{name}={m.value}" for name, m in jar.items())

    def panel(self, path, **kwargs):
        return request(self.dashboard, path, cookie=self.cookie, **kwargs)[1]

    def api(self, path, **kwargs):
        return request(self.gateway, path, cookie=self.cookie, **kwargs)[1]


def verify(a, b):
    for inst, other in ((a, b), (b, a)):
        inst.login()
        inst.panel("/api/auth/me")
        inst.api("/api/jobs")
        request(inst.gateway, "/api/jobs", expected=401)
        request(other.dashboard, "/api/auth/me", cookie=inst.cookie, expected=401)
        request(other.gateway, "/api/jobs", cookie=inst.cookie, expected=401)
        empty = inst.panel("/api/analytics/usage?calendar_tz=Asia%2FShanghai")
        assert empty["totals"]["total_sessions"] == empty["month_to_date"]["total_tokens"] == 0
        assert empty["month_to_date"]["attribution"] == "recorded_at"
        config = inst.panel("/api/config")
        schema = inst.panel("/api/config/schema")["fields"]
        for section, key in (("approvals", "mode"), ("terminal", "backend")):
            field = schema[section + "." + key]
            assert field["type"] == "select" and config[section][key] in field["options"]
        inst.api("/api/sessions", method="POST", body={"id": "private-session", "title": inst.name}, expected=201)
        data_url = "data:text/plain;base64," + base64.b64encode(inst.name.encode()).decode()
        inst.panel("/api/files/upload", method="POST", body={"path": "owner.txt", "data_url": data_url, "overwrite": False})
        for path in ("/api/cron/jobs", "/api/cron/blueprints", "/api/messaging/platforms",
                     "/api/notifications", "/api/files", "/api/local-models/status", "/api/model/auxiliary",
                     "/api/mcp/servers", "/api/mcp/catalog"):
            inst.panel(path)
        inst.api("/v1/models")
        model = "test-" + inst.name
        session = inst.api("/api/sessions", method="POST", expected=201,
                           body={"id": "locked-session", "source": "hermes_browser", "provider": "nous",
                                 "model": model, "require_model_lock": True})["session"]
        assert session["model"] == model
    print("PASS authenticated management routes and cross-instance rejection", flush=True)

    job = a.panel("/api/cron/jobs", method="POST", body={"name": "scratch", "prompt": "scratch", "schedule": "0 1 1 1 *"})
    path = "/api/cron/jobs/" + job["id"]
    b.panel(path, expected=404)
    assert a.panel(path + "/pause", method="POST")["state"] == "paused"
    assert a.panel(path + "/resume", method="POST")["state"] == "scheduled"
    a.panel(path, method="DELETE")
    a.panel(path, expected=404)

    for seconds_ago in (601, 0):
        a.run_child("pair", str(seconds_ago))
        pending = a.panel("/api/pairing")["pending"]
        other = b.panel("/api/pairing")
        assert other["pending"] == other["approved"] == []
        a.panel("/api/pairing/approve", method="POST", body={"platform": "telegram", "request_id": pending[0]["request_id"]})
        assert a.panel("/api/pairing")["approved"][0]["user_id"] == "scratch-user"
        a.panel("/api/pairing/revoke", method="POST", body={"platform": "telegram", "user_id": "scratch-user"})
        assert not a.panel("/api/pairing")["approved"]
    print("PASS cron lifecycle and channel pair, revoke, re-pair", flush=True)

    activity = "/v1/activity/runs"
    request(a.gateway, activity, expected=401)
    request(a.gateway, activity, cookie=b.cookie, expected=401)
    assert not a.api(activity)["items"]
    for message in ("plain-fixture", "activity-fixture"):
        run_id = a.api("/v1/runs", method="POST", body={"input": message}, expected=202)["run_id"]
        _, stream = request(a.gateway, "/v1/runs/" + run_id + "/events", cookie=a.cookie)
        assert b"run.completed" in stream
    first_cookie = a.cookie
    a.login()
    assert a.cookie != first_cookie
    def verify_activity():
        first = request(a.gateway, activity, cookie=first_cookie)[1]
        assert first == a.api(activity)
        assert [item["run_id"] for item in first["items"]] == [run_id]
        path = activity + "/" + run_id
        detail = request(a.gateway, path, cookie=first_cookie)[1]
        assert detail == a.api(path) and detail["run"]["status"] == "completed"
        wire = json.dumps(detail)
        assert "read_file" in wire and "private-preview" not in wire and "private-result" not in wire
        assert not b.api(activity)["items"]
        b.api(path, expected=404)
    verify_activity()
    a.run_child("seed-usage")
    usage = "/api/analytics/usage?calendar_tz=Asia%2FShanghai"
    for inst, total in ((a, 18), (b, 0)):
        assert inst.panel(usage)["month_to_date"]["total_tokens"] == total
    for inst in (a, b):
        inst.stop()
    for inst in (a, b):
        inst.start()
        inst.api("/api/jobs")
        assert inst.panel("/api/files/download?path=owner.txt") == inst.name.encode()
        session = inst.api("/api/sessions/locked-session")["session"]
        assert session["model"] == "test-" + inst.name
        assert session["has_model_config"] is True
    verify_activity()
    print("PASS two sessions read identical activity and tool detail across restart; other instance is empty", flush=True)
    for inst, total in ((a, 18), (b, 0)):
        inst.login()
        assert inst.panel(usage)["month_to_date"]["total_tokens"] == total
        inst.panel("/auth/logout", method="POST", expected=302)
        inst.api("/api/jobs", expected=401)
    print("PASS files, model locks and 18/0 tokens after restart, fresh login and logout", flush=True)


def main():
    if len(sys.argv) > 1:
        if sys.argv[1] in ("-h", "--help"):
            print(__doc__)
            return
        child(*sys.argv[1:])
        return
    if not (HERMES / "hermes_cli/web_server.py").is_file():
        raise SystemExit(f"Prepare the patched Hermes checkout in {HERMES} before running.")
    if not __debug__:
        raise SystemExit("Run without the -O flag so acceptance assertions are enabled.")
    with TemporaryDirectory(prefix="oneday-instances-") as folder, ExitStack() as cleanup:
        first_panel, first_gateway, second_panel, second_gateway = available_ports()
        a = Instance(Path(folder), "instance-a", first_panel, first_gateway)
        b = Instance(Path(folder), "instance-b", second_panel, second_gateway)
        for inst in (a, b):
            cleanup.callback(inst.stop)
            inst.start()
        verify(a, b)


if __name__ == "__main__":
    main()
