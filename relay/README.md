# OneDay sealed push relay
Stdlib-only service. `ONEDAY_PUSH_SEAL_KEY` (base64 32B), `ONEDAY_RELAY_DB`,
`ONEDAY_RELAY_PORT` (8791), `ONEDAY_APNS_SENDER_CMD` (argv template
`{token} {environment} {bundle_id}`, APNs payload JSON on stdin). Exit 0
indicates sender success. Verify device delivery separately. Without the sender command, push returns 503
`apns_sender_not_configured` — never fakes delivery. Real-device APNs
verification requires a push-enabled signed build. Personal Team builds use foreground chat recovery without APNs. See [notification setup](../backend/PUSH.md).
