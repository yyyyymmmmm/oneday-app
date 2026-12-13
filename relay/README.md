# OneDay push relay

Use this service with a [push-enabled build](../backend/PUSH.md) and the included APNs sender. Personal Team builds rely on foreground chat recovery.

## Configuration

Run `python3 -B relay/relay.py` from the repository root. The [relay](relay.py) imports the envelope routines from [plugin/oneday/core.py](../plugin/oneday/core.py). It listens on `127.0.0.1`. A containerized plugin needs a route to the relay from its own network environment.

| Variable | Purpose |
| --- | --- |
| `ONEDAY_PUSH_SEAL_KEY` | Base64-encoded 32-byte key shared with the plugin. |
| `ONEDAY_RELAY_PORT` | Local port, default `8791`. |
| `ONEDAY_RELAY_DB` | SQLite path, default `relay.db` in the working directory. Use a private persistent location outside the checkout. |
| `ONEDAY_APNS_SENDER_CMD` | Sender command with `{token}`, `{environment}` and `{bundle_id}` placeholders. The relay splits it on whitespace and passes the APNs JSON payload on stdin. The subprocess timeout is 20 seconds. |

The included `relay/apns_sender.py` sends alert payloads to Apple over HTTP/2. Install its dependencies in the relay environment with `python3 -m pip install -r relay/requirements.txt`. Set `ONEDAY_APNS_TEAM_ID`, `ONEDAY_APNS_KEY_ID`, and `ONEDAY_APNS_KEY_PATH` to the Apple team ID, APNs key ID and the private `.p8` file. Keep the key outside the repository, readable only by the relay account. Set `ONEDAY_APNS_SENDER_CMD` to the absolute paths of that environment's Python and `relay/apns_sender.py`, followed by `--token {token} --environment {environment} --bundle-id {bundle_id}`. Command arguments are split on whitespace, so use paths without spaces. The sender checks for an HTTP/2 200 response from Apple. Apple accepting a request is not proof the phone displayed it.

Set `ONEDAY_PUSH_RELAY_URL` on the plugin side. The plugin posts `installation` and an encrypted `envelope` to `/v1/register` and `/v1/push`. The relay decrypts both with the installation identifier as associated data. SQLite stores the decrypted device token, environment and bundle ID. Limit access to the database, backups and sender process arguments. Revoking a device on the plugin leaves the relay record in place.

## Verification

- `GET /healthz` indicates whether a sender command is configured. Test sender credentials and device delivery separately.
- `POST /v1/push` returns 404 for unknown installations, 503 for a missing sender and 502 for a nonzero sender exit. A zero exit produces `delivered`. Verify receipt on the device before recording a successful end-to-end test.
- Run `python3 -B -m unittest discover -s relay/tests` with `ONEDAY_APNS_SENDER_CMD` unset to test registration and missing-sender handling locally.
