import base64, json, os, sys, tempfile, unittest
from pathlib import Path
os.environ["ONEDAY_PUSH_SEAL_KEY"] = base64.b64encode(bytes(range(32))).decode()
os.environ["ONEDAY_RELAY_DB"] = str(Path(tempfile.mkdtemp()) / "r.db")
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "plugin" / "oneday"))
import core, relay
def seal(inst, payload):
    return core.aes_gcm_seal(core.seal_key(), json.dumps(payload).encode(), aad=inst.encode())
class RelayTest(unittest.TestCase):
    def test_register_push_unconfigured_sender_is_honest(self):
        env = seal("inst-1", {"device_token": "tok", "environment": "sandbox", "bundle_id": "x"})
        self.assertNotIn("tok", str(env))
        self.assertTrue(relay.register("inst-1", env)["registered"])
        code, obj = relay.push("inst-1", seal("inst-1", {"title": "t", "body": "secret"}))
        self.assertEqual(code, 503); self.assertEqual(obj["error"], "apns_sender_not_configured")
        code, _ = relay.push("nope", seal("nope", {"title": "t", "body": "b"}))
        self.assertEqual(code, 404)
if __name__ == "__main__": unittest.main()
