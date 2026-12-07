"""Import the old iOS bullet-list documents into this instance's native memory store."""
import argparse
import json
from pathlib import Path

from hermes_constants import get_hermes_home
from tools.memory_tool import load_on_disk_store


def import_documents(source, apply=False):
    native = (get_hermes_home() / "memories").resolve()
    store = load_on_disk_store()
    report = {}
    for target, filename in (("user", "USER.md"), ("memory", "MEMORY.md")):
        path = source / filename
        counts = dict(found=0, existing=0, added=0, refused=0, unparsed=0)
        report[target] = counts
        if not path.exists():
            continue
        if path.resolve().parent == native:
            raise ValueError("Select the legacy files directory")
        entries = store.user_entries if target == "user" else store.memory_entries
        seen = set(entries)
        for line in path.read_text(encoding="utf-8-sig").splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if not line.startswith(("- ", "* ")):
                counts["unparsed"] += 1
                continue
            entry = line[2:].strip()
            if not entry:
                continue
            counts["found"] += 1
            if entry in seen:
                counts["existing"] += 1
                continue
            if apply:
                if not store.target_enabled(target) or not store.add(target, entry)["success"]:
                    counts["refused"] += 1
                    continue
                counts["added"] += 1
            seen.add(entry)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="directory used as the old Dashboard files root")
    parser.add_argument("--apply", action="store_true", help="write accepted entries to native memories")
    args = parser.parse_args()
    if not args.source.is_dir():
        parser.error("source must be a directory")
    result = import_documents(args.source, args.apply)
    print(json.dumps(result))
    raise SystemExit(int(any(r["refused"] or r["unparsed"] for r in result.values())))
