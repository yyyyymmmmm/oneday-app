#!/usr/bin/env python3
"""Generate or verify the native Hermes call-site index without a Swift toolchain."""
import argparse
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "docs/HERMES-API-INDEX.md"
APP = ROOT / "Sources/OneDayApp"
VERBS = ROOT / "Sources/OneDayCore/CanonicalChatCore.swift"
FIXED = {"getJSON": "GET", "freshHodieJSON": "GET", "postDecoding": "POST"}
CALLS = re.compile(
    r"\b(getJSON|freshHodieJSON|postDecoding|sendJSON(?:Decoding)?|sendRaw(?:JSON)?|"
    r"kanbanSend(?:Decoding)?|sendPluginMutation|hermesRoomRequest|URLRequest|"
    r"liveSubscription\.start|webSocketURL|rpcResult|rpcOutcome|requestFrame)\s*\("
)
STRING = r'"(?:\\.|[^"\\\n])*"'
TOKENS = re.compile(r'""".*?"""|#".*?"#|' + STRING + r'|//[^\n]*|/\*(?:(?!/\*).)*?\*/', re.S)


def without_comments(source):
    # Iterate because Swift accepts nested block comments.
    while True:
        cleaned = TOKENS.sub(lambda m: ' ' if m[0].startswith(('/', '"""')) else m[0], source)
        if cleaned == source:
            return source
        source = cleaned


def closing(syntax, start, pair="()"):
    depth = 1
    for i in range(start, len(syntax)):
        depth += (syntax[i] == pair[0]) - (syntax[i] == pair[1])
        if not depth:
            return i
    raise ValueError(f"Unclosed Swift {pair[0]} at offset {start - 1}")


def functions(source):
    # Keep string contents for extraction, mask them for locating Swift syntax.
    syntax = TOKENS.sub(lambda m: " " * len(m[0]), source)
    end = 0
    for m in re.finditer(r"\bfunc\s+(\w+)[^({]*\(", syntax):
        if m.start() < end:  # Group local functions under the enclosing method.
            continue
        params_end = closing(syntax, m.end())
        opening = syntax.find("{", params_end)
        if opening < 0 or re.search(r"\bfunc\b|}", syntax[params_end:opening]):
            continue  # A protocol requirement has no method body.
        end = closing(syntax, opening + 1, "{}")
        yield m[1], source[opening + 1:end], syntax[opening + 1:end]


def request_method(body, start, end):
    variable = re.search(r"(\w+)\s*=\s*$", body[:start])
    if not variable:
        return "动态"
    assignments = list(re.finditer(r"\b" + variable[1] + r"\.httpMethod\s*=", body[end:]))
    if not assignments:
        return "GET"  # Foundation URLRequest default.
    literal = re.match(r'\s*"([A-Z]+)"[ \t]*(?:\n|$)', body[end + assignments[0].end():])
    return literal[1] if literal and len(assignments) == 1 else "动态"


def paths(args, helpers, kanban):
    value = re.search(r'(?:\bpath:\s*|\bconfig\.endpoint\()"([^"]+)"\s*(?=[,)]|$)', args)
    if value:
        raw = value[1].replace(r"\(kanbanBase)", kanban)
        if raw.startswith(("/api/", "/auth/", "/v1/", "/health")):
            yield re.sub(r"\\\((?:nativeEncodedSegment\()?([\w.]+)\)?\)", r"{\1}", raw)
        return
    call = re.search(r'\bpath:\s*(\w+Path)\(([^)]*)\)', args)
    if call and call[1] in helpers:
        suffix = call[2].partition("suffix:")[2]
        options = re.findall(r'"(/[^"]*)"', suffix) if suffix else [""]
        for option in options:
            yield helpers[call[1]].replace(r"\(encoded)", "{name}").replace(r"\(suffix)", option)


def rpc_names(call, args, body, verbs):
    if call == "rpcResult":
        if key := re.match(r"\s*\.(\w+)\s*,", args):
            yield verbs[key[1]]
    elif name := re.search(r'\bmethod:\s*"([\w.]+)"\s*,', args):
        yield name[1]
    elif key := re.search(r"\bmethod:\s*CanonicalVerb\.(\w+)\.rawValue\s*,", args):
        yield verbs[key[1]]
    elif re.search(r"\bmethod:\s*verb\.rawValue\s*,", args):
        for choices in re.findall(r"for verb in \[(CanonicalVerb\.[^]]+)\]", body):
            for key in re.findall(r"\.(\w+)", choices):
                yield verbs[key]


def scan(source, verbs):
    source = without_comments(source)
    funcs = list(functions(source))
    helpers = {name: match[1] for name, body, _ in funcs
               if name.endswith("Path") and (match := re.search(r'return\s+"(/[^"]+)"', body))}
    base = re.search(r'\bvar kanbanBase:\s*String\s*\{\s*"([^"]+)"', source)
    for name, body, syntax in funcs:
        for m in CALLS.finditer(syntax):
            call = m[1]
            end = closing(syntax, m.end())
            args = body[m.end():end]
            if call in ("rpcResult", "rpcOutcome", "requestFrame"):
                for rpc in rpc_names(call, args, body, verbs):
                    yield "RPC", rpc, name
                continue
            for path in paths(args, helpers, base[1] if base else ""):
                if call in ("liveSubscription.start", "webSocketURL"):
                    method = "WS"
                elif call == "URLRequest":
                    method = request_method(body, m.start(), end)
                elif verb := re.search(r'\bmethod:\s*"([A-Z]+)"\s*(?:,|$)', args):
                    method = verb[1]
                else:
                    method = FIXED.get(call, "动态")
                yield method, path, name
        if name == "webSocketURL" or "webSocketTask(" in syntax:
            for path in re.findall(r'\b(?:httpURL\s*=|url:)\s*config\.endpoint\("(/[^"]+)"\)', body):
                yield "WS", path, name
        for rpc in re.findall(r'let payload\s*=\s*#"\{[^"\n]*"id".*?"method":"([\w.]+)"', body):
            yield "RPC", rpc, name


def render(read=lambda path: path.read_text(encoding="utf-8")):
    enum = re.search(r"enum CanonicalVerb[^{]*\{([^}]+)\}", without_comments(read(VERBS)))[1]
    verbs = dict(re.findall(r'case\s+(\w+)\s*=\s*"([^"]+)"', enum))
    groups = defaultdict(lambda: defaultdict(set))
    for file in sorted(APP.glob("*.swift")):
        text = read(file)
        if not any(marker in text for marker in ('"/api/', '"/auth/', '"/v1/', '"/health',
                                                  'rpcResult(', 'rpcOutcome(', 'requestFrame(')):
            continue
        for method, path, fn in scan(text, verbs):
            kind = method if method in ("WS", "RPC") else "HTTP"
            groups[kind, file][path, method].add(fn)
    lines = [
        "# Hermes 原生接口调用索引", "",
        "由 [index-hermes-api.py](../Scripts/index-hermes-api.py) 从有天客户端源码生成。"
        "修改调用后运行 `python3 Scripts/index-hermes-api.py --write`，省略参数或传 `--check` 可校验。", "",
        "- 索引覆盖 `Sources/OneDayApp` 内可静态识别的请求封装与网关调用。"
        "同一文件内相同路径和方法合并。`{变量}` 来自 Swift 插值，单独传入的查询参数省略。",
        "- HTTP 方法取自调用参数、固定封装或 `URLRequest` 的设置与默认值。"
        "无法确定的方法标为“动态”。运行时生成的路径、动态 RPC 转发和服务端推送事件不在索引内。",
        "- 脚本按现有 Swift 调用形式匹配。新增封装或路径构造方式时应同步更新脚本。"
        "索引仅反映代码引用，服务器实际支持范围请结合[接口说明](API-SURFACE.md)核对。",
        "- 有天插件路由由 [HodiePluginRoutes](../Sources/OneDayCore/HodiePluginRoutes.swift) "
        "和[独立校验脚本](../Scripts/verify-hodie-routes.py)维护。", "",
    ]
    for kind, title in (("RPC", "网关 RPC"), ("WS", "WebSocket"), ("HTTP", "HTTP")):
        lines.extend([f"## {title}", ""])
        for (section, file), rows in sorted(groups.items()):
            if section != kind:
                continue
            lines.extend([f"### [{file.name}](../{file.relative_to(ROOT).as_posix()})", ""])
            if kind == "HTTP":
                lines.extend(["| 方法 | 路径 | Swift 方法 |", "| --- | --- | --- |"])
            else:
                lines.extend([f"| {'RPC 方法' if kind == 'RPC' else '路径'} | Swift 方法 |", "| --- | --- |"])
            for (path, method), names in sorted(rows.items()):
                prefix = f"`{method}` | " if kind == "HTTP" else ""
                names_text = "、".join(f"`{n}`" for n in sorted(names))
                lines.append(f"| {prefix}`{path}` | {names_text} |")
            lines.append("")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="verify the checked-in index (default)")
    mode.add_argument("--write", action="store_true", help="regenerate the index")
    args = parser.parse_args()
    data = render().encode("utf-8")
    if args.write:
        OUT.write_bytes(data)
    elif not OUT.is_file() or OUT.read_bytes() != data:
        sys.exit("Hermes API index is stale. Run python3 Scripts/index-hermes-api.py --write")
    print(f"Hermes API index OK ({OUT.relative_to(ROOT)})")


if __name__ == "__main__":
    main()
