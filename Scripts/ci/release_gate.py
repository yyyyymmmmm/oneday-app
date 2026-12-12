#!/usr/bin/env python3
"""出包机器门（2026-12-12 治本机制节）。

只查能机器判定的事；真机路径逐项实测走
docs/lifecycle-acceptance-checklist.md 人工勾选，
本脚本查清单齐全性，不冒充真机已验。
用法: python3 Scripts/ci/release_gate.py [--strict]
--strict: 流式或落定消息未接入 ChatRowBuilder 时判红（合 main 前用）。
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STRICT = "--strict" in sys.argv
fails, warns = [], []


def read(p):
    f = ROOT / p
    return f.read_text(encoding="utf-8", errors="replace") if f.exists() else ""


# 1 版本号四处一致（ad8b2217 包戳停 347 教训）
proj = read("Project.swift")
vers = re.findall(r'"(?:MARKETING_VERSION|CFBundleShortVersionString)":\s*"([^"]+)"', proj)
builds = re.findall(r'"(?:CURRENT_PROJECT_VERSION|CFBundleVersion)":\s*"([^"]+)"', proj)
if len(set(vers)) != 1 or len(set(builds)) != 1 or not vers or not builds:
    fails.append(f"版本号不一致 marketing={vers} build={builds}")
else:
    print(f"OK 版本 {vers[0]}/{builds[0]} 四处一致")

# 2 真机路径清单齐全（缺项=不许出包）
checklist = read("docs/lifecycle-acceptance-checklist.md")
required = ["覆盖升级", "存量主线", "存量旁聊", "回复消失三查",
            "忙时 steer", "停止", "离线停泊", "附件", "动态生成",
            "个人待办", "假动作", "IPA 本体"]
missing = [k for k in required if k not in checklist]
if missing:
    fails.append(f"真机清单缺项 {missing}")
else:
    print(f"OK 真机清单 {len(required)} 项齐全（勾选靠人，脚本不冒充）")

# 3 假动作硬编码回潮扫描（sweep-b 同形态）
# migrated=true 有合法置位（PresetStore 本地已有文档），
# 不入扫描，防误报；generating/sender_available 恒假
# 是 sweep-b 实锤形态，入扫描。
fake_pats = [r'"generating":\s*False', r'"sender_available":\s*False']
for pat in fake_pats:
    for base in ("Sources", "plugin"):
        for f in (ROOT / base).rglob("*"):
            if f.suffix in (".swift", ".py") and "test" not in f.name.lower():
                if re.search(pat, f.read_text(encoding="utf-8", errors="replace")):
                    fails.append(f"假动作硬编码 {pat} @ {f.relative_to(ROOT)}")
print("OK 假动作硬编码扫描完成")

# 4 只统计行构建调用，排除注释和 isSilentTool 等辅助函数。
phases = set()
for p in (ROOT / "Sources/OneDayApp").rglob("*.swift"):
    source = re.sub(r"/\*.*?\*/|//[^\n]*", "", read(p), flags=re.S)
    phases.update(re.findall(
        r"\bChatRowBuilder\s*\.\s*rows\s*\([^)]*?\bphase\s*:\s*\.(live|settled)\b",
        source,
    ))
missing_phases = sorted({"live", "settled"} - phases)
if missing_phases:
    msg = f"App 缺少 ChatRowBuilder.rows 调用阶段 {missing_phases}"
    (fails if STRICT else warns).append(msg)
else:
    print("OK ChatRowBuilder.rows 已接入流式和落定消息")

# 5 文档僵尸：引用已删路径
for dead in ("Scripts/hermes-inbox", "DeviceSyncStore", "GrantsSettingsSection"):
    for f in (ROOT / "docs").rglob("*.md"):
        if dead in f.read_text(encoding="utf-8", errors="replace"):
            warns.append(f"文档引用已删 {dead} @ {f.relative_to(ROOT)}")

# 6 新消息只能通过受理与回执协议提交。升级读取本地待核对记录不属于网络请求。
# 只扫描正式代码，避免误报 MCP、房间成员等其他服务的入口。
retired_chat = re.compile(
    r'/(?:v1/(?:runs|chat/completions|approvals|oneday/deliveries)|api/(?:oneday-bridge|overview-bridge|box-bridge|write-gate|chat/file-upload))\b'
    r'|["\x27](?:client\.capabilities|session\.activate|api_first_turn)["\x27]'
    r'|\b(?:APIFirstTurn|BusyModeStore\.setBadge|BusyInputMode\.interrupt|FileLibraryPage|GrantsListResponse|GrantRevokeRequest|DeliveryImageVariant)\b'
)
retired_paths = []
for folder in ("Sources", "plugin"):
    for file in (ROOT / folder).rglob("*"):
        if file.suffix not in (".swift", ".py") or file.name.startswith("test_") or file.stem.endswith(("_test", "Tests")):
            continue
        for number, line in enumerate(read(file).splitlines(), 1):
            if line.lstrip().startswith(("//", "#", "*")):
                continue
            if retired_chat.search(line):
                retired_paths.append(f"{file.relative_to(ROOT)}:{number}")
if retired_paths:
    fails.append("检测到已退役的聊天或交付接口 " + ", ".join(retired_paths))
else:
    print("OK 未检出已退役的聊天、审核和交付入口")

for w in warns:
    print(f"WARN {w}")
for f_ in fails:
    print(f"FAIL {f_}")
print(f"release_gate: {'RED' if fails else 'GREEN'} "
      f"({len(fails)} fail / {len(warns)} warn)")
sys.exit(1 if fails else 0)
