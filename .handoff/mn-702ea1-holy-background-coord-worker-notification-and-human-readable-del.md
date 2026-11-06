---
workflow: 2
manna: mn-702ea1
track: mn-9a97cc
source: 'Erik conversation 2026-11-03: background Holy worker notification, no GUI focus takeover; standalone agent-do'
base_commit: e571e0e48b7c817a0423584f72f1688ab4a3a32a
scope: 'Holy: background Coord worker notification and human-readable delivery status'
inputs:
- 'Erik conversation 2026-11-03: background Holy worker notification, no GUI focus takeover; standalone agent-do'
binding: sha256:cbdc3fa7518ee245f2f1748afd947ec5f5a80fe45762fa81c27f0251e20e3e10
---

# Handoff: Holy: background Coord worker notification and human-readable delivery status

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-702ea1
```

## Scope

Holy: background Coord worker notification and human-readable delivery status

## Inputs

- Erik conversation 2026-11-03: background Holy worker notification, no GUI focus takeover; standalone agent-do

## Work order

Outcome
Use Holy's existing agent lifecycle and Host Link infrastructure to notify a running idle worker about its current Coord action without moving Erik's mouse, changing focus, selecting tabs or requiring copy/paste. Keep agent-do a separate standalone product. Pair with the agent-do delivery-contract item; do not build a second state detector or message store.

Architecture and scope
Inspect HolyAgentStateEnvelope, HolyAgentStateBridge, Host Link AgentState observations, operation vocabulary, mutation recovery and existing watcher registers. Reuse current local/remote host ownership, socket/server epoch, session/pane identity and conflict/stale evidence. The existing ScheduleWakeup watcher observes a scheduled wake, not general Coord delivery; do not confuse them.
Consume the agreed agent-do action/delivery contract. Holy owns when/how a session receives a generic fixed instruction to check Coord; instruction and approval contents remain in Coord. Coalesce and deduplicate by assignment/drop revision and durable receipt. Busy sessions wait; ambiguous, stale, ended or unverified sessions remain pending. No automatic worker launch/replacement.
Add a bounded typed host operation for notification through the verified existing session. Recheck session incarnation and lifecycle immediately before delivery. Do not bolt ad hoc tmux commands onto the orchestrator or bypass Host Link's recovery path. Works for local and remote managed tmux sessions without requiring an attached viewer. Plain terminal text is not proof of readiness.
Close the real readiness gap: Stop can be a stop attempt followed by continuation; idle/finished alone does not prove an empty composer. Preserve user drafts and do not submit into a shell, command, permission question or interactive tool. Establish an input-ready mechanism supported by the runtime and test its limits; if proof is unavailable, remain pending with a clear reason rather than claim guaranteed safety. A needs-user state is not permission to answer the user's question.
Recovery distinguishes not sent, submitted and uncertain; lost responses/reconnects must not blindly duplicate input. Use bounded retries only when non-delivery is established. Report actual ack from Coord separately from host submission. No polling loop that continually wakes an already-acknowledged obligation.

Human experience
Use existing Holy context/attention surfaces for a compact selected-session summary: current assignment, what needs Erik, what is waiting on another agent, last verified result, and delivery state/reason. Assess the current right-panel PR attention view and preserve access to it; do not replace it wholesale. Reuse existing evidence and deterministic summaries, no new paid summarizer. Show queued while busy, notification submitted, worker acknowledged and resolved distinctly. Historical source/time and uncertain state must be inspectable. No new fleet dashboard or broad UI redesign.

Acceptance
Isolated tests cover idle, busy, Stop followed by continuation, needs-user, nonempty draft, exited agent/shell, recycled pane/server, competing Holy clients, disconnected remote host, replay/crash and uncertain submission. Verify no focus/window selection APIs are invoked. Integration fixtures execute the agreed agent-do contract and verify only worker ack advances acknowledgment. Before installed/live acceptance, obtain the specific test-session and app-install/launch authorization required by repo policy. Do not inject into current user sessions as a test. Report source/build/fixture/installed evidence separately. Complete with independent review and an authorized demonstration: one action wakes exactly its intended ready worker in background, visible receipt arrives, Erik's active interaction is undisturbed.

Boundaries and return
This is a work order, not authorization to inject into live sessions or install an app. No mouse/keyboard GUI automation, focus changes, window/tab selection, terminal resurrection, session kill, permission-dialog answering, pushes, PRs or deployment. Preserve concurrent changes and existing sessions. No paid credential retrieval or metered API work without the separately required explicit provider/purpose/spend approval; no per-notification confirmation ceremony in the product design. Use isolated synthetic fixtures first. Verify independent acceptance evidence for mn-5cdd6e (source correction 7096b00), not merely its done status. Return SUBMITTED with exact source commits, executed test receipts and remaining installed/live gates; do not self-close.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-702ea1`.
4. Commit with `Manna: mn-702ea1`, return SUBMITTED for independent review and leave reviewer closure pending.

## Cross-repository counterpart

mn-88d1ac on agent-do. Cross-board relations are advisory, not automatic claim blockers. Agree the contract first; implementation may proceed in parallel in isolated workspaces. Integration acceptance requires both sides and verified targeting-correction acceptance.

## Receipts (2026-11-05, worker claude-fb3764c333084e1c, base 126f1383f)

**Transport decision.** Holy delivers Coord's fixed instruction through Claude Code's per-session inbox socket, not through terminal keystrokes. Claude Code 2.1.318 (installed) binds `/tmp/cc-socks/<claude pid>.sock` (mode 0600, same user); one JSON line `{"type":"user","session_id":<harness session>,"uuid":...,"message":{"role":"user","content":<instruction>}}` is read by the runtime between tool calls or starts a new turn when the session is idle, and the runtime drops a frame whose `session_id` is not its own (docs: `code.claude.com/docs/en/cross-session-messaging`, "The session's inbox socket"; frame shape and the session-id check read from the installed `claude.exe`). The composer is never written, so drafts, shells, permission dialogs and interactive tools cannot receive the text. Codex and OpenCode have no documented inbox and stay pending with the reason `runtime_without_inbox`. A recipient that bypasses permission prompts would hold an unattested sender's message behind an approval dialog, so Holy leaves it pending (`recipient_bypasses_permission_prompts`) rather than disturb the terminal. Decision dec-0e42cb; lessons les-cd00f9, les-9d3c9d.

**Contract consumed.** `coord-wake/1` at agent-do 882291a (branch `mn-88d1ac-coord-wake`, `docs/COORD-WAKE.md`). Holy is consumer `holy:<hostname>` (`AGENT_DO_COORD_SESSION`), anchored by its own pid for local boards and by the Host Link helper's pid for remote boards; it declares `role set overseer --territory .` once per board, lists `drops --wake --json`, reserves with `drop wake`, records `--waiting`, `--dispatching` and `--outcome submitted|unknown|failed|released`, keeps a send journal keyed by request id in the existing `app_state` table (`coord_wake_request_<id>`: reserved → dispatch_recorded → sent → receipt_recorded), sends only after the journal shows dispatch recorded, sends at most once per request id, settles its own `dispatching`/`unknown` requests on restart from the journal and the worker's committed-prompt register, and never infers `failed` from a missing receipt. Transport receipts are recorded separately from the worker's own `drop ack`; Holy has no ack verb. The 31 contract fixtures are vendored byte-identical (`macos/Tests/HolyGhostty/Coord/Fixtures/coord-wake`, concatenated sha256 prefix 2a6d7aaba1c20417 on both sides).

**Readiness.** `HolyCoordWakeReadinessPolicy` reads only hook registers, process evidence and coord's harness facts: `working` within the 30-minute lease waits ("busy"), an expired lease waits ("may be stalled"), `needs-user` waits (a wake is not an answer), `finished`/`failed` wait until the runtime's own idle interval (60 s, the documented `idle_prompt` interval) unless `idle-finished` already arrived, `idle` is ready, `ended`/exited/producer-dead/process-gone/host-or-identity-or-pane mismatch are undeliverable and never requested. The host program re-checks every fact immediately before touching the socket: pane identity and tmux session, pane alive, pid alive with `ps lstart` equal to coord's record, pid a descendant of the pane's process, a non-shell foreground command, no bypass flag on the command line, the latest lifecycle register from the same runtime in a ready state, the harness identity register matching coord's session by the shared hex-prefix law, and `lsof -a -U -p <pid>` proving the pid owns the socket.

**Source (this commit).**
- `macos/Sources/HolyGhostty/Remote/HostLink/holy_host_notify.py` (new): shared delivery program (`notify_execute`, `notify_main`), bundled into the helper and run locally under the login shell.
- `holy_host_agent.py`: `session.notify` (mutation lane, target lock, preconditions never become unknown; `mutation.reconcile original_op=session.notify` establishes submission only from the committed-prompt register) and `coord.wake` (every verb as fixed argv in a pinned board root with the consumer identity; the helper pid/start is the liveness anchor). Probe subprocesses use `stdin=DEVNULL` and deadline timeouts (an inherited protocol stdin blocked the helper's protocol thread; found with `sample`).
- `HolyHostLinkOperation.swift` (`.coordWake`, `.sessionNotify`), `HolyHostLinkProcess.swift` (`notifySource`, bundled program), `macos/Package.swift` (resource).
- `macos/Sources/HolyGhostty/Coord/`: `HolyCoordWakeContract` (decoders), `HolyCoordWakeReadiness`, `HolyCoordWakeJournal`, `HolyCoordWakeLedger` (CLI and Host Link), `HolyCoordWakeTransport` (local program / `session.notify`), `HolyCoordWakeConsumer` (orchestration, one reservation per demand, bounded retries at Holy's existing delivery ceiling of 5 attempts).
- `HolyWorkspaceStore.swift`: consumer wiring, `coordWakeFacts()` (registers, process evidence, pane ids, board root; no screen text), `coordWakeStatus(for:)`. `HolyContextPanelView.swift`: a Coord section on the selected session (assignment, delivery phase, reason, needs-you, waiting-on, last verified result, request id, source and time, ledger issue); the right-panel GitHub view is untouched. `HolySession.swift`: the background cadence constant made `nonisolated static`. `HolyTmuxSessionMetadata.swift`: the retry ceiling named.

**Executed receipts.**
- Python (real helper, isolated UUID tmux servers, fixture inbox sockets, stub and real agent-do): `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_notify.py' -v` → `Ran 10 tests ... OK` (`.dev/mn-702ea1/python-notify-final.log`). Whole Host Link suite after the helper change: `-p 'test_*.py'` → 100 `ok`, `PY_EXIT=0` (`.dev/mn-702ea1/python-hostlink-full.log`). The real `coord.wake list` ran agent-do 882291a in an isolated git board and answered `contract: coord-wake/1`.
- Swift, executed (not build-for-testing), from `macos/`: `xcodebuild test -scheme Ghostty -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath ../.dev/DerivedData-mn-702ea1 -parallel-testing-enabled NO -skip-testing:GhosttyUITests -only-testing:GhosttyTests/{HolyCoordWakeContractTests,HolyCoordWakeReadinessTests,HolyCoordWakeConsumerTests,HolyCoordWakeTransportTests,HolyCoordWakeJournalTests,HolyCoordWakeBoundaryTests,HolyHostLinkMutationTests,HolyHostLinkWireTests,HolyHostLinkEvidenceTests,HolyHostLinkInventoryTests} -resultBundlePath ../.dev/mn-702ea1/test-3.xcresult CODE_SIGNING_ALLOWED=NO` → `xcresulttool get test-results summary`: 69 total, 69 passed, 0 failed, 0 skipped (`.dev/mn-702ea1/test-3.xcresult`, log `test-3.log`). Per suite: Contract 6, Readiness 8, Consumer 10, Transport 5, Journal 1, Boundary 3, HostLink Mutation 8, Wire 18, Evidence 8, Inventory 2.
- Acceptance matrix in those suites: idle (wake once, every receipt in order), busy (queued with reason, woken when idle), Stop followed by continuation (settling window), needs-user (waits, never answers), nonempty draft (no screen text in the policy; delivery bypasses the composer), exited agent/shell, recycled pane/server (pane membership, harness identity, server epoch), competing Holy clients (`held_by` refusal and foreign holder), disconnected remote host (ledger transport error and per-session link issue), replay/crash (dispatch mark with and without a journal; replayed operation identity sends nothing), uncertain submission (unknown until the committed-prompt register speaks). `HolyCoordWakeBoundaryTests` scans the Coord sources for focus/selection/window APIs and the delivery program for terminal-input commands: none.
- Builds: `xcodebuild build` of the app target succeeded (`build-1.log`); `swift build --package-path macos --scratch-path .dev/host-link-swift-mn-702ea1` → `Build complete!`.
- Not run here: the installed app, any install, screenshot or live session. No live session received a frame; fixture inbox sockets stood in for the runtime.

**Remaining gates (not self-closed).**
1. Independent review of this commit.
2. Field check mn-aefa29 (track mn-9a97cc): the authorized demonstration with an isolated test worker, Holy built and installed by Erik, and an agent-do serving the board that speaks `coord-wake/1`.
3. agent-do mn-88d1ac is not merged: the installed `agent-do` on main refuses `--wake`, which Holy surfaces as "coord wake contract unavailable: ... predates coord-wake/1" in the Coord section and in `boardIssues`. Cross-product acceptance waits for both sides.
4. Known limits for the reviewer: a wake message fires the worker's UserPromptSubmit hook, so the row earns the blue "used" dot like a human prompt (the hook cannot tell the source); a bypass-permissions worker stays pending by design; the in-session permission-mode change (Shift+Tab) is invisible to the bypass check, which reads the command line; remote boards reach coord through the Host Link helper's `agent-do`, so the remote host needs the same contract.

Board files (`.manna/*`) are left to the operator sweep; this commit carries source, tests, fixtures and this handoff only.

## Correction receipts (2026-11-06, worker claude-fb3764c333084e1c, source b672b889f)

Independent review (codex-01a1551127cc74a2, `.dev/independent-board-wake-review-20261106/review.md`) found four P1 acceptance blockers in 2ca27a00a. Source correction: `b672b889f80b269ecc97f3c83605ee96a3b93657`. Its parent is a61e3500a, a work order added by another lane (one `.handoff` file, no source) five seconds earlier, over 0baaf16fe; the checks below ran on the sources of 0baaf16fe plus this change, which is the source tree of b672b889f. This section supersedes the 2026-11-05 receipts wherever they differ; the superseded statements are listed at the end. SUBMITTED for independent re-review. Not self-closed: the item stays `in_progress` under this claim.

**Finding 1, consumer identity mismatch and cross-machine collision: fixed.**
- Defect confirmed. Coord keeps the first twelve alphanumerics of a pinned consumer name (`derive_identity`: `compact(explicit)[:12]`), so `holy:eriks-mac-studio.local` and `holy:eriks-macbook-pro-1.local` are both `session-holyeriksmac`, and Holy compared requests against the raw name, which never appears in the ledger.
- Identity: `HolyCoordWakeContract.mintConsumerIdentity` makes a twelve-character install identity (`holy` plus eight base-36 characters), on which Coord's mapping is one to one. `HolyCoordWakeConsumerIdentityStore` mints it once and keeps it in `app_state` (`coord_wake_consumer_identity`) beside the send journal: same database, same consumer after a restart; another machine or another database, another consumer. It is resolved at the first ledger call, never at construction. A host name is not used: the resolver answered `eriks-macbook-pro-2.local` on the Studio (this board's coord store still holds that record from a test-host run of the first build).
- Ownership: decided only on the id Coord returns (`listing.consumer.agent_id` against `request.consumer`). A listing that does not name the consumer is not acted on; a request receipt attributed to another consumer is not acted on.
- Environment: the consumer's coord call runs through `/usr/bin/env -u` for every variable agent-do, coord or manna reads as the caller's harness identity (`HolyCoordWakeCLILedger.strippedEnvironment`, mirrored by the helper's `COORD_CONSUMER_STRIP`). The real CLI showed why: an unstripped call from an agent's shell registered with that agent's pane and manna claim proof, and the first build's helper registered the consumer as runtime `claude`.
- Migration and restart: a request made under the earlier name is another consumer's while that consumer reads active; once it lapses Coord reads `unknown` and refuses new requests, and Holy settles it only from the send record. Nothing is re-requested without that evidence.
- Regressions: `HolyCoordWakeConsumerTests` (ownership on Coord's id, unnamed listing, competing installs, earlier-identity fencing), `HolyCoordWakeContractTests` and `HolyCoordWakeJournalTests` (identity grammar, minted once, same after restart, distinct per database), and `HolyCoordWakeRealContractTests` against the real CLI (two installs get two ids, busy to idle continuation of an own reservation, restart, migration). `test_notify.py::RealCoordWakeTests` reads both ids and the old collision from the real CLI through the real helper.

**Finding 2, crash recovery could authorize a second send: fixed.**
- Defect confirmed, including the companion (a nonzero local exit with no receipt read as not sent).
- The journal steps now say only what they prove: `dispatch_recorded` means the transport may have started. Recovery never infers non-delivery from it. A delivery process that leaves no receipt is `unknown` whatever its exit status. The transport's result is saved in the journal before Coord hears it, so a crash between the two replays the same result.
- Evidence is the worker host's own send journal: `~/.holy-host-link/notify/<request id>.json`, written by the process that touches the socket (`holy_host_notify.py`, contract `holy-notify/2`). A record is published exclusively, with its content complete, immediately before the socket opens: a request id sends at most once, whoever asks. `written` is a submission; `not_written` and `void` are non-delivery; `sending`, `interrupted`, unreadable and absent are unknown.
- Positive non-delivery: a request with no record is sealed `void` only when the caller names the store identity it read before the dispatch mark and the store still has it. A late delivery for a sealed request is refused. A store deleted and recreated has another identity and vouches for nothing.
- Outstanding requests (`dispatching`, `unknown`) are settled before anything is claimed, and Holy's own requests are settled even when the worker has left the roster (host obligation 4).
- Regressions: `aCrashAfterTheFrameLeftNeverAuthorizesASecondSend` (the first consumer hangs inside the transport after the frame left; the restarted one records unknown, never failed, requests nothing, sends nothing), `recoveryNeedsThatRequestsSendRecordForEitherVerdict`, `aDeliveryProcessThatLeavesNoReceiptIsUnknownWhateverItsExitStatus`, the real-CLI restart test (Coord itself refuses another request while unknown), and the send-record tests in `test_notify.py` (at most once, sealing, recreated store, claim without completion). The earlier test that expected `failed` from `dispatch_recorded` alone is gone.

**Finding 3, the dispatch receipt's recipient was ignored: fixed.**
- Defect confirmed. The target now comes from `request.dispatch.recipient` of the successful dispatch receipt (`HolyCoordWakeIncarnation`): process, start, harness session and pane, all four required. A receipt with no dispatch record, a missing part, or any part that differs from the incarnation readiness was evaluated on is refused: nothing is sent to either incarnation and Coord gets `failed` with the difference as evidence (host obligation 2). The journal keeps the binding; recovery asks the send record about the request and never rebuilds a target from a later listing.
- The host program requires the pane's own identity register to name the pinned session (a pane that publishes none is refused), and readiness no longer fills a missing pane or session from the roster.
- Regressions: `aRecipientReplacedBetweenTheListingAndTheDispatchMarkIsNeverSentTo` (pid, start, session, pane), `aDispatchReceiptWithoutACompleteRecipientIsRefused`, `theUnchangedRecipientIsDeliveredExactlyAsTheReceiptPinnedItAndRecoveryKeepsThatBinding` (the control), `aDispatchReceiptPinsTheWholeRecipientAndEveryPartIsRequired` (the real receipt fixture), and the real-CLI test compares the delivered target with the recipient Coord pinned.

**Finding 4, a generic user prompt is not a wake receipt: fixed.**
- Defect confirmed. Nothing reads the committed-prompt register any more: it is not among the pane fields the program reads, `notify_confirm` and the timestamp reconciliation are gone, and `deliveredToAgent` is removed from the transport, the journal, the status and the panel. `mutation.reconcile` for `session.notify` answers from the send record alone and does not look up the session.
- Four facts stay apart. Socket write: the send record, keyed by request id and naming the frame. Runtime receipt: not observable and never claimed. Worker acknowledgment and resolution: Coord's `drop ack` and `drop resolve`. The panel headline for a submission is "Notification written to the worker's inbox" with a line that no runtime receipt exists.
- Regressions: `test_unrelated_terminal_activity_is_never_a_wake_receipt` (no wake sent, a newer human prompt in the pane: `unknown`, and the receipt makes no pane read at all), `test_a_receipt_reads_the_send_record_and_nothing_else` (after the worker and its pane are gone), `nothingAttributesDeliveryToUnrelatedTerminalActivity` (source boundary). The test that asserted `submitted` with zero frames is gone.

**Found while correcting, same commit.**
- The app-hosted test host started the wake consumer against live boards (that is where this board's `session-holyeriksmac` record came from). `HolyCoordWakeConsumer.start()` now refuses under the repository's existing test-host guard.
- A board is listed before any role is registered on it, so an agent-do without the contract gets nothing written.
- Holy's list of its own host names starts with the kernel's `gethostname()`, the value Coord records.
- `POLICY.md` documents the three operations (`coord.wake`, `session.notify`, `session.notifyReceipt`) and the send record.

**Executed receipts (on the committed tree unless stated).**
- Swift, executed, from `macos/`: `xcodebuild test -scheme Ghostty -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath ../.dev/DerivedData-mn-702ea1 -parallel-testing-enabled NO -skip-testing:GhosttyUITests -only-testing:GhosttyTests/{HolyCoordWakeContractTests,HolyCoordWakeReadinessTests,HolyCoordWakeConsumerTests,HolyCoordWakeTransportTests,HolyCoordWakeJournalTests,HolyCoordWakeBoundaryTests,HolyCoordWakeRealContractTests,HolyHostLinkMutationTests,HolyHostLinkWireTests,HolyHostLinkEvidenceTests,HolyHostLinkInventoryTests} -resultBundlePath ../.dev/mn-702ea1/test-8.xcresult CODE_SIGNING_ALLOWED=NO` → `xcresulttool get test-results summary`: 89 total, 89 passed, 0 failed, 0 skipped. Per suite: Consumer 19, Contract 7, Readiness 8, Transport 7, Journal 4, Boundary 5, RealContract 3 (real agent-do 882291a, executed, not skipped), Host Link Mutation 8, Wire 18, Evidence 8, Inventory 2. None of these suites issues a tmux command.
- Failing before, Swift: the four original defects put back into the corrected consumer and transport (diffs in `.dev/mn-702ea1/mutation/`), Consumer, Transport and RealContract suites: 29 run, 15 passed, 14 failed, 75 issues (`test-6-defects-reintroduced.xcresult`). Sources restored and verified by sha256 before the green run above.
- Failing before, Python: the new `test_notify.py` against the uncorrected Host Link sources (`git archive` of 0baaf16fe): 22 run, 6 failures, 16 errors (`python-notify-red-against-2ca27a00a.log`). Two are behavior, not missing API: the old helper registered the consumer as runtime `claude` through the real CLI, and the old program wrote a frame to a pane that published no identity.
- Python, executed: `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_notify.py' -v` → 22 tests, OK, 0 skipped (two run the real coord CLI through the real helper). `test_source_ownership.py` 9 OK, `test_bootstrap.py` 10 OK, `test_bridge.py` 5 OK. `test_notify.py` starts and stops no tmux server: a stub answers the one pane read and a fixture process binds the inbox socket.
- The reviewer's probes: the original `probe.py` (sha256 44ade0739a18…, untouched in the review folder) was copied to `.dev/mn-702ea1/review-probe/` and adapted only where the correction forced it (`probe.diff`: path depth, the transport protocol, Coord's id in the scripted ledger, a frame log that may not exist, and the removed `notify_reconcile`). On the corrected sources all four cases print `defect_reproduced: false` (`probe-final.log`): crash, one frame and unknown; identity, the own reservation is delivered; moved recipient, no frame; unrelated prompt, unknown.
- Builds: the test runs built the app and the test bundle; `swift build --package-path macos --scratch-path .dev/host-link-swift-mn-702ea1` → `Build complete!`.
- Fixtures: the 31 vendored contract fixtures are unchanged (concatenated sha256 2a6d7aaba1c2…).

**Not run, and why.**
- `test_agent.py`, `test_operations.py`, `test_session_operations.py`, `test_creation.py`, `test_journal.py`, `test_board_archive.py`, `test_pane_pool.py`: they start isolated tmux servers and end them with `kill-server`. The correction's boundary forbids tmux server and session kills, so they were not executed in this correction. The helper change is confined to `coord.wake`, `session.notify`, the new read operation and their validation.
- No app install or launch, no live worker wake, no live inbox, no screenshot, no contract merge, no push, no PR. No frame left a test process: the Swift transport is a fixture and the Python inbox is a fixture process. The real coord CLI ran only on private boards under a private HOME.

**Remaining gates.**
1. Independent re-review of b672b889f.
2. Field check mn-aefa29: the authorized live demonstration (an isolated test worker, a Holy that Erik builds and installs, an agent-do serving the board that speaks `coord-wake/1`).
3. agent-do mn-88d1ac is not merged (882291a is not an ancestor of agent-do main 7ca80b5). Until it is, Holy shows the ledger as unavailable and registers nothing.
4. The tmux-fixture Python suites above, when a run of them is permitted.

**Runtime limits that stay true (read from code.claude.com/docs/en/cross-session-messaging on 2026-11-06; they belong to the live check).**
- A sender gets no delivery receipt. Holy shows a socket write and says so.
- The worker's `crossSessionInbound` setting can `hold` or `refuse` a frame; Holy cannot observe either. With no value set the runtime decides from the two sessions' permission classes: a receiver that bypasses permission prompts holds a message from a sender that asserts no class and opens an approval dialog in its terminal, dropping the message when the dialog expires (five minutes by default); plan mode counts as bypassing where bypass is available. Holy refuses to post when the recipient's command line carries a bypass flag. A mode changed inside the session is invisible to that check.
- The runtime rate-limits repeated messages per sender and drops identical repeats arriving within a short window. Coord's instruction is the same text every time.
- Whether a delivered frame fires the worker's UserPromptSubmit hook was never observed. The earlier receipt stated it as fact; it is unverified.
- Codex and OpenCode have no inbox and stay pending. A remote board needs the contract on the remote host.

**Other limits.**
- Send records are evidence and the at-most-once guard: nothing deletes them.
- A request from the first build has no pinned store. If no record exists for it, it stays unknown until the worker acks or a person records the outcome.
- A reservation whose worker left Holy's roster is not released by Holy; it ends when the worker's coord presence lapses or Holy exits.
- This board's coord store holds `session-holyeriksmac` (dead, read-only overseer, no requests) from a test-host run of the first build. It was left as found.

**Superseded statements in the 2026-11-05 receipts.**
- "Holy is consumer `holy:<hostname>`": now a minted install identity; ownership is decided on Coord's id.
- "settles its own `dispatching`/`unknown` requests on restart from the journal and the worker's committed-prompt register", "`mutation.reconcile original_op=session.notify` establishes submission only from the committed-prompt register", "uncertain submission (unknown until the committed-prompt register speaks)": the register is not read; only the send record settles.
- "sends only after the journal shows dispatch recorded" stands, and `dispatch_recorded` no longer proves that nothing was sent.
- "declares `role set overseer` once per board, lists": the listing comes first.
- "the harness identity register matching coord's session" when present: the register is now required.
- "a wake message fires the worker's UserPromptSubmit hook": unverified, see above.
