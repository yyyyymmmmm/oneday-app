# Chat turn contract (canonical authority, phase 2)

Retired: the old runs contract (`POST /v1/runs`, busy_mode wire, status
polling + transcript guessing) is superseded by this document; code paths
still on runs are tracked as phase-2 remaining work, not as contract.

## Wire behavior
- One dialect: WS `/api/ws`, `client.capabilities` on every socket,
  `client.hello` handshake with watermarks/replay.
- Send: `prompt.submit` is always queue intent. `submission_id` =
  clientMessageID; same-id resend (incl. after app kill) returns the same
  admission and runs one turn (exactly-once, phase-0 real-instance proof).
- Busy verbs are separate: `session.steer` / `session.redirect` /
  `session.interrupt` (Stop passes `hold_queue:true`), fenced by
  `execution_generation`. Default busy mode: steer.
- Unknown: same-key resend, `prompt.receipt` lookup,
  `prompt.resolve_unknown` releases FIFO. No text reconciliation, no
  restart park.
- Queue: `prompt.cancel` (queued entry, no turn), `prompt.resume_queue`,
  `prompt.replace_queued`, `prompt.steer_queued`; pending admissions join
  the queue card (edit/withdraw/send-now).
- Attachments: `image.attach_bytes` / `file.attach`, then
  `attachments:[{path,mime}]` on submit. No base64 tail, no `@file:` text.
- Admission status: queued/started/unknown/terminal (+cancelled/steered);
  presentation is accepted-unbound / bound(user_row_id) / unknown.

## Client policy
- Ledger-first + ordered submission pump + optimistic entry stay (our
  strength); only the delivery port changes.
- Stop: epoch invalidates in-flight sends, queue parks until Resume, late
  frames dropped, partial extend-only, failed stop never drops a reply;
  stop receipt means "requested", terminal truth is `session.info`.
- Failure: only explicit admission-layer rejection codes prove
  not-accepted; everything else is unknown-unconfirmed (in-place failed
  row retained, explicit-rejection vs unknown presented separately).
- Presentation: single RowBuilder over canonical segments, live == history;
  workedSinceWords merge, consecutive tool run, interim weakening,
  whole-turn fold. Streaming: adaptive apply 50/90/150ms, layout throttle,
  precise change set, anchor/follow, tail-160 windowing.

## Known gaps
- Main ChatView send chain still drives runs until canonical event
  consumption replaces runEvents; core + WS RPC verbs landed first so the
  swap is one seam. Real-device busy/stop/attachment proof pending device.
