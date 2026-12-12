#!/usr/bin/env python3
"""Build and validate the self-contained Hodie release and its relative manifest."""
from pathlib import Path
import hashlib, re
import argparse, json, os, sys, zipfile, zlib

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--zip", default="Distribution/Hodie/hodie-kit-cn-v4.2.zip")
    ap.add_argument("--src", default="hermes-native-skills-cn")
    ap.add_argument("--crc-only", action="store_true")
    ap.add_argument("--build", action="store_true", help="按源文件重新生成本地 ZIP，再逐项校验")
    args = ap.parse_args()

    src_files = {}
    base = Path(args.src)
    for folder, prefix in ((base, ""), (base.parent / "plugin/oneday", "plugin/oneday/")):
        if not folder.is_dir() or folder.is_symlink():
            raise ValueError(f"Missing source {folder}")
        for full in sorted(folder.rglob("*")):
            rel = full.relative_to(folder)
            if any(s.startswith(".") or s == "__pycache__" for s in rel.parts):
                continue
            if full.is_symlink() or full.suffix in {".pem", ".key", ".env", ".p12"}:
                raise ValueError(f"Invalid release member {rel}")
            if full.is_dir() or full.suffix in {".pyc", ".pyo"} or (prefix and rel.parts[0] == "tests"):
                continue
            arc = prefix + rel.as_posix()
            if arc in src_files:
                raise ValueError(f"Duplicate file {arc}")
            src_files[arc] = full

    skills = {arc.split("/")[1] for arc in src_files
              if arc.startswith("skills/") and arc.endswith("/SKILL.md") and arc.count("/") == 2}
    def read_text(arc):
        with open(src_files[arc], encoding="utf-8") as source:
            return source.read()
    core = read_text("config-templates/core-skills.txt").splitlines()
    if not core or len(core) != len(set(core)) or not set(core) <= skills:
        raise ValueError("核心清单无效，请检查空行、重复和缺失的技能")
    for profile in json.loads(read_text("config-templates/profiles-presets.json"))["profiles"]:
        missing = set(profile["recommended_skills"]) - skills
        if missing:
            raise ValueError(f"{profile['id']} 引用了缺失的技能 {missing}")
    if any(arc.startswith("skills/") and (arc.split("/")[1] not in skills or
           (arc.endswith("/SKILL.md") and arc.count("/") != 2)) for arc in src_files):
        raise ValueError("技能目录缺少入口，或仍包含嵌套的 SKILL.md")
    print(f"Skills {len(skills)} (core {len(core)}, library {len(skills) - len(core)})")

    archive = Path(args.zip)
    manifest = archive.with_name("hodie-kit.json")
    version = re.search(r'\bv(\d+\.\d+(?:\.\d+)?)\b', read_text("README.md")).group(1)
    plugin_version = re.search(r'(?m)^version:\s*["\x27]?(\d+\.\d+\.\d+)', read_text("plugin/oneday/plugin.yaml")).group(1)
    if archive.name != f"hodie-kit-cn-v{version}.zip":
        raise ValueError("Archive name must match the kit version")
    for required in ("install-to-hermes.sh", "plugin/oneday/__init__.py", "standing-context/SYSTEM_PROMPT.md"):
        if not src_files[required].stat().st_size:
            raise ValueError(f"Missing {required}")
    if args.build:
        archive.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(args.zip + ".tmp", "w", compression=zipfile.ZIP_STORED) as out:
            for arc, full in sorted(src_files.items()):
                info = zipfile.ZipInfo(arc)
                info.create_system = 3
                info.external_attr = (0o100755 if arc.endswith(".sh") else 0o100644) << 16
                out.writestr(info, full.read_bytes())
        os.replace(args.zip + ".tmp", args.zip)
    data = archive.read_bytes()
    if len(data) > 16 * 1024 ** 2:
        raise ValueError("Package exceeds client limit")
    payload = dict(schema=1, product="Hodie", version=version, file=archive.name,
                   size=len(data), sha256=hashlib.sha256(data).hexdigest(),
                   plugin=dict(id="oneday", version=plugin_version),
                   skills=len(skills), coreSkills=len(core),
                   scheduledTasks=len(json.loads(read_text("config-templates/cron-presets.json"))["presets"]))
    if args.build:
        tmp = manifest.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(payload, indent=2) + "\n")
        tmp.replace(manifest)
    if payload != json.loads(manifest.read_text()):
        raise ValueError("Manifest mismatch")
    print(f"Manifest OK {manifest} {payload['sha256']}")
    with zipfile.ZipFile(args.zip) as z:
        zip_infos = {i.filename: i for i in z.infolist() if not i.is_dir()}
        if len(zip_infos) != len(z.infolist()):
            raise ValueError("Unexpected or duplicate entries")
        failures = []
        for arc, full in sorted(src_files.items()):
            info = zip_infos.get(arc)
            if info is None:
                failures.append(f"MISSING in zip: {arc}")
                continue
            data = open(full, "rb").read()
            if len(data) != info.file_size:
                failures.append(f"SIZE differs: {arc} src={len(data)} zip={info.file_size}")
                continue
            if args.crc_only:
                if zlib.crc32(data) & 0xFFFFFFFF != info.CRC:
                    failures.append(f"CRC differs: {arc}")
            else:
                if z.read(info) != data:
                    failures.append(f"BYTES differ: {arc}")
        for arc in sorted(set(zip_infos) - set(src_files)):
            failures.append(f"EXTRA in zip: {arc}")

    total = len(src_files)
    if failures:
        print(f"FAIL: {len(failures)}/{total} files mismatched")
        for f in failures:
            print("  " + f)
        return 1
    mode = "CRC" if args.crc_only else "byte-cmp"
    print(f"PASS: {total}/{total} files identical between {args.src}/ and {args.zip} ({mode})")
    return 0

if __name__ == "__main__":
    sys.exit(main())
