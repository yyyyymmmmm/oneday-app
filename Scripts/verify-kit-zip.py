#!/usr/bin/env python3
"""Build and validate the self-contained Hodie release and its relative manifest."""
from pathlib import Path
import hashlib, re
import argparse, json, os, subprocess, sys, zipfile, zlib

PLUGIN_DIR = "plugin/oneday"
VERSION_PATTERN = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"


def release_version(read_text):
    """The plugin descriptor owns the release number. Never execute plugin code to inspect a build."""
    descriptor = read_text(PLUGIN_DIR + "/plugin.yaml")
    version_lines = [line for line in descriptor.splitlines() if line.startswith("version:")]
    match = re.fullmatch(r'version: "(' + VERSION_PATTERN + r')"', version_lines[0]) if len(version_lines) == 1 else None
    if not match or "name: oneday" not in descriptor.splitlines():
        raise ValueError("plugin.yaml 必须包含唯一的三段式正式版本号与插件标识 oneday")
    version = match.group(1)
    expected = f"v{version}"
    runtime = re.findall(r"(?m)^PLUGIN_VERSION\s*=\s*([^\n]+)$", read_text(PLUGIN_DIR + "/core.py"))
    if runtime != [f'"{version}"']:
        raise ValueError("插件运行时版本与 plugin.yaml 不一致")
    dashboard = json.loads(read_text(PLUGIN_DIR + "/dashboard/manifest.json"))
    if dashboard.get("name") != "oneday" or dashboard.get("version") != version:
        raise ValueError("Dashboard 插件标识或版本与 plugin.yaml 不一致")
    for name in ("README.md", PLUGIN_DIR + "/README.md"):
        if not read_text(name).split("\n", 1)[0].rstrip().endswith(" " + expected):
            raise ValueError(f"{name} 标题版本与 plugin.yaml 不一致")
    latest = next((line for line in read_text("CHANGELOG.md").splitlines() if line.startswith("## ")), "")
    if not latest.startswith("## " + expected + "（"):
        raise ValueError("CHANGELOG.md 的最新版本与 plugin.yaml 不一致")
    examples = re.findall(r"hodie-kit-cn-v[0-9.]+\.zip", read_text("QUICKSTART-新用户5分钟上手.md"))
    if not examples or set(examples) != {archive_name(version)}:
        raise ValueError("上手指南的部署包文件名与 plugin.yaml 不一致")
    return version


def archive_name(version):
    return f"hodie-kit-cn-v{version}.zip"


def release_path(rel: Path, plugin: bool) -> bool:
    return (not any(s.startswith(".") or s == "__pycache__" for s in rel.parts)
            and rel.suffix not in {".pyc", ".pyo"}
            and not (plugin and rel.parts[0] == "tests"))


def checked_plugin(root, sources, manifest, build):
    """Read-only. Commit plugin changes before building the release archive."""
    def git(*args, optional=False):
        result = subprocess.run(
            ["git", "--no-optional-locks", "-C", str(root), *args],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env={**os.environ, "GIT_NO_LAZY_FETCH": "1", "GIT_NO_REPLACE_OBJECTS": "1"})
        if result.returncode == 0:
            return result.stdout
        if optional:
            return None
        raise ValueError("无法核对插件源提交，请检查 Git 仓库及本地历史记录")

    if build:
        revision = git("log", "-1", "--format=%H", "--", PLUGIN_DIR).decode().strip()
        # A shallow boundary may only contain the app and release commit.
        if git("rev-parse", "--is-shallow-repository").strip() == b"true":
            parents = git("rev-list", "--parents", "-1", revision).split()
            if len(parents) < 2:
                raise ValueError("浅仓未包含插件变更历史，构建前请补全该路径的提交记录")
    else:
        plugin = json.loads(manifest.read_text(encoding="utf-8"))["plugin"]
        revision = plugin.get("revision")
    if not isinstance(revision, str) or not re.fullmatch("[0-9a-f]{40}", revision) or revision == "0" * 40:
        raise ValueError("插件 revision 必须是 40 位小写 Git 提交 SHA")

    ref = revision
    if git("cat-file", "-t", revision, optional=True) != b"commit\n":
        shallow = git("rev-parse", "--is-shallow-repository").strip() == b"true"
        if not shallow:
            raise ValueError(f"找不到插件提交 {revision}")
        if build:
            raise ValueError("无法核对插件提交，构建前请补全 Git 历史")
        else:
            # CI with fetch-depth: 1 may only know the committed release
            # manifest. It can still check the published bytes against HEAD.
            name = manifest.resolve().relative_to(root.resolve()).as_posix()
            if git("show", "HEAD:" + name, optional=True) != manifest.read_bytes():
                raise ValueError("浅仓校验要求清单与当前提交完全一致")
            print(f"Shallow checkout: comparing plugin to HEAD; historical commit {revision} unavailable")
        ref = "HEAD"

    expected = {}
    for row in git("ls-tree", "-rz", ref, "--", PLUGIN_DIR).split(b"\0"):
        if not row:
            continue
        metadata, raw_name = row.split(b"\t", 1)
        mode, kind, oid = metadata.split()
        name = raw_name.decode("utf-8")
        if not release_path(Path(name).relative_to(PLUGIN_DIR), True):
            continue
        if kind != b"blob" or mode not in {b"100644", b"100755"}:
            raise ValueError(f"Invalid plugin Git member {name}")
        expected[name] = git("cat-file", "blob", oid.decode())
    current = {arc for arc in sources if arc.startswith(PLUGIN_DIR + "/")}
    if not expected or set(expected) != current:
        raise ValueError(f"插件文件清单与提交 {revision} 不一致，请先提交源码: {sorted(set(expected) ^ current)}")
    for name, blob in expected.items():
        if sources[name].read_bytes() != blob:
            raise ValueError(f"{name} 与提交 {revision} 不一致，请先提交插件源码再构建")
    print(f"Plugin {revision} ({len(expected)} files, Git source {ref})")
    return revision, expected


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--zip", help="默认按 plugin.yaml 的版本推导 Distribution/Hodie 下的文件名")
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
            if not release_path(rel, bool(prefix)):
                continue
            if full.is_symlink() or full.suffix in {".pem", ".key", ".env", ".p12"}:
                raise ValueError(f"Invalid release member {rel}")
            if full.is_dir():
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
    # Hermes builds its skill index before deferred tools appear. A hard
    # requirement on the card tool makes the discovery instructions invisible.
    card_slug = "claude-chat-cards"
    header = read_text(f"skills/{card_slug}/SKILL.md").split("---", 2)
    if card_slug not in core or len(header) != 3 or header[0].strip():
        raise ValueError("聊天卡片必须有技能说明并随推荐方案安装")
    if re.search(r"\brequires_tool(?:s|sets)\b", header[1]):
        raise ValueError("发卡工具可以按需加载，聊天卡片技能应在调用时检查工具可用性")
    for instructions in [header[2], read_text("standing-context/SYSTEM_PROMPT.md")]:
        if not all(token in instructions for token in ("oneday_post_card", "tool_search", "fence", "行程表")):
            raise ValueError("请保留自然语言选卡、按需查找工具及回复回传说明")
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

    version = release_version(read_text)
    filename = archive_name(version)
    archive = Path(args.zip) if args.zip else base.parent / "Distribution" / "Hodie" / filename
    manifest = archive.with_name("hodie-kit.json")
    if archive.name != filename:
        raise ValueError(f"压缩包名称必须与 plugin.yaml 一致，应为 {filename}")
    for required in ("install-to-hermes.sh", "plugin/oneday/__init__.py", "standing-context/SYSTEM_PROMPT.md"):
        if not src_files[required].stat().st_size:
            raise ValueError(f"Missing {required}")
    plugin_revision, plugin_files = checked_plugin(base.parent, src_files, manifest, args.build)
    if args.build:
        archive.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(archive.with_suffix(".zip.tmp"), "w", compression=zipfile.ZIP_STORED) as out:
            for arc, full in sorted(src_files.items()):
                info = zipfile.ZipInfo(arc)
                info.create_system = 3
                info.external_attr = (0o100755 if arc.endswith(".sh") else 0o100644) << 16
                out.writestr(info, plugin_files[arc] if arc in plugin_files else full.read_bytes())
        os.replace(archive.with_suffix(".zip.tmp"), archive)
    data = archive.read_bytes()
    if len(data) > 16 * 1024 ** 2:
        raise ValueError("Package exceeds client limit")
    payload = dict(schema=1, product="Hodie", version=version, file=archive.name,
                   size=len(data), sha256=hashlib.sha256(data).hexdigest(),
                   plugin=dict(id="oneday", version=version, revision=plugin_revision),
                   skills=len(skills), coreSkills=len(core),
                   scheduledTasks=len(json.loads(read_text("config-templates/cron-presets.json"))["presets"]))
    if args.build:
        tmp = manifest.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(payload, indent=2) + "\n")
        tmp.replace(manifest)
    if payload != json.loads(manifest.read_text()):
        raise ValueError("Manifest mismatch")
    print(f"Manifest OK {manifest} {payload['sha256']}")
    with zipfile.ZipFile(archive) as z:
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
            if args.crc_only and arc not in plugin_files:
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
    print(f"PASS: {total}/{total} files identical between {args.src}/ and {archive} ({mode})")
    return 0

if __name__ == "__main__":
    sys.exit(main())
