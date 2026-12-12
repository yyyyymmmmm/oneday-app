#!/usr/bin/env python3
"""Check the iOS Hodie routes against the FastAPI source without importing the plugin."""

from __future__ import annotations

import ast
from collections import Counter
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1]
DASHBOARD = ROOT / "plugin/oneday/dashboard/plugin_api.py"
SWIFT = ROOT / "Sources/OneDayCore/HodiePluginRoutes.swift"
PREFIX = "/api/plugins/oneday"
DECLARATION = re.compile(r'Self\("([A-Z]+)",\s*"(/[^"]*)"\)')
PARAMETER = re.compile(r'\\\((?:try (?:segment|catalogID)\()?(\w+)(?:\.uuidString)?\)?\)')


def dashboard_routes(source: str) -> Counter:
    routes = Counter()
    for node in ast.walk(ast.parse(source)):
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        for decorator in node.decorator_list:
            if not isinstance(decorator, ast.Call):
                continue
            call = decorator.func
            if not (isinstance(call, ast.Attribute) and isinstance(call.value, ast.Name)
                    and call.value.id == "router"):
                continue
            if not decorator.args or not isinstance(decorator.args[0], ast.Constant):
                raise ValueError(f"Dynamic dashboard route at {node.lineno}")
            routes[call.attr.upper(), decorator.args[0].value] += 1
    return routes


def swift_routes(source: str) -> Counter:
    if f'public static let prefix = "{PREFIX}"' not in source:
        raise ValueError("Unexpected plugin prefix")
    routes = Counter()
    for method, path in DECLARATION.findall(source):
        def parameter(match):
            name = re.sub(r"ID$", "_id", match.group(1))
            return "{" + name + "}"
        template = PARAMETER.sub(parameter, path)
        if "\\" in template:
            raise ValueError(f"Unrecognized Swift path segment in {path}")
        routes[method, template] += 1
    return routes


def main() -> int:
    server = dashboard_routes(DASHBOARD.read_text(encoding="utf-8"))
    client = swift_routes(SWIFT.read_text(encoding="utf-8"))
    errors = []
    if not server:
        errors.append("No plugin routes found")
    for method, path in sorted(server.keys() | client.keys()):
        counts = server[method, path], client[method, path]
        if counts != (1, 1):
            errors.append(f"{method} {path} appears {counts[0]} times in FastAPI and {counts[1]} times in Swift")
    for file in sorted((ROOT / "Sources").rglob("*.swift")):
        if file == SWIFT:
            continue
        for line, text in enumerate(file.read_text(encoding="utf-8").splitlines(), 1):
            if "api/plugins/oneday" in text:
                errors.append(f"{file.relative_to(ROOT)}:{line} must use HodiePluginRoutes")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Verified {len(server)} Hodie routes (method, path and parameters)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
