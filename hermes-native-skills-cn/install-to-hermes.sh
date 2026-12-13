#!/usr/bin/env bash
# 有天 Hodie · Hermes 部署包
#   ./install-to-hermes.sh                        安装包内插件、技能、工作区模板及听写支持
#   ./install-to-hermes.sh --plugin-only          只安装并启用包内有天插件
#   ./install-to-hermes.sh --skills-only          只安装技能，不改插件、人格和配置
#   ./install-to-hermes.sh --skills-only --with-plugin   安装技能和包内插件
#   ./install-to-hermes.sh --without-plugin       跳过插件
#   ./install-to-hermes.sh --full                 将全部技能常驻
#   ./install-to-hermes.sh --skills /path/a --workspace /path/b   指定目标目录
#   ./install-to-hermes.sh --dry-run              预览所选内容，不写入文件
# 用 HERMES_HOME 指定档案目录。已修改的身份模板保留，未修改的旧版先备份再升级。
# 插件取自本包 plugin/oneday，需可执行的 hermes 命令。安装不会创建定时任务。

set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_SKILLS="$SCRIPT_DIR/skills"
SRC_STANDING="$SCRIPT_DIR/standing-context"
SRC_TEMPLATES="$SCRIPT_DIR/config-templates"

DRY_RUN=false
PLUGIN_ONLY=false
PLUGIN_MODE=auto
SKILLS_ONLY=false
FULL_MODE=false
DATA_DIR="${HERMES_HOME:-$HOME/.hermes}"
TARGET_SKILLS="${DATA_DIR}/skills"
TARGET_WORKSPACE="${DATA_DIR}/workspace"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --plugin-only)
      PLUGIN_ONLY=true
      shift
      ;;
    --with-plugin|--without-plugin)
      if [[ "$PLUGIN_MODE" != auto && "$PLUGIN_MODE" != "$1" ]]; then
        echo "不能同时要求安装和跳过插件。" >&2
        exit 2
      fi
      PLUGIN_MODE="$1"
      shift
      ;;
    --skills-only)
      SKILLS_ONLY=true
      shift
      ;;
    --full)
      FULL_MODE=true
      shift
      ;;
    --skills)
      TARGET_SKILLS="$2"
      shift 2
      ;;
    --workspace)
      TARGET_WORKSPACE="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    -*)
      echo "无法识别的选项 $1，可用 --help 查看帮助。" >&2
      exit 2
      ;;
    *)
      TARGET_SKILLS="$1"
      shift
      ;;
  esac
done

if [[ "$PLUGIN_ONLY" == true && ( "$SKILLS_ONLY" == true || "$PLUGIN_MODE" == --without-plugin || "$FULL_MODE" == true ) ]]; then
  echo "--plugin-only 不能与 --skills-only、--without-plugin 或 --full 合用。" >&2
  exit 2
fi

# Only the complete archive includes the plugin directory. A skills-only checkout
# may omit it; its title still has to identify the same three-part release.
KIT_VERSION_LABEL="$(python3 -I -B - "$SCRIPT_DIR" <<'PYEOF'
from pathlib import Path
import re, sys

root = Path(sys.argv[1])
readme, descriptor = root / "README.md", root / "plugin/oneday/plugin.yaml"
if any(p.is_symlink() for p in (readme, descriptor, descriptor.parent, descriptor.parent.parent)):
    sys.exit("部署包的版本文件不能使用链接。")
title = readme.read_text(encoding="utf-8").split("\n", 1)[0]
match = re.search(r" v([0-9]+\.[0-9]+\.[0-9]+)$", title)
if not match:
    sys.exit("无法确认部署包版本，请重新下载。")
version = match.group(1)
if descriptor.exists():
    versions = re.findall(r"(?m)^version: (.*)$", descriptor.read_text(encoding="utf-8"))
    if versions != [f'"{version}"']:
        sys.exit("部署包与插件版本不一致，请重新下载。")
print("v" + version)
PYEOF
)"

install_hodie_plugin() {
  python3 -I -B - "$SCRIPT_DIR/plugin/oneday" "$DATA_DIR" "$DRY_RUN" <<'PYEOF'
from pathlib import Path
import fcntl
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile

source, home = map(Path, sys.argv[1:3])
preview = sys.argv[3] == "true"
plugins, backups = home / "plugins", home / "plugin-backups"
dest = plugins / "oneday"
required = {"__init__.py", "core.py", "feed_ideas.py", "phase3.py", "ssh_storage.py", "title_hook.py",
            "dashboard/plugin_api.py", "dashboard/manifest.json", "plugin.yaml"}
for path in (source.parent.parent, source.parent, source, home, plugins, backups, dest):
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        sys.exit(f"插件路径不能是链接或非目录，已停止安装 {path}")
if not home.is_absolute() or home.resolve() == Path("/"):
    sys.exit("HERMES_HOME 必须是独立的绝对档案目录。")
if not source.is_dir():
    sys.exit("缺少有天插件目录 plugin/oneday，请使用完整部署包。")
for other in (dest, backups):
    a, b = source.resolve(), other.resolve()
    if a == b or a in b.parents or b in a.parents:
        sys.exit("插件源、安装目录和备份目录不能重叠。")
cfg = home / "config.yaml"
if cfg.is_symlink() or (cfg.exists() and (not cfg.is_file() or cfg.stat().st_nlink != 1)):
    sys.exit("配置文件路径异常，已停止启用插件。")


def scan(root, packaged=False):
    # Check every component before copying. Never follow symlinks or device files.
    files = {}
    def visit(path):
        info = path.lstat()
        if stat.S_ISDIR(info.st_mode):
            if info.st_mode & 0o500 != 0o500:
                sys.exit(f"无权读取插件目录 {path}")
            for child in path.iterdir():
                visit(child)
            return
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not info.st_mode & 0o400:
            sys.exit(f"插件含链接、特殊文件或缺少读取权限 {path}")
        rel = path.relative_to(root).as_posix()
        if packaged and rel not in required and rel != "README.md" and not rel.startswith("tests/"):
            sys.exit(f"插件包多出未识别文件 {rel}")
        if not packaged and (info.st_uid != os.geteuid() or info.st_mode & 0o7000):
            sys.exit(f"无法保留已有插件文件的属主或特殊权限 {path}")
        data = path.read_bytes()
        if packaged and rel.endswith(".py"):
            compile(data, rel, "exec")
        files[rel] = hashlib.sha256(data).digest()
    visit(root)
    return files


package = scan(source, True)
if not required.issubset(package):
    sys.exit("插件文件不完整，缺少 " + ", ".join(sorted(required - package.keys())))
manifest = json.loads((source / "dashboard/manifest.json").read_text(encoding="utf-8"))
descriptor = (source / "plugin.yaml").read_text(encoding="utf-8")
version = manifest.get("version")
if (manifest.get("name") != "oneday" or not isinstance(version, str)
        or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
        or "name: oneday" not in descriptor.splitlines()
        or f'version: "{version}"' not in descriptor.splitlines()
        or f'PLUGIN_VERSION = "{version}"' not in (source / "core.py").read_text(encoding="utf-8").splitlines()):
    sys.exit("插件标识或版本不一致，请重新下载部署包。")

if preview:
    if dest.exists():
        scan(dest)
    print(f"[预览模式] 将核验、备份并启用有天插件 {version}，目标 {dest}")
    sys.exit(0)

hermes = shutil.which("hermes")
if not hermes:
    sys.exit("未找到 hermes 命令，无法启用插件。请确认 Hermes 已安装并加入 PATH。")

home.mkdir(mode=0o700, parents=True, exist_ok=True)
lock = os.open(home, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
fcntl.flock(lock, fcntl.LOCK_EX)
plugins.mkdir(exist_ok=True)
backups.mkdir(exist_ok=True)
if any(path.is_symlink() or (path.exists() and (path.stat().st_uid != os.geteuid()
        or (path.stat().st_mode & 0o700) != 0o700)) for path in (home, plugins, backups, dest)):
    sys.exit("插件安装目录属主或读写权限异常，未更改插件。")

before = scan(dest) if dest.exists() else {}
changed = any(before.get(name) != digest for name, digest in package.items())
backup = None
print(f"正在核验有天插件 {version}，目标 {dest}", flush=True)
if changed:
    # Stage alongside backups, outside the scanned plugins tree. Preserve non-package data.
    folder = Path(tempfile.mkdtemp(prefix="oneday-", dir=backups))
    stage = folder / "staged"
    if before or dest.exists():
        shutil.copytree(dest, stage, symlinks=True)
    else:
        stage.mkdir()
    for rel in package:
        target = stage / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.exists():
            target.unlink()
        with target.open("xb") as output:
            output.write((source / rel).read_bytes())
    after = scan(stage)
    if after != {**before, **package}:
        sys.exit("插件校验失败，未替换原目录。")
    if dest.exists():
        if scan(dest) != before:
            sys.exit("安装期间检测到原插件变化，已停止替换。")
        backup = folder / "oneday"
        dest.rename(backup)
        print(f"原版插件已备份至 {backup}", flush=True)
    try:
        stage.rename(dest)
    except BaseException:
        if backup:
            backup.rename(dest)
        raise
else:
    print("已安装同一版本及内容，正在核对启用状态。", flush=True)

try:
    subprocess.run([hermes, "plugins", "enable", "oneday"], env={**os.environ, "HERMES_HOME": str(home)},
                   check=True, stdin=subprocess.DEVNULL)
except (OSError, subprocess.CalledProcessError):
    if changed:
        dest.rename(folder / "failed")
        if backup:
            backup.rename(dest)
    sys.exit("有天插件启用失败，已保留原安装状态。请核对上方 Hermes 输出和启用配置。")
if changed and not backup:
    folder.rmdir()
print(f"有天插件 {version} 已安装并执行启用。重启 Dashboard 和网关后，请在部署中心检查工具是否就绪。")
PYEOF
}

if [[ "$PLUGIN_MODE" == --with-plugin || ( "$PLUGIN_MODE" == auto && "$SKILLS_ONLY" == false ) ]]; then
  install_hodie_plugin
fi
if [ "$PLUGIN_ONLY" = true ]; then
  exit 0
fi

CORE_SKILLS=()
while IFS= read -r skill || [ -n "$skill" ]; do
  [ -n "$skill" ] || continue
  if [[ "$skill" == */* ]] || [ ! -f "$SRC_SKILLS/$skill/SKILL.md" ]; then
    echo "核心技能目录无效 $skill" >&2
    exit 1
  fi
  CORE_SKILLS+=("$skill")
done < "$SRC_TEMPLATES/core-skills.txt"
SKILL_DIRS=("$SRC_SKILLS"/*/)
TOTAL_COUNT=${#SKILL_DIRS[@]}
CORE_COUNT=${#CORE_SKILLS[@]}
if [ "$CORE_COUNT" -eq 0 ] || [ "$CORE_COUNT" -gt "$TOTAL_COUNT" ]; then
  echo "请检查核心技能清单" >&2
  exit 1
fi

is_core_skill() {
  local needle="$1"
  for item in "${CORE_SKILLS[@]}"; do
    if [ "$item" = "$needle" ]; then
      return 0
    fi
  done
  return 1
}

TARGET_LIBRARY="${TARGET_WORKSPACE}/skills-library"

echo "=================================================="
echo "  有天 Hodie · Hermes 部署包（天天）"
echo "=================================================="
echo "Hermes 主目录 ：$DATA_DIR"
echo "技能常驻目录  ：$TARGET_SKILLS"
if [ "$FULL_MODE" = true ]; then
  echo "技能安装档位  ：全量档（$TOTAL_COUNT 项全部常驻）"
else
  echo "技能安装档位  ：精简档（$CORE_COUNT 项常驻 + $((TOTAL_COUNT - CORE_COUNT)) 项进技能库：${TARGET_LIBRARY}）"
fi
if [ "$SKILLS_ONLY" = false ]; then
  echo "工作区目录    ：$TARGET_WORKSPACE"
fi
echo ""

# 1. 安装中文技能（完整递归拷贝含 references/，按档位分流）
if [ "$DRY_RUN" = true ]; then
  echo "[预览模式] 将完整递归拷贝以下中文原生技能（含 references/）："
  for dir in "${SKILL_DIRS[@]}"; do
    name="$(basename "$dir")"
    if [ "$FULL_MODE" = true ] || is_core_skill "$name"; then
      echo "  - [常驻] $name -> $TARGET_SKILLS/$name/"
    else
      echo "  - [技能库] $name -> $TARGET_LIBRARY/$name/"
    fi
  done
else
  # 跨档只归档这台机器上本安装器上次写入且仍与包完全一致的副本。
  # 收据独立于人格和配置指纹。目录名称、相同内容都不能单独作为归属依据。
  python3 -I -B - "$SRC_SKILLS" "$DATA_DIR" "$TARGET_SKILLS" "$TARGET_LIBRARY" \
    "$FULL_MODE" "${CORE_SKILLS[@]}" <<'PYEOF'
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile

roots = [Path(arg) for arg in sys.argv[1:5]]
if any(p.is_symlink() for p in roots + [roots[3].parent]):
    sys.exit("技能目录或工作区是符号链接，已停止安装并保留原目录。")
source, home, active, library = [p.resolve() for p in roots]
full, core = sys.argv[5] == "true", set(sys.argv[6:])
backups = home / ".oneday-skill-backups"
receipt = home / ".oneday-skill-ownership-v1.json"
paths = (source, active, library, backups)
if backups.is_symlink() or any(a == b or a in b.parents or b in a.parents
                               for i, a in enumerate(paths) for b in paths[:i]):
    sys.exit("技能包、常驻、技能库和备份目录不能相互重叠或指向链接，原目录已保留。")

def fingerprint(folder):
    """包含隐藏文件和空目录。拒绝符号链接、硬链接、特殊文件和不可读目录。"""
    tree = {}
    def visit(path):
        info = path.lstat()
        key = str(path.relative_to(folder))
        if stat.S_ISDIR(info.st_mode):
            tree[key] = None
            for item in path.iterdir():
                visit(item)
        elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
            tree[key] = hashlib.sha256(path.read_bytes()).hexdigest()
        else:
            raise ValueError("含链接或特殊文件")
    try:
        visit(folder)
        return hashlib.sha256(json.dumps(tree, sort_keys=True).encode()).hexdigest()
    except (ValueError, OSError, RecursionError):
        return None

def identity(path, digest):
    info = path.lstat()
    return [info.st_dev, info.st_ino, digest]

previous = {}
if os.path.lexists(receipt):
    if receipt.is_symlink() or not receipt.is_file() or receipt.stat().st_nlink != 1:
        sys.exit("技能归属记录路径异常，已保留原文件并停止安装。")
    try:
        record = json.loads(receipt.read_text(encoding="utf-8"))
        if not isinstance(record, dict) or record.get("owner") != "install-to-hermes.sh":
            raise ValueError
        previous = record.get("skills")
        if not isinstance(previous, dict):
            raise ValueError
    except (ValueError, OSError):
        sys.exit("无法核实技能归属记录，已保留原文件并停止安装。")

home.mkdir(parents=True, exist_ok=True)
installed = {}
archive = None
counts = {active: 0, library: 0}
for src in sorted(source.iterdir()):
    if src.name.startswith(".") or not src.is_dir():
        continue
    digest = fingerprint(src)
    if not digest or not (src / "SKILL.md").is_file():
        sys.exit(f"技能包内容无法完整核验，已中止安装：{src}")
    root, other = (active, library) if full or src.name in core else (library, active)
    dest, old = root / src.name, other / src.name
    if os.path.lexists(dest):
        current = fingerprint(dest) if str(dest) in previous else None
        if not current or previous.get(str(dest)) != identity(dest, current):
            print(f"  ⚠️ 保留已有目录，未覆盖或迁移（无归属记录、内容有改动或含链接）：{dest}")
            continue
        if current != digest:
            shutil.copytree(src, dest, dirs_exist_ok=True)
    else:
        shutil.copytree(src, dest)
    if fingerprint(dest) != digest:
        print(f"  ⚠️ 目标与包不一致，已保留两处内容，未迁移：{dest}")
        continue
    installed[str(dest)] = identity(dest, digest)
    counts[root] += 1
    if not os.path.lexists(old):
        continue
    if previous.get(str(old)) != identity(old, digest) or fingerprint(old) != digest:
        print(f"  ⚠️ 保留另一档同名目录（无归属记录、内容有改动或含链接）：{old}")
        continue
    try:
        if archive is None:
            backups.mkdir(exist_ok=True)
            archive = Path(tempfile.mkdtemp(prefix="switch-", dir=backups))
        # 仅用同一文件系统内的重命名。跨卷或失败时原样保留，不复制后删除。
        old.rename(archive / src.name)
    except OSError as exc:
        print(f"  ⚠️ 无法归档，保留另一档副本 {old}（{exc}）")
        installed[str(old)] = previous[str(old)]

if installed != previous:
    with tempfile.NamedTemporaryFile("w", dir=home, prefix=".oneday-ownership-", delete=False) as f:
        json.dump({"owner": "install-to-hermes.sh", "skills": installed}, f, sort_keys=True)
    os.replace(f.name, receipt)
if archive:
    print(f"  已归档的跨档副本可在这里恢复：{archive}")
print(f"👉 技能核验完成：常驻 {counts[active]} 项，技能库 {counts[library]} 项。")
PYEOF
fi

# 2. 安全初始化主目录与工作区常驻上下文（绝不覆盖用户已有数据）
copy_if_missing() {
  local src="$1"
  local dst="$2"
  if [ "$DRY_RUN" = true ]; then
    if [ -f "$dst" ]; then
      echo "  [跳过-已存在] $dst"
    else
      echo "  [将创建] $dst"
    fi
    return
  fi
  mkdir -p "$(dirname "$dst")"
  if [ -f "$dst" ]; then
    echo "  ⏭️  跳过已存在文件（保留你的数据）：$dst"
  else
    cp "$src" "$dst"
    echo "  ✨ 已初始化模板：$dst"
  fi
}

# ===== 部署指纹标记（与 App 一键部署同格式：.oneday-kit-managed.json）=====
KIT_MARKER="$DATA_DIR/.oneday-kit-managed.json"

kit_sha256() {
  python3 -I -B -c 'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"
}

# 用法：kit_marker_get files|config <key> <field> → 值（无则空）
kit_marker_get() {
  python3 -I -B - "$KIT_MARKER" "$1" "$2" "$3" <<'PYEOF' 2>/dev/null || true
import json, sys
try:
    m = json.load(open(sys.argv[1], encoding="utf-8"))
    print(((m.get(sys.argv[2]) or {}).get(sys.argv[3]) or {}).get(sys.argv[4]) or "")
except Exception:
    print("")
PYEOF
}

# 用法：kit_marker_put files|config <key> <field> <value>
kit_marker_put() {
  python3 -I -B - "$KIT_MARKER" "$1" "$2" "$3" "$4" "$KIT_VERSION_LABEL" <<'PYEOF'
import json, sys
path, kind, key, field, value, ver = sys.argv[1:7]
try:
    m = json.load(open(path, encoding="utf-8"))
except Exception:
    m = {}
m.setdefault("config", {})
m.setdefault("files", {})
m["kitVersion"] = ver
m[kind].setdefault(key, {})[field] = value
with open(path, "w", encoding="utf-8") as f:
    json.dump(m, f, ensure_ascii=False, indent=2, sort_keys=True)
PYEOF
}

# 三档覆盖：缺失→装；已是新版→跳过；与指纹一致（包旧版没改过）→备份后升级；
# 其余（你改过）→跳过并提示，KIT_FORCE=1 可强行覆盖（仍留备份）。
install_identity_file() {
  local src="$1"
  local dst="$2"
  local stamp
  stamp="$(date +%Y%m%d)"
  local rel="${dst#$DATA_DIR/}"
  if [ "$DRY_RUN" = true ]; then
    if [ -f "$dst" ]; then
      echo "  [三档判定后处理] ${dst}（包旧版将备份升级、你改过的将跳过保留）"
    else
      echo "  [将创建] $dst"
    fi
    return
  fi
  mkdir -p "$(dirname "$dst")"
  local src_hash
  src_hash="$(kit_sha256 "$src")"
  if [ ! -f "$dst" ]; then
    cp "$src" "$dst"
    kit_marker_put files "$rel" writtenHash "$src_hash"
    echo "  ✅ 已部署身份/规矩文件：$dst"
    return
  fi
  local cur_hash
  cur_hash="$(kit_sha256 "$dst")"
  if [ "$cur_hash" = "$src_hash" ]; then
    kit_marker_put files "$rel" writtenHash "$src_hash"
    echo "  ⏭️  已是最新，跳过：$dst"
    return
  fi
  local written_hash
  written_hash="$(kit_marker_get files "$rel" writtenHash)"
  if [ "$cur_hash" = "$written_hash" ] || [ "${KIT_FORCE:-}" = "1" ]; then
    cp "$dst" "$dst.stock-$stamp"
    cp "$src" "$dst"
    kit_marker_put files "$rel" writtenHash "$src_hash"
    echo "  ✅ 已升级身份/规矩文件（原版备份为 $dst.stock-${stamp}）：$dst"
    return
  fi
  echo "  ⚠️  跳过你改过的文件（保留你的版本）：$dst"
  echo "      新版在 ${src}；确认要换可先自行备份，或设 KIT_FORCE=1 重跑。"
}

if [ "$SKILLS_ONLY" = false ]; then
  echo ""
  echo "--- 初始化主目录和工作区模板（已有记忆文件只读）---"
  if [ "$DRY_RUN" = false ]; then
    mkdir -p "$DATA_DIR" \
             "$TARGET_WORKSPACE/memory/people" \
             "$TARGET_WORKSPACE/memory/scenes" \
             "$TARGET_WORKSPACE/briefings" \
             "$TARGET_WORKSPACE/deliverables"
  fi

  # 关键修复（v4.0）：Hermes Layer 1 只从 $HERMES_HOME/SOUL.md 加载人格，
  # 必须写入主目录 $DATA_DIR/SOUL.md；工作区保留同步副本便于查看。
  install_identity_file "$SRC_STANDING/SOUL.md" "$DATA_DIR/SOUL.md"
  install_identity_file "$SRC_STANDING/SOUL.md" "$TARGET_WORKSPACE/SOUL.md"
  install_identity_file "$SRC_STANDING/SYSTEM_PROMPT.md" "$DATA_DIR/SYSTEM_PROMPT.md"
  install_identity_file "$SRC_STANDING/SYSTEM_PROMPT.md" "$TARGET_WORKSPACE/SYSTEM_PROMPT.md"
  install_identity_file "$SRC_STANDING/AGENTS.md" "$TARGET_WORKSPACE/AGENTS.md"
  install_identity_file "$SRC_STANDING/IDENTITY.md" "$TARGET_WORKSPACE/IDENTITY.md"

  copy_if_missing "$SRC_STANDING/MEMORY.md" "$TARGET_WORKSPACE/MEMORY.md"
  copy_if_missing "$SRC_STANDING/INBOX.md" "$TARGET_WORKSPACE/INBOX.md"
  copy_if_missing "$SRC_STANDING/memory/people/INDEX.md" "$TARGET_WORKSPACE/memory/people/INDEX.md"
  copy_if_missing "$SRC_STANDING/memory/people/_template.md" "$TARGET_WORKSPACE/memory/people/_template.md"
  copy_if_missing "$SRC_STANDING/memory/scenes/work.md" "$TARGET_WORKSPACE/memory/scenes/work.md"
  copy_if_missing "$SRC_STANDING/deliverables/README.md" "$TARGET_WORKSPACE/deliverables/README.md"
  copy_if_missing "$SRC_TEMPLATES/PROACTIVE_PREFERENCES.md" "$TARGET_WORKSPACE/PROACTIVE_PREFERENCES.md"
  copy_if_missing "$SRC_TEMPLATES/profiles-presets.json" "$TARGET_WORKSPACE/profiles-presets.json"
  copy_if_missing "$SRC_TEMPLATES/config-recommended.yaml" "$TARGET_WORKSPACE/config-templates/config-recommended.yaml"
fi

# 2.5 补齐 ~/.hermes/config.yaml 的 tool_search 与 agent.system_prompt（只补缺失，不覆盖已有自定义）
apply_recommended_config() {
  local cfg="$DATA_DIR/config.yaml"
  local prompt_file="$DATA_DIR/SYSTEM_PROMPT.md"
  if [ ! -f "$cfg" ]; then
    echo "  ℹ️ 未找到 ${cfg}，跳过配置自动补齐（Hermes 首启生成后可重跑本脚本补齐）"
    return 0
  fi
  python3 -I -B - "$cfg" "$prompt_file" "$KIT_MARKER" "$KIT_VERSION_LABEL" <<'PYEOF'
import hashlib, json, re, sys
cfg_path, prompt_path, marker_path, kit_ver = sys.argv[1:5]
text = open(cfg_path, encoding="utf-8").read()
changed, notes = [], []

def sha(s):
    return hashlib.sha256(s.encode("utf-8")).hexdigest()

try:
    marker = json.load(open(marker_path, encoding="utf-8"))
except Exception:
    marker = {}
marker.setdefault("config", {})
marker.setdefault("files", {})
marker["kitVersion"] = kit_ver

if not re.search(r"^tool_search\s*:", text, re.MULTILINE):
    text = text.rstrip() + "\n\ntool_search:\n  enabled: true\n"
    changed.append("tool_search.enabled=true")

# agent.system_prompt：三档——缺失补；与指纹一致（包旧版）静默升级；改过则保留并提示
prompt_body = open(prompt_path, encoding="utf-8").read().strip()
new_hash = sha(prompt_body)
indented = "\n".join("    " + ln if ln else "" for ln in prompt_body.splitlines())
new_block = "  system_prompt: |\n" + indented + "\n"
block_re = re.compile(r"^  system_prompt: \|\n((?:(?:    .*)?\n)+)", re.MULTILINE)
m = block_re.search(text)
if m:
    cur_body = "\n".join(
        (ln[4:] if ln.startswith("    ") else ln) for ln in m.group(1).splitlines()
    ).strip()
    cur_hash = sha(cur_body)
    entry = marker["config"].get("agent.system_prompt") or {}
    if cur_hash == new_hash:
        entry.setdefault("writtenHash", new_hash)
        marker["config"]["agent.system_prompt"] = entry
    elif entry.get("writtenHash") == cur_hash:
        text = text[:m.start()] + new_block + text[m.end():]
        marker["config"]["agent.system_prompt"] = {"writtenHash": new_hash}
        changed.append("agent.system_prompt 已升级到新版")
    else:
        notes.append("agent.system_prompt 你改过，已保留你的版本（新版底座未覆盖）")
elif not re.search(r"^\s*system_prompt\s*:", text, re.MULTILINE):
    if re.search(r"^agent\s*:\s*$", text, re.MULTILINE):
        text = re.sub(r"(^agent\s*:\s*\n)", lambda match: match.group(1) + new_block, text, count=1, flags=re.MULTILINE)
    else:
        text = text.rstrip() + "\n\nagent:\n" + new_block
    marker["config"]["agent.system_prompt"] = {"writtenHash": new_hash}
    changed.append("agent.system_prompt (SYSTEM_PROMPT.md)")
else:
    notes.append("agent.system_prompt 已有自定义值（非块格式），已保留不覆盖")

# agent.coding_context=off：只补缺失
if not re.search(r"^\s*coding_context\s*:", text, re.MULTILINE):
    if re.search(r"^agent\s*:\s*$", text, re.MULTILINE):
        text = re.sub(r"(^agent\s*:\s*\n)", r'\1  coding_context: "off"\n', text, count=1, flags=re.MULTILINE)
        marker["config"]["agent.coding_context"] = {"writtenHash": sha("off")}
        changed.append("agent.coding_context=off（关闭本体编程代理段）")

open(cfg_path, "w", encoding="utf-8").write(text)
with open(marker_path, "w", encoding="utf-8") as f:
    json.dump(marker, f, ensure_ascii=False, indent=2, sort_keys=True)
if changed:
    print("  ✅ 已自动补齐/升级 config.yaml：" + "、".join(changed))
else:
    print("  ℹ️ config.yaml 关键项已齐，保留你的现有配置不覆盖")
for n in notes:
    print("  ⚠️  " + n)
PYEOF
}

if [ "$SKILLS_ONLY" = false ]; then
  echo ""
  echo "--- 补齐 Hermes config.yaml（tool_search + agent.system_prompt）---"
  if [ "$DRY_RUN" = true ]; then
    echo "[预览模式] 将在 $DATA_DIR/config.yaml 缺失时自动补齐 tool_search.enabled=true 与 agent.system_prompt"
  else
    apply_recommended_config
  fi
fi

# 3. 安装语音听写引擎（faster-whisper）
STT_READY=false
find_hermes_python() {
  local cand hb
  for cand in "$DATA_DIR/venv/bin/python" "$DATA_DIR/.venv/bin/python"; do
    if [ -x "$cand" ]; then
      echo "$cand"
      return 0
    fi
  done
  if command -v hermes >/dev/null 2>&1; then
    hb="$(head -n 1 "$(command -v hermes)" 2>/dev/null | sed -n 's/^#!//p')"
    case "$hb" in
      *python*)
        if [ -x "$hb" ]; then
          echo "$hb"
          return 0
        fi
        ;;
    esac
  fi
  return 1
}

install_stt_engine() {
  local py="$1"
  if "$py" -c "import faster_whisper" >/dev/null 2>&1; then
    echo "  ✅ faster-whisper 已安装，跳过重复安装"
  else
    "$py" -m pip install "faster-whisper==1.2.1" || return 1
  fi
  HF_ENDPOINT="${HF_ENDPOINT:-https://hf-mirror.com}" "$py" -c "from huggingface_hub import snapshot_download; snapshot_download('Systran/faster-whisper-base')" || return 1
}

apply_stt_config() {
  local cfg="$DATA_DIR/config.yaml"
  if [ ! -f "$cfg" ]; then
    return 0
  fi
  python3 -I -B - "$cfg" <<'PYEOF'
import re, sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
lines = text.splitlines()
prompt_line = '  initial_prompt: "以下是简体中文普通话对话，请用简体字转写输出。"'
start = None
for i, ln in enumerate(lines):
    if re.match(r"^stt\s*:\s*$", ln):
        start = i
        break
if start is None:
    lines += ["", "stt:", "  language: zh", prompt_line]
    open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print("  ✅ 已写入 stt 配置：language=zh + 简体中文 initial_prompt")
    sys.exit(0)
end = start + 1
while end < len(lines) and (lines[end].startswith(" ") or lines[end].strip() == ""):
    end += 1
block = lines[start + 1:end]
has_lang = any(re.match(r"\s+language\s*:", b) for b in block)
has_prompt = any(re.match(r"\s+initial_prompt\s*:", b) for b in block)
insert = []
if not has_lang:
    insert.append("  language: zh")
if not has_prompt:
    insert.append(prompt_line)
if insert:
    lines[start + 1:start + 1] = insert
    open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print("  ✅ 已补齐 stt 配置：" + "、".join(insert))
PYEOF
}

if [ "$SKILLS_ONLY" = true ]; then
  if [ "$DRY_RUN" = true ]; then
    echo "预览完成，未写入文件。"
  else
    echo "技能安装完成，未创建定时任务。"
  fi
  exit 0
fi

echo ""
echo "--- 安装语音听写引擎（语音通话必需，本步失败不中断安装）---"
if [ "$DRY_RUN" = true ]; then
  echo "[预览模式] 将把 faster-whisper==1.2.1 装入 Hermes 的 Python 环境、预下载 base 模型，并补齐 stt 中文配置"
else
  HERMES_PY="$(find_hermes_python || true)"
  if [ -z "$HERMES_PY" ]; then
    echo "  ⚠️ 未找到 Hermes 的 Python 环境，听写引擎未安装！装好 Hermes 后重跑本脚本即可补装。"
  elif install_stt_engine "$HERMES_PY"; then
    apply_stt_config
    STT_READY=true
    echo "  ✅ 语音听写引擎就绪（faster-whisper==1.2.1 + base 模型 + 中文配置）"
  else
    echo "  ⚠️ 听写引擎安装失败（网络问题最常见），可换网络后重跑本脚本补装。"
  fi
fi

# 4. 保留服务器已有配置，只检查 Dashboard 登录信息与数据目录权限。
GATE_CHECKED=false
gate_var_present() {
  local name="$1"
  [ -n "${!name:-}" ] || {
    [ -f "$DATA_DIR/.env" ] && grep -q "^${name}=." "$DATA_DIR/.env"
  }
}

echo ""
echo "--- 检查数据目录和 Dashboard 登录配置 ---"
if [ "$DRY_RUN" = true ]; then
  echo "[预览模式] 将收紧 $DATA_DIR 权限为 0700，并检查 Dashboard 登录配置。"
elif [ ! -d "$DATA_DIR" ]; then
  echo "  ⚠️ 未找到 Hermes 数据目录 ${DATA_DIR}，跳过收尾步骤。"
else
  GATE_CHECKED=true
  chmod 0700 "$DATA_DIR"
  PERM="$(stat -c '%a' "$DATA_DIR" 2>/dev/null || stat -f '%Lp' "$DATA_DIR")"
  if [ "$PERM" != "700" ]; then
    echo "  ❌ 数据目录权限收紧失败：$DATA_DIR 当前权限为 ${PERM}（需要 0700）。" >&2
    exit 1
  fi
  echo "  ✅ 数据目录权限已收紧为 0700 并回读确认（${DATA_DIR}）"
fi

echo ""
echo "=================================================="
if [ "$DRY_RUN" = true ]; then
  echo "👀 预览完成，未写入任何文件。去掉 --dry-run 即可正式安装。"
else
  echo "有天 Hodie 部署步骤已完成。请核对上方保留项和可选组件的安装结果。"
  echo "  1. 等当前任务完成后重启 Hermes Dashboard 和网关，使新配置与插件生效。"
  echo "  2. 打开 有天 →「设置 → 技能」，核对本次安装结果及上文的保留提示。"
  echo "  3. 打开 有天 →「对话」，直接开始与天天协作。"
  echo "  4. 如需 Notion 等 OAuth 连接器：在 config.yaml 里补 dashboard.public_url 为你的公网域名（如 https://hermes.example.com），否则授权回调会落到局域网地址被拒。"
  echo ""
  if [ "$GATE_CHECKED" = true ]; then
    if ! gate_var_present HERMES_DASHBOARD_BASIC_AUTH_USERNAME ||
       ! gate_var_present HERMES_DASHBOARD_BASIC_AUTH_PASSWORD; then
      echo "  未在当前环境中找到完整的 Dashboard 账号配置。若已在宿主配置，可直接验证登录。"
    fi
    echo "  在有天中用 Dashboard 地址和账号登录。反向代理需支持 /api/ws 的 WebSocket 升级。"
  fi
  if [ "$STT_READY" = true ]; then
    echo "🎧 语音通话听写：已就绪 ✅"
  else
    echo "🎧 语音通话听写：未就绪 ⚠️（文字对话不受影响）"
  fi
fi
echo "=================================================="
