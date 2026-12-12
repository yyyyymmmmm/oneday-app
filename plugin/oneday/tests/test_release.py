"""Version validation is read-only and runs without a checkout or installer."""
import importlib.util
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[3]
VERIFY = ROOT / "Scripts/verify-kit-zip.py"


@unittest.skipUnless(VERIFY.is_file(), "release source required")
class ReleaseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location("hodie_release_check", VERIFY)
        cls.verify = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.verify)
        cls.files = {}
        for name in ("plugin/oneday/plugin.yaml", "plugin/oneday/dashboard/manifest.json",
                     "plugin/oneday/core.py", "plugin/oneday/README.md", "README.md",
                     "CHANGELOG.md", "QUICKSTART-新用户5分钟上手.md"):
            base = ROOT if name.startswith("plugin/") else ROOT / "hermes-native-skills-cn"
            cls.files[name] = (base / name).read_text(encoding="utf-8")

    def test_release_matches_descriptor(self):
        version = self.verify.release_version(self.files.__getitem__)
        source = self.files["plugin/oneday/plugin.yaml"]
        self.assertEqual(version, re.search(r'(?m)^version: "([^"]+)"$', source).group(1))
        self.assertEqual(self.verify.archive_name(version), f"hodie-kit-cn-v{version}.zip")

    def test_reject_mixed_releases(self):
        version = self.verify.release_version(self.files.__getitem__)
        for name, content in self.files.items():
            with self.subTest(name=name):
                mixed = self.files.copy()
                mixed[name] = content.replace(version, "9999.0.0", 1)
                with self.assertRaises(ValueError):
                    self.verify.release_version(mixed.__getitem__)

    def test_reject_duplicate_version_or_unrelated_dashboard(self):
        mixed = self.files.copy()
        mixed["plugin/oneday/plugin.yaml"] += '\nversion: "9999.0.0"\n'
        with self.assertRaises(ValueError):
            self.verify.release_version(mixed.__getitem__)
        mixed = self.files.copy()
        key = "plugin/oneday/dashboard/manifest.json"
        mixed[key] = json.dumps({**json.loads(mixed[key]), "name": "other"})
        with self.assertRaises(ValueError):
            self.verify.release_version(mixed.__getitem__)
