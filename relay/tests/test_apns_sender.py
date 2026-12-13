import base64
import json
import tempfile
import sys
import types
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import apns_sender


class SenderTests(unittest.TestCase):
    def test_provider_token_has_valid_es256_signature(self):
        try:
            from cryptography.hazmat.primitives import hashes, serialization
            from cryptography.hazmat.primitives.asymmetric import ec
            from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
        except ImportError:
            self.skipTest("cryptography dependency is not installed")
        key = ec.generate_private_key(ec.SECP256R1())
        pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption())
        with tempfile.NamedTemporaryFile() as file:
            file.write(pem)
            file.flush()
            jwt = apns_sender.provider_token("TEAM", "KEY", file.name, now=12345)
        header, claims, signature = jwt.split(".")
        decode = lambda value: base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
        self.assertEqual(json.loads(decode(header)), {"alg": "ES256", "kid": "KEY"})
        self.assertEqual(json.loads(decode(claims)), {"iss": "TEAM", "iat": 12345})
        raw = decode(signature)
        self.assertEqual(len(raw), 64)
        der = encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
        key.public_key().verify(der, (header + "." + claims).encode(), ec.ECDSA(hashes.SHA256()))

    def test_routes_to_correct_apple_endpoint_and_checks_acceptance(self):
        calls = []
        class Client:
            def __init__(self, **kwargs):
                calls.append(kwargs)
            def __enter__(self): return self
            def __exit__(self, *args): pass
            def post(self, url, **kwargs):
                calls.append((url, kwargs))
                return types.SimpleNamespace(http_version="HTTP/2", status_code=200)
        fake_httpx = types.SimpleNamespace(Client=Client)
        with patch.dict(sys.modules, {"httpx": fake_httpx}), patch.object(apns_sender, "provider_token", return_value="jwt"):
            for env in ("sandbox", "production"):
                apns_sender.send("ab" * 32, env, "site.example.app", b'{}', "team", "key", "path")
        self.assertTrue(calls[1][0].startswith("https://api.sandbox.push.apple.com/"))
        self.assertTrue(calls[3][0].startswith("https://api.push.apple.com/"))
        self.assertEqual(calls[1][1]["headers"]["apns-topic"], "site.example.app")
        self.assertEqual(calls[1][1]["headers"]["apns-push-type"], "alert")

    def test_bad_environment_does_not_send(self):
        with patch.dict(sys.modules, {"httpx": types.SimpleNamespace()}):
            with self.assertRaises(ValueError):
                apns_sender.send("ab" * 32, "invalid", "site.example.app", b'{}', "team", "key", "path")

    def test_rejected_response_is_failure(self):
        class Client:
            def __init__(self, **kwargs): pass
            def __enter__(self): return self
            def __exit__(self, *args): pass
            def post(self, *args, **kwargs):
                return types.SimpleNamespace(http_version="HTTP/2", status_code=403)
        with patch.dict(sys.modules, {"httpx": types.SimpleNamespace(Client=Client)}), patch.object(apns_sender, "provider_token", return_value="jwt"):
            with self.assertRaises(RuntimeError):
                apns_sender.send("ab" * 32, "production", "site.example.app", b'{}', "team", "key", "path")

if __name__ == "__main__":
    unittest.main()
