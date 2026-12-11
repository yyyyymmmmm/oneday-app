# Chat turn contract (canonical authority, phase 2)

Retired: the old runs contract (`POST /v1/runs`, busy_mode wire, status
polling + transcript guessing) is superseded by this document. The main
ChatView send/event/control chain now uses canonical verbs; runs delivery,
events, status polling and control endpoints are deleted from Sources.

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

## Implementation notes / known gaps
- Ledger identity: `RunLedgerEntry.runID` is retained as the persisted
  field name but now stores the canonical admission_id. Submission identity
  remains clientMessageID = submission_id.
- Approval/clarify server requests are durable ledger state
  (`pendingApprovals` / `pendingClarify`) and restore in the foreground
  dock after navigation or process death.
- Parked sends use the single `ChatSendState.pending` state (schema V6);
  the old dual-write field survives only in frozen V1–V5 schema copies and
  the legacy feedback JSON decode key.
- Historical transcript `@file:` expanded-block parsing remains for old
  messages; new sends never assemble `@file:` text.
- Client-tool/device-tool pilot deleted: upstream canonical has no
  client-tool verb. Local device-context injection remains send-time
  `api_text`; model-invoked `set_appearance` has no canonical replacement
  yet and is a real feature gap.
- Real-device busy/stop/attachment proof remains pending device evidence;
  simulator/scripted-gateway tests do not substitute for it.
