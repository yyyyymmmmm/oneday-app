"""Send one APNs alert. Credentials are read from environment, payload from stdin."""
import argparse
import base64
import json
import os
import re
import sys
import time


def _b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def provider_token(team_id, key_id, key_path, now=None):
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
    with open(key_path, "rb") as key_file:
        key = serialization.load_pem_private_key(key_file.read(), password=None)
    if not isinstance(key, ec.EllipticCurvePrivateKey) or not isinstance(key.curve, ec.SECP256R1):
        raise ValueError("APNs key must be a P-256 private key")
    header = _b64(json.dumps({"alg": "ES256", "kid": key_id}, separators=(",", ":")).encode())
    claims = _b64(json.dumps({"iss": team_id, "iat": int(time.time() if now is None else now)}, separators=(",", ":")).encode())
    message = (header + "." + claims).encode("ascii")
    r, s = decode_dss_signature(key.sign(message, ec.ECDSA(hashes.SHA256())))
    return message.decode("ascii") + "." + _b64(r.to_bytes(32, "big") + s.to_bytes(32, "big"))


def send(token, environment, bundle_id, payload, team_id, key_id, key_path):
    import httpx
    if not re.fullmatch(r"[0-9a-fA-F]{64,256}", token):
        raise ValueError("invalid device token")
    if environment not in ("sandbox", "development", "production"):
        raise ValueError("invalid APNs environment")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{0,254}", bundle_id):
        raise ValueError("invalid bundle ID")
    host = "api.push.apple.com" if environment == "production" else "api.sandbox.push.apple.com"
    jwt = provider_token(team_id, key_id, key_path)
    headers = {"authorization": "bearer " + jwt, "apns-topic": bundle_id,
               "apns-push-type": "alert", "apns-priority": "10"}
    with httpx.Client(http2=True, timeout=15.0) as client:
        response = client.post("https://" + host + "/3/device/" + token,
                               headers=headers, content=payload)
    if response.http_version != "HTTP/2" or response.status_code != 200:
        raise RuntimeError("APNs rejected notification or HTTP/2 unavailable (HTTP %s)" % response.status_code)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--token", required=True)
    parser.add_argument("--environment", required=True)
    parser.add_argument("--bundle-id", required=True)
    args = parser.parse_args()
    try:
        payload = sys.stdin.buffer.read(4097)
        if len(payload) > 4096 or not isinstance(json.loads(payload), dict):
            raise ValueError("invalid APNs payload")
        send(args.token, args.environment, args.bundle_id, payload,
             os.environ["ONEDAY_APNS_TEAM_ID"], os.environ["ONEDAY_APNS_KEY_ID"],
             os.environ["ONEDAY_APNS_KEY_PATH"])
    except Exception as error:
        print("APNs send failed: " + type(error).__name__, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
