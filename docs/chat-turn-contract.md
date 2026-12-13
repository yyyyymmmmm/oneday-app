# OneDay chat turns

Main and side chats use the same [Dashboard WebSocket handshake](spec/01-ws-connection-handshake.md). A selected conversation determines what is visible. The account, stored session and owning user message determine where incoming content belongs.

## One message, one identity

| Identifier | Use |
|---|---|
| Local thread ID and user entry ID | Preserve the bubble, outbox item and owning turn across navigation. |
| Stored session ID | Address `session.resume` and retrieve the conversation history. |
| Runtime session ID | Address the attached session on the current socket. |
| `submission_id` | Reuse the entry's `clientMessageID` on retries of the same ordinary send. |
| `admission_id` | Follow an accepted submission and look up its receipt. The persisted field is `RunLedgerEntry.runID`. |
| `execution_generation` | Fence changes to the running turn, including redirects and interrupts. |
| `user_row_id` | Match the original local bubble to a persisted transcript row. A conflicting later ID cannot overwrite an existing binding. |

## Submit and recover

Single delivery point (1.0.45/380, HQ form): tapping Send synchronously lands the optimistic bubble and mints the persistent `clientMessageID`; one Task then delivers directly (`deliverEntry` → `deliver` → `prompt.submit`), and the admission receipt clears the pending mark and pins `user_row_id` at the same point. There is no submission pump, consumer loop, job ticket, lane decision, backoff clock or snapshot verification before steering. Budget and device-context checks run in parallel and never block delivery (over-budget is reported after the fact). While busy, plain text steers by default: `session.redirect` is sent directly and only an explicit `rejected` with `delivered: false` falls back to `session.steer`; attachments queue instead. When offline at tap time the entry stays in the persistent FIFO outbox (the SwiftData entry itself is the backing store) and drains in order on turn end, connection recovery or a new send. A refusal leaves a failure mark in place for manual retry; an uncertain delivery is parked unconfirmed and only checked read-only by `submission_id`, never auto-resent. The run ledger is an idempotency register (one row per entry: submission, admission, user row), not a scheduling lock. Live events drive the head turn directly on admission.

1. Keep the local entry and its send state. Capture the send action, conversation and eligible running target when the user taps Send. After asynchronous checks, verify that the account, thread and draft still belong to this send.
2. Use `session.create` with a stable `request_id` for a new writable conversation. Attach to an existing conversation with `session.resume`. Reuse the current connection's attachment where applicable. On `session_read_only`, keep the history and explain that the message or attachment was not sent. The user can choose a writable conversation.
3. Stage images via `image.attach_bytes` and pass their `path` and `mime` in the `attachments` array of `prompt.submit`. Omit the array when no images are present. For other files, upload via `POST /api/files/upload`, pass the server path to `file.attach`, and append the returned `ref_text` to `api_text`. Preserve the user-visible `text`. If any attachment cannot be staged, keep the entire message for recovery.
4. Associate the admission with the correct session and submission. `queued`, `started` and `steered` describe progress. Unknown states require reconciliation. Admission alone supplies no evidence of a tool invocation or a completed answer.
5. Follow matching live events and check `prompt.receipt` with `include_result: true`. Reuse a known admission after reconnection. Use matching pending entries from `session.resume` to recover missing identifiers. A retry of an ordinary unconfirmed submission keeps its original submission ID. If an earlier delivery cannot safely be retried, keep it pending for verification.
6. Reconcile terminal events and receipts with the persisted conversation. The receipt can provide `result.final_response` and `result.persisted_turn` if the last event was missed. Keep failure, interruption and cancellation distinct. Preserve visible work when an error or stop ends the turn.

`prompt.resolve_unknown` requires an admission and generation. An idle session signal can trigger a check. It cannot supply another admission's answer. See [replay and recovery](spec/02-incremental-sync.md).

## Model selection

A model choice belongs to the stored session. Before a draft receives a stored session ID, its local thread ID keeps the choice separate. An explicit choice preserves both the model and the provider. Following the server default clears the override for that conversation. The picker shows up to three other recent choices that uniquely match the current account's visible catalog. Hiding a provider changes the device's picker without changing the server configuration.

## Delivery feedback

The animated double check appears after confirmation. VoiceOver announces delivery. The app does not store presentation badges or reserve an extra text row for successful steering. The message owner and part role establish the turn boundary. If a requested correction becomes a separate queued turn, notify the current conversation briefly. Background history reconciliation is quiet. Keep explicit retry controls, unresolved delivery notices and paused queue controls available.

## Sending while a reply is running

Tap Send or press Return to guide the current reply with eligible text. Long-press Send to choose 引导当前回复 or 排队发送 for one message. On a hardware keyboard, press ⌘Return to queue that message. The Stop control is separate.

- `session.redirect` is sent directly without a snapshot recheck; the receipt classifies the outcome. A paused queue, outstanding approval or clarification, a stop request, an attachment or a command makes the message ineligible for a redirect at tap time.
- A `redirected` reply joins the original turn. Only an explicit `rejected` result with `delivered: false` permits a second attempt against the same verified generation. During agent startup, `session.steer` can latch a correction for the next step of that generation.
- Interpret `queued` by method. For `session.steer` it belongs to the current turn. For `session.redirect` it represents a separate turn. Never send a second copy of a queued message. Keep accepted corrections before the answer in live and restored transcripts. Preserve already completed narration and files.
- A proven refusal allows normal submission. A timeout or an ambiguous rejection leaves delivery unconfirmed. A redirect has no ordinary submission key. Check the target session's `display_kind=steer` rows and running state before attempting another delivery. Do not duplicate a correction by immediately submitting it again.
- An explicit queue choice uses `prompt.submit` with `queued: true` if the destination is still busy. `prompt.cancel` removes a queued message only after cancellation is confirmed. If it has already started, continue tracking it.

## Stop and prompts

Stop invalidates unfinished local sends for that turn. `session.interrupt` targets the current execution generation. Where supported, `hold_queue` pauses later work. Confirm the stop against terminal evidence or a refreshed snapshot. Preserve partial output, and keep newer prompts out of the old stop path. `prompt.resume_queue` releases a supported held queue.

Approval and clarification requests belong to one session and turn. Match the prompt, generation and request identity before responding. Use `approval.respond` or `clarify.respond` for canonical prompts. A server-initiated JSON-RPC request is answered with its original frame ID. Restore open requests on reconnect and ignore stale settlement frames.

## Foreground and background ownership

The chat engine reads the current scene state on mount and activation. Live events drive the first admitted entry of the selected conversation directly. The outbox owns entries awaiting admission. A background reconciliation releases its claim before waking a visible conversation. A waiting row uses its own conversation and entry IDs before the first event arrives. Other conversations cannot borrow its progress.

A silent foreground stream triggers a receipt lookup after three seconds. A receipt, an idle wake-up and a terminal event share one completion path. On the review screen, refresh running conversations with `session.resume` and fetch platform pairing separately. A pairing error cannot clear pending tool requests.

## Reply completion

A completed live turn with a landed answer or attachment may produce a light haptic after at least ten seconds of continuous foreground viewing on the same connection. Leaving the chat or losing foreground visibility invalidates that viewing interval. Receipt reconciliation and history imports never replay the completion haptic.

A newly landed text reply with a completed status goes through [one notification decision](../Sources/OneDayApp/ReplyCompletedNotifier.swift). The default is background only. Always allows an in-app preview when no active window is showing that thread. A preview uses a screened conversation title and opens the original session only while the same account still owns it. An enabled app lock hides the response excerpt in background notifications. Long-running replies handled here never emit a second task-completion alert, including when the user has muted replies.

## Presentation and verification

[Bubble and process rows](spec/03-segmentation.md) describe rendering. [Hub activity](hub-activity-retention.md) describes task evidence. A normal greeting should yield one user bubble and one reply without a task entry.

Implementation entry points are [GatewaySyncClient](../Sources/OneDayApp/GatewaySyncClient.swift), [CanonicalChatCore](../Sources/OneDayCore/CanonicalChatCore.swift), [BusyMode](../Sources/OneDayCore/BusyMode.swift), [send and outbox](../Sources/OneDayApp/ChatView+SendAndOutbox.swift) and [background reconciliation](../Sources/OneDayApp/AppState+RunReconcile.swift). For device checks, see the [acceptance checklist](lifecycle-acceptance-checklist.md).

## 停止整换（381，HQ LiveChatSession.stop/sendInterrupt/reinterrupt）

同步落标+本地 park 队列→interrupt 单飞 owed（二按登记、答复补发）→
回执不结算→终局帧驱动（complete/session.info running:false/error）
结算摘账。失败分类：4064 settle、5032/断连 stopPending 待 ready
reinterrupt 一次、4001/4007 resume 一次再 interrupt、其他 notice
保留 interrupted；reinterrupt 再失败整篇恢复。停后下一发送 6s
submitHeld，超时 sentPastStop 放行。迟到 complete 按锚点行 scoped
只延长。快照轮询终局与 interrupt 前置快照门已整删。
