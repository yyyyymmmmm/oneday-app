#!/usr/bin/env python3
"""hermes-kit 内容对账门：逐文件比对 App/Resources/hermes-kit-cn-v4.0.zip
与源码目录 hermes-native-skills-cn/，任一文件缺失/多余/字节不一致即 FAIL。

用法：python3 Scripts/verify-kit-zip.py [--zip App/Resources/hermes-kit-cn-v4.0.zip]
     [--src hermes-native-skills-cn] [--crc-only]
默认逐字节 cmp；--crc-only 只比 CRC32（不读 zip 内容，速度快）。
"""
import argparse, os, sys, zipfile, zlib

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--zip", default="App/Resources/hermes-kit-cn-v4.0.zip")
    ap.add_argument("--src", default="hermes-native-skills-cn")
    ap.add_argument("--crc-only", action="store_true")
    args = ap.parse_args()

    src_files = {}
    for root, dirs, names in os.walk(args.src):
        dirs.sort()
        for n in sorted(names):
            full = os.path.join(root, n)
            src_files[os.path.relpath(full, args.src).replace(os.sep, "/")] = full
    # 部署包自带 OneDay 插件：母本在仓根 plugin/oneday，zip 内落 plugin/oneday/
    plugin_src = os.path.join(os.path.dirname(os.path.normpath(args.src)), "plugin", "oneday")
    if os.path.isdir(plugin_src):
        for root, dirs, names in os.walk(plugin_src):
            dirs[:] = [d for d in sorted(dirs) if d != "__pycache__"]
            for n in sorted(names):
                if n.endswith(".pyc"):
                    continue
                full = os.path.join(root, n)
                arc = "plugin/oneday/" + os.path.relpath(full, plugin_src).replace(os.sep, "/")
                src_files[arc] = full

    with zipfile.ZipFile(args.zip) as z:
        zip_infos = {i.filename: i for i in z.infolist() if not i.is_dir()}
        # Accept either a flat package or the historical enclosing directory.
        prefix = os.path.basename(os.path.normpath(args.src)) + "/"
        if zip_infos and all(name.startswith(prefix) for name in zip_infos):
            zip_infos = {name[len(prefix):]: info for name, info in zip_infos.items()}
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
                if z.read(arc) != data:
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
