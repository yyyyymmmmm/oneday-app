"""Hodie SSH storage uses ephemeral test identities and test directories."""
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

try:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
except ImportError:
    Ed25519PrivateKey = None

spec = importlib.util.spec_from_file_location(
    "hodie_test_ssh_storage", Path(__file__).resolve().parents[1] / "ssh_storage.py"
)
storage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(storage)


@unittest.skipUnless(os.name == "posix" and Ed25519PrivateKey, "Requires POSIX and cryptography")
class SSHStorageTest(unittest.TestCase):
    key_id = "vps_ssh-123"

    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.home = Path(root.name)
        home = patch.object(storage, "_home", return_value=self.home)
        home.start()
        self.addCleanup(home.stop)
        self.key = Ed25519PrivateKey.generate().private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH,
            serialization.NoEncryption()
        ).decode()

    def test_lifecycle_and_isolation(self):
        self.assertEqual(storage.key_status(self.key_id), {"configured": False})
        result = storage.save_key(self.key_id, self.key)
        self.assertNotIn("PRIVATE", json.dumps(result))
        self.assertTrue(result["public_key"].startswith("ssh-ed25519 "))
        path = Path(result["path"])
        self.assertEqual(path.parent, self.home / "vault/.ssh/hodie-v1")
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(storage.save_key(self.key_id, self.key), result)
        self.assertEqual(storage.key_status(self.key_id), result)
        other = self.home / "other"
        other.mkdir()
        with patch.object(storage, "_home", return_value=other):
            self.assertEqual(storage.key_status(self.key_id), {"configured": False})
            storage.delete_key(self.key_id)
        self.assertTrue(path.exists())
        self.assertTrue(storage.delete_key(self.key_id)["ok"])
        self.assertFalse(path.exists())

    def test_target_bound_to_exact_key(self):
        result = storage.save_key(self.key_id, self.key)
        public = result["public_key"]
        for host, port, user, key in (("host", 22, "user", "wrong"), ("-o", 22, "user", public),
                                      ("host", 0, "user", public), ("host", 22, "a@b", public)):
            with self.assertRaises(ValueError):
                storage.save_target(self.key_id, host, port, user, key)
        updated = storage.save_target(self.key_id, "example.test", 2222, "user", public)
        self.assertEqual(updated, {**result, "host": "example.test", "port": 2222, "username": "user"})
        self.assertEqual(storage.key_status(self.key_id), updated)
        other = Ed25519PrivateKey.generate().private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH,
            serialization.NoEncryption()
        ).decode()
        renewed = storage.save_key(self.key_id, other)
        self.assertNotIn("host", renewed)
        with self.assertRaises(ValueError):
            storage.save_target(self.key_id, "example.test", 2222, "user", public)
        self.assertEqual(storage.key_status(self.key_id), renewed)

    def test_invalid_entries(self):
        for key_id in ("", "box", "../vps_ssh-a", "vps_ssh-../file", "vps_ssh-."):
            with self.assertRaises(ValueError):
                storage.save_key(key_id, self.key)
        with self.assertRaisesRegex(ValueError, "^SSH key unavailable$"):
            storage.save_key(self.key_id, "test-invalid-do-not-print")
        outside = self.home / "other"
        outside.mkdir()
        (self.home / "vault").symlink_to(outside)
        with self.assertRaises(ValueError):
            storage.save_key(self.key_id, self.key)
        self.assertEqual(list(outside.iterdir()), [])

    def test_preserve_foreign_keys(self):
        path = Path(storage.save_key(self.key_id, self.key)["path"])
        copy = path.parent / "other"
        os.link(path, copy)
        with self.assertRaises(ValueError):
            storage.delete_key(self.key_id)
        copy.unlink()
        path.chmod(0o640)
        with self.assertRaises(ValueError):
            storage.key_status(self.key_id)
        path.chmod(0o600)
        path.write_text("foreign")
        with self.assertRaises(ValueError):
            storage.save_key(self.key_id, self.key)
        with self.assertRaises(ValueError):
            storage.delete_key(self.key_id)
        path.rename(copy)
        path.symlink_to(copy)
        with self.assertRaises(ValueError):
            storage.delete_key(self.key_id)
        self.assertEqual(copy.read_text(), "foreign")
