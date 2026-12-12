"""Exercise the packaged installer with a disposable Hermes home and a recording CLI."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

BASE = Path(__file__).resolve().parents[1]
KIT = BASE.parents[1] / "hermes-native-skills-cn"


@unittest.skipUnless((KIT / "install-to-hermes.sh").is_file(), "source kit required")
class InstallerTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.home = self.root / "档案 1"
        self.target = self.home / "plugins" / "oneday"
        self.kit = self.root / "有天"
        self.src = self.kit / "plugin" / "oneday"
        shutil.copytree(KIT, self.kit)
        shutil.copytree(BASE, self.src, ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".DS_Store"))
        hermes = self.root / "hermes"
        hermes.write_text('#!/bin/sh\necho "$*" >> "$HERMES_HOME/calls"\nexit "${EXIT_CODE:-0}"\n')
        hermes.chmod(0o700)

    def install(self, *opts, fail=False, code=0):
        env = {"HERMES_HOME":str(self.home), "HOME":str(self.root), "EXIT_CODE":str(code),
               "PATH":str(self.root) + ":/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL":"en_US.UTF-8"}
        result = subprocess.run(["bash", str(self.kit / "install-to-hermes.sh"), *opts],
                               cwd=self.root, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode != 0, fail, result.stdout + result.stderr)
        return result.stdout

    def test_plugin_only_idempotency_and_backup(self):
        self.install("--plugin-only", "--dry-run")
        self.assertFalse(self.home.exists())
        self.install("--plugin-only")
        self.assertFalse((self.home/"skills").exists())
        self.assertFalse((self.home/"workspace").exists())
        self.assertEqual((self.home/"calls").read_text().strip(), "plugins enable oneday")
        user = self.target / "preserve.txt"
        user.write_text("untouched")
        user.chmod(0o600)
        self.assertIn("已安装同一版本", self.install("--plugin-only"))
        (self.target / "core.py").write_text("# previous")
        self.install("--plugin-only")
        self.assertEqual(user.read_text(), "untouched")
        self.assertEqual(user.stat().st_mode & 0o777, 0o600)
        backup = list((self.home / "plugin-backups").glob("*/oneday/core.py"))
        self.assertEqual(len(backup), 1)
        self.assertEqual(backup[0].read_text(), "# previous")
        (self.target / "core.py").write_text("# rollback")
        self.install("--plugin-only", code=1, fail=True)
        self.assertEqual((self.target / "core.py").read_text(), "# rollback")

    def test_reject_links_missing_source_and_conflicting_flags(self):
        self.install("--plugin-only", "--without-plugin", fail=True)
        self.install("--with-plugin", "--without-plugin", fail=True)
        self.install("--plugin-only", "--skills-only", fail=True)
        trap = self.src / "foreign"
        trap.symlink_to(self.root)
        self.install("--plugin-only", fail=True)
        trap.unlink()
        self.target.mkdir(parents=True)
        (self.target / "file").symlink_to(self.root)
        self.install("--plugin-only", fail=True)
        self.assertFalse((self.home/"calls").exists())
        (self.src/"core.py").unlink()
        self.install("--plugin-only", fail=True)

    def test_reject_mixed_release_before_writing(self):
        readme = self.kit / "README.md"
        readme.write_text("# 有天中文个人部署包 v9999.0.0\n")
        self.install("--plugin-only", fail=True)
        self.assertFalse(self.home.exists())
        self.install("--skills-only", fail=True)
        self.assertFalse(self.home.exists())

    def test_separate_and_combined_skills(self):
        self.install("--skills-only")
        self.assertFalse(self.target.exists())
        self.assertTrue((self.home/"skills").is_dir())
        self.install("--skills-only", "--full", "--with-plugin")
        self.assertTrue((self.target/"core.py").exists())
        self.assertFalse((self.home/"SOUL.md").exists())
        self.assertFalse((self.home/"config.yaml").exists())

    def test_full_install_retains_memory_and_customizations(self):
        self.home.mkdir()
        workspace = self.home / "workspace"
        workspace.mkdir()
        (workspace/"MEMORY.md").write_text("user")
        (self.home/"SOUL.md").write_text("mine")
        (self.home/"config.yaml").write_text("agent:\n  max_turns: 50\n")
        self.install("--without-plugin")
        self.assertFalse(self.target.exists())
        self.assertFalse((self.home/"MEMORY.md").exists())
        self.assertEqual((workspace/"MEMORY.md").read_text(), "user")
        self.assertEqual((self.home/"SOUL.md").read_text(), "mine")
        config = (self.home/"config.yaml").read_text()
        self.assertNotIn("platform_hints", config)
        self.assertIn("system_prompt:", config)
        self.assertIn("max_turns: 50", config)
        self.install()
        self.assertEqual((self.home/"config.yaml").read_text(), config)
        self.assertTrue((self.target/"core.py").exists())
