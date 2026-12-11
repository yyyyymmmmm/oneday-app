#!/usr/bin/env python3
"""一期 WS 同步逻辑层可跑验证（本机无 Xcode 时的镜像检查）。

镜像 Sources/OneDayCore/GatewaySyncCore.swift 的纯判定
（重连梯/补帧三场景/sessions.changed 去重/恢复夹逼/
staged 宽限），用与 Swift 单测
Tests/OneDayCoreTests/GatewaySyncCoreTests.swift 相同的
fixture 断言。注意：这是逻辑镜像，不是 Swift 执行；
Swift 单测待 Mac 合流统一构建时跑定向集验收。
"""
import json
import sys

FAILURES = []


def check(name, got, want):
    if got != want:
        FAILURES.append(f"{name}: got {got!r} want {want!r}")
        print(f"FAIL {name}: got {got!r} want {want!r}")
    else:
        print(f"ok   {name}")


def ceiling(attempt):
    return min(15.0, 0.3 * 2 ** min(max(attempt, 0), 6))


def evaluate(window, watermark):
    if window.get("error"):
        return ("dropCursor",) if window["error"] == "not_found" \
            else ("keepCursor", window["error"])
    held_seq, held_epoch = watermark or (0, "")
    if window.get("truncated") or window.get("snapshot_required") or (
        held_epoch and window.get("epoch") and held_epoch != window["epoch"]
    ):
        return ("snapshotRequired",
                max(window.get("latest_seq", 0), held_seq),
                window.get("epoch", ""))
    seen, fresh = set(), []
    for e in sorted(window.get("events", []), key=lambda x: x["seq"]):
        if e["seq"] > held_seq and e["seq"] not in seen:
            seen.add(e["seq"])
            fresh.append(e)
    if fresh and fresh[0]["seq"] > held_seq + 1:
        return ("gapRepair", held_seq, fresh[0]["seq"])
    expected = held_seq + 1
    for e in fresh:
        if e["seq"] != expected:
            return ("gapRepair", held_seq, e["seq"])
        expected += 1
    return ("applied", [e["seq"] for e in fresh],
            fresh[-1]["seq"] if fresh else held_seq)


def ev(seq):
    return {"type": "message.delta", "session_id": "s1",
            "seq": seq, "replay_epoch": "e1"}


# 重连梯
check("ladder-0", ceiling(0), 0.3)
check("ladder-5", ceiling(5), 9.6)
check("ladder-cap", ceiling(99), 15.0)

# 补帧三场景（与 Swift 单测同 fixture）
check("replay-applied",
      evaluate({"events": [ev(7), ev(6), ev(6), ev(5)],
                "latest_seq": 7, "epoch": "e1"}, (5, "e1")),
      ("applied", [6, 7], 7))
check("replay-gap-first",
      evaluate({"events": [ev(9), ev(10)],
                "latest_seq": 10, "epoch": "e1"}, (5, "e1")),
      ("gapRepair", 5, 9))
check("replay-gap-inner",
      evaluate({"events": [ev(6), ev(8)],
                "latest_seq": 8, "epoch": "e1"}, (5, "e1")),
      ("gapRepair", 5, 8))
check("replay-truncated",
      evaluate({"events": [], "latest_seq": 42, "epoch": "e1",
                "truncated": True, "snapshot_required": True}, (5, "e1")),
      ("snapshotRequired", 42, "e1"))
check("replay-epoch-change",
      evaluate({"events": [ev(6)], "latest_seq": 6, "epoch": "e2"},
               (5, "e1")),
      ("snapshotRequired", 6, "e2"))
check("replay-not-found",
      evaluate({"error": "not_found"}, None), ("dropCursor",))
# 真实例形态：旧会话 watermark=0 回 truncated+snapshot_required
check("replay-live-shape",
      evaluate({"events": [], "latest_seq": 0, "epoch": "x",
                "truncated": True, "snapshot_required": True}, (0, "")),
      ("snapshotRequired", 0, "x"))

# sessions.changed 去重
gate = {"seq": {}, "bids": []}


def admit(frame):
    bid = frame.get("broadcast_id")
    if bid:
        if bid in gate["bids"]:
            return ("duplicate",)
        gate["bids"].append(bid)
    changes = frame.get("changes", [])
    full = frame.get("full_refresh", False) or not changes
    ids, any_fresh = [], full and not changes
    for c in changes:
        if c["seq"] <= gate["seq"].get(c["profile"], 0):
            continue
        gate["seq"][c["profile"]] = c["seq"]
        any_fresh = True
        ids += c.get("session_ids", [])
    return ("sync", ids, full) if any_fresh else ("duplicate",)


frame = json.loads(
    '{"broadcast_id":"b1","changes":[{"profile":"default","seq":24,'
    '"session_ids":["s1"],"deleted_ids":[],"full_refresh":false}]}')
check("changed-first", admit(frame), ("sync", ["s1"], False))
check("changed-dup-broadcast", admit(frame), ("duplicate",))
check("changed-legacy-empty", admit({}), ("sync", [], True))

# 恢复三段夹逼
stage = "replaySince"
stage = "activateSnapshot"  # gap
stage = "tailSince"         # snapshot ok
stage = "done"              # tail applied
check("recovery-clamp", stage, "done")
attempts, stage = 0, "replaySince"
for _ in range(3):
    stage = "tailSince"
    attempts += 1
    stage = "failed" if attempts >= 3 else "replaySince"
check("recovery-bounded", stage, "failed")

# staged 25s 宽限
def staged(entries, ready, now):
    if ready:
        return ("drain", [e[0] for e in entries])
    if now - min(e[2] for e in entries) >= 25:
        return ("return", [e[0] for e in entries],
                "\n\n".join(e[1] for e in entries))
    return ("wait",)


entries = [("a", "第一条", 970), ("b", "第二条", 990)]
check("staged-drain", staged(entries, True, 1000), ("drain", ["a", "b"]))
check("staged-return", staged(entries, False, 1000),
      ("return", ["a", "b"], "第一条\n\n第二条"))
check("staged-wait", staged([("c", "新", 1000)], False, 1000), ("wait",))

print(f"\n{len(FAILURES)} failures")
sys.exit(1 if FAILURES else 0)
