# Chat turn contract (canonical authority, phase 3)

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
  Real-server evidence (NAS v1.0.0, 2026-12-12): an explicit empty
  `attachments:[]` is rejected `4001 invalid_params`; omit the key when
  there are no attachments. Non-empty attachments and omission both
  succeed, and `image.attach_bytes` returns `{path,mime,attached}`.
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
- Stock read-only sessions (`session_read_only`): the same entry goes
  through the plugin API-edge first turn (`sessions.firstTurn`) on the
  same session id. First turn and canonical are two admission
  namespaces: a first-turn stream that ends without final content is
  unknown, never a business rejection — the client reconciles with the
  same `submission_id` (plugin replays the finished text, 409 while
  running) and parks unknown after the retry budget; an entry that
  entered first turn owes that reconciliation across park/process death
  and must never be resubmitted canonical (duplicate turn + failure
  bubble, NAS 2026-12-12). Only `run.failed` (executed, terminal) or a
  pre-claim refusal lands on the failure surface. Stock duplicate
  failed/delivered twin entries are cleaned by `DuplicateSendCleanup`.
- Sending label (2026-12-12 latency fix + 362 recheck, HQ two-piece):
  one shared presentation verdict (`SendingLabelPolicy.
  presentationLabel`) feeds paper-plane receipt, header and activity
  row — queued reads 排队中, uploading 上传中, linking/pending
  等待连接, and only a truly-delivering (`.sending`) entry past the
  2s grace (2.05s wake re-check) reads 发送中; accepted/delivered/
  failed and an own-entry generation signal never read 发送中. Grace
  runs from this delivery attempt entering `.sending` (other phases
  from this launch), never from entry `createdAt`, so queued/parked/
  resent old entries are not zero-grace. The label clears at the
  admission receipt on every path — bound / accepted-unbound /
  unknown-status admission / admission conflict / known-admission
  resubmit / steer delivered; acceptance marking falls back to the
  `submission_id` ledger lookup when the entry is absent from
  `thread.entries` or has no send state. The API-edge first turn has
  no admission receipt, so its first evidence frame — `run.started` /
  `message.started` / reasoning frames included, not only
  delta/commentary/tool/completed — is the equivalent evidence and
  clears it there. Budget gate runs once at send entry (no second
  submit-front check); gateway-key refresh/probe never serially
  blocks the send chain when dashboard auth is present (background
  single-flight; model-catalog/readiness probes unchanged). A
  generation signal (reasoning started / parts / streaming text)
  always outranks the sending label. Paper-plane
  receipt minimum dwell is 0.30s. Warm sends skip the forced
  `session.resume` snapshot when the attach cache hits (cache is
  cleared on disconnect, so a hit is subscribed on the current
  socket): busy truth is the local ledger, steer/interrupt refresh
  once internally for a fresh generation, and a 4009 busy refusal
  refreshes + resubmits queued same-key. Consumer receipt lookup
  runs parallel with event subscription (buffered replay covers the
  gap); terminal/unknown receipt cancels the follow before settling.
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
- Real-server proof (NAS v1.0.0, 2026-12-12, scripted WS probe):
  `prompt.receipt(include_result:true)` returns `result.final_response`
  (+usage) on terminal admissions; without it (or false) no result key.
  Queue submit while busy stays `queued` in the `session.resume`
  `pending[]` snapshot (admission_id/status/input_id/text/controls) and
  runs after the head turn; `session.steer` answered `queued` and the
  steer text was absorbed into the running turn's final reply;
  `session.interrupt(hold_queue:false)` + new submit interrupted the old
  turn and ran the new one. Stop: `interrupt(hold_queue:true)` left the
  queued admission `queued` with snapshot `queue_held:true`,
  `prompt.cancel` settled it terminal/cancelled without a turn,
  `prompt.resume_queue` released the hold and a fresh submit completed.
  Every content/tool/complete frame carried `admission_id`; the only
  admission-less frames were `session.info` idle notices, so the client
  drops admission-less content frames as cross-turn protection.
  `session.resume` pending/queue-held is the recovery authority (receipt
  carries no `queue_held`); ledger entries re-bind by pending `input_id`
  (= submission_id) when the receipt was lost.
- Real-device proof still pending: APNs sealed delivery, lock-screen
  reachability, and in-app busy/stop/attachment interaction on device;
  server-side behavior above does not substitute for those.

## Data-preservation gate (kernel phase 0, 1.0.31/366)

- Disconnect never auto-withdraws queued sends: no 25s return-to-composer,
  no attachment clearing; queued/parked entries stay in place and drain on
  reconnect (`GatewayStagedPolicy` deleted).
- Session-list refresh is display-only: a local session missing from a
  complete server list is marked 待核验 (`isMissingFromServerList`, drawer
  badge) and never deleted by the list; a response missing the `sessions`
  field is a decode error, not an empty list. Login refresh no longer
  purges local sessions/caches/ledgers.
- Staged-send attachments are not pruned against the recent-200 thread
  list; outbox housekeeping is per-session (other sessions' submit jobs,
  pump/upload marks and retry records are untouched).
- Same-text duplicate cleanup is deleted: deletion requires same
  submission-id reconciliation, never identical content.
- File upload defaults to no-overwrite: same-name pre-check failure
  cancels the upload, server 409 returns to the overwrite confirmation,
  and `overwrite:true` is sent only after the user confirms.

## Single ledger + single event reducer (kernel phase 1, 1.0.32/367)

- One `TurnState` ledger per user turn (`TurnStateStore`, key
  `turnState.records`): phase (queued/running/waiting-approval/
  waiting-choice/reconciling/unknown/stopping/terminal), queue /
  model-run / whole-turn durations recorded separately, auto-retry
  record and first-turn reconciliation debt folded in. The two old
  stores are deleted; legacy keys are imported once on init and
  removed, never dual-written.
- Status text has a single derivation (`TurnState.statusText`):
  思考中 only while the model is running with reasoning active;
  reconciling, unknown, waiting-approval/choice, queued and
  stopping each report themselves.
- One event-reducer entry (`TurnEventReducer`) for WS live frames,
  HTTP first-turn SSE, reconnect replay and history readback:
  `reasoning.delta` accumulates, `reasoning.available` reconciles
  the current step as a whole block; the two never share a replace
  entry. Thinking, tool and final-answer parts stay separate;
  raw reasoning shows only behind the settled row's 查看原文.
  The write-only shadow segment fold in the live path is deleted.
- Reasoning-effort depth distinguishes locally selected vs
  server-applied: applied is recorded only after a successful
  server sync, and the badge/sheet say 待生效 until they match.

## Unified send/recover/stop/finish engine (kernel phase 2, 1.0.33/368)

- `ChatEngine` (owned by `AppState`, survives pages) is the single
  owner of send/recover/stop/finish scheduling: submit pump,
  consumer loop, wake clocks, stop confirmation and resume entry
  live in `ChatEngine.swift`, not in `ChatView`. ChatView injects
  presentation leaf operations via `ChatEngine.Host` and holds no
  pump/loop state (its former `@State` pump/consumer/drive fields
  are read/write projections onto the engine).
- The engine self-subscribes to run-ledger changes
  (`withObservationTracking`): a newly accepted turn wakes the
  consumer loop, a settled turn wakes the pump. Pump↔consumer
  mutual kicks are deleted.
- Foreground/App-level claim sets are deleted; one drive slot in
  the engine (`beginDrive`/`endDrive`) serialises the same turn.
- Busy has a single source: a turn in flight in the run ledger
  (`ChatEngine.isBusy`); `isStreaming` and drawer running state
  derive from it (demo stream excepted, it has no ledger).
- Stop: 正在停止 first, server confirmation of the same turn
  ending before records are cleared and 已停止生成 is reported;
  the partial is captured from live turn parts and persisted with
  its turn identity (`persistStoppedPartial`). The old
  `streamingText` variable stays deleted.
- Settling has one data implementation
  (`AppState.applySettledTurnData`); foreground presentation
  (thinking seconds, live-segment mapping, haptics/read-aloud)
  is injected via `SettledTurnPresentation` hooks.

## Single RowBuilder + single thinking derivation (kernel phase 3, 1.0.34/369)

- `ChatRowBuilder` (Core) is the only row-assembly entry: live
  feeds `OrderedTurnParts`, settled/history map entries onto the
  same part model first. Process-row anchor, step order, seconds,
  step/failed counts, one-line title and expansion key derive in
  one place; live == settled == history for the same parts.
- workedSinceWords merging: adjacent text parts separated only by
  thinking or silent tools (react/todo/todo_list) merge into one
  bubble; a real tool breaks the bubble. Narration is a bubble,
  never a process step (322).
- Thinking seconds come from thinking-part intervals only; the
  whole-turn wall clock never poses as thinking time. With tool
  steps, 工作了 uses the measured whole turn; with no interval
  data the title falls back to 已思考 without inventing seconds.
- Expansion has one ledger and one key (`thinking-<token>`) for
  the waiting row, live process row and settled row; settling
  clears that key so the settled row starts collapsed.
- Deleted: the shadow segment fold and its projection, the
  thinking-summary client face, and the three former assembly
  paths. Thinking-full preservation is integrated at the single
  settle entry (`TurnProcessPreservation`): partial reasoning is
  merged before partials are deleted, empty/failed settles
  promote partials, tool-only settles attach reasoning to a tool
  entry or a pure-thinking carrier, failed turns keep their
  process entries, and stop promotes partials with turn identity.
  Batch-2 fixes (reconnect refresh, goals board, files/history
  paging, cold-start copy) are merged; the duplicate batch-2
  data branch stays unmerged as equivalent to the phase-0 gate.

## Watermark replay + history budget (kernel phase 4, 1.0.35/370)

- Replay is true replay: hello/events.since events enter the same
  frame path as live traffic and the watermark advances only
  after each event is applied (phase 0/1). Truncated or
  snapshot-required windows reset the watermark to the server
  latest AND record a snapshot obligation
  (`AppState.pendingSnapshotSessionIDs`); ChatView consumes it,
  marks the matching thread `historyUnsynced` and schedules the
  history backfill. The obligation clears only when backfill
  completes. The old signal-only path (list freshness only) is
  deleted.
- Session list refresh is display-only (phase 0): missing local
  threads are marked 待核验, never deleted.
- History paging: the server `/messages` face has no backward
  cursor, so offset paging runs through the single
  `HistoryPageWalk` state machine (duplicate-page termination,
  unique-count accounting, incremental index, off-main parse,
  batched saves) with a per-round processing budget of 200
  pages; budget exhaustion ends the round as partial/unsynced
  for the next backfill round, never as complete.
- Reasoning-depth settings copy states the phase-1 rule:
  本机已选 vs 服务器已生效 (待生效 until sync succeeds); the
  old 自动生效 wording is deleted.

## Stop minting old ids (kernel phase 5, 1.0.36/371)

- New empty side chats and a cold-start mainline (directory
  confirmed no mainline, no local seed) are created with
  `session.create`; the server mints the canonical id. Local
  minting of `oneday-side-*`/`oneday-main-*` plus import-row
  creation for new empty chats is deleted; creation failure
  fails the send with a retryable error, never falls back to
  minting.
- Retained until stock conversion completes (先生明令): the
  HTTP first-turn conversion for read-only stock sessions,
  same-submission-id reconciliation, and seed import for
  fork/clone and local-history threads (seed must land;
  `oneday-fork-*` minting lives only on that path). Deleting
  the first-turn/import/seed layer waits for stock sessions
  to finish converting; it is not deleted in this phase.

## Dead-code sweep (kernel phase 6, 1.0.37/372)

- Deleted test-only legacy types with zero production callers:
  `CanonicalStopController` (stop is owned by ChatEngine;
  confirmed-only reporting), `CanonicalQueue`/
  `CanonicalQueueEntry`, `CanonicalStreamPolicy`,
  `ChatStreamChunk`, `ToolCallStreamAccumulator`, plus their
  tests. `CanonicalRowBuilder` and `LiveTitlePolling` were
  already deleted in earlier phases; grep for all seven names
  in Sources+Tests is zero.
- Not deleted: SwiftData V1-V5 migrations, HTTP first-turn
  stock conversion, seed import for fork/history (phase 5
  note). File-card/capability/push surfaces keep their live
  implementations; no second implementation was found to
  sweep in this phase.
## HQ send/stop event order (1.0.38/373)

- Single-entry delivery: the submit pump is the only
  `performSubmit` caller. A pre-admission ledger row
  (`runID=nil`) is a recovery/stop credential only; the
  ledger self-subscription kicks the consumer only for
  admitted rows, and the consumer drives admitted rows
  only (`SingleEntryDelivery`). The consumer-loop
  re-submit branch and the fix/369 claim slot are deleted
  (single entry needs no slot). NativeDispatch is the
  documented exemption (no pre-admission local row/ledger,
  deterministic submission_id, admitted ledger only,
  unknown parks to the pump).
- Receipt binds the original bubble: admission, receipt,
  complete-frame `user_row_id`, and settle pin through
  one point (`markAcceptedEntryAccepted(rowID:)` /
  `ReceiptRowBinding`); a conflicting later row id never
  overwrites the first pin. First-turn frames carry
  `user_row_id` when upstream provides it (plugin injects
  `user.row`); when upstream provides none this degrades
  explicitly to tail-merge claiming, never fingerprint.
- History merges by id in the tail read (`HistoryMerge-
  Planner`, HQ graft): row-id upsert, then submission_id
  claim, then order-constrained text claim (cross-second
  same text yields one bubble), then insert only for true
  misses. Fingerprint claim/unseen and segment binding
  leave the tail read; fingerprint remains a one-time
  stock migration inside full backfill only.
- Sending label clears on the admission receipt (first
  turn: HTTP 200/claim); a 409 duplicate-in-flight wait
  presents as queued, not sending.
- Stop order (HQ table 2): epoch voids in-flight sends,
  local mark lands synchronously before the network,
  interrupt receipt never settles, terminal frame (or
  ledger clear / snapshot idle with the admission no
  longer pending) confirms, late frames only extend.
  Interrupt is single-flight with an owed re-send.
- Flash gate: the double-submit loop that flipped state
  at high frequency is deleted; ChangeSet rebuilds only
  touched rows and the sending-label wake arms once per
  entry and fires only while still unadmitted.
