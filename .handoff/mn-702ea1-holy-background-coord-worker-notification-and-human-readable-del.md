---
workflow: 2
manna: mn-702ea1
track: mn-9a97cc
source: 'Erik conversation 2026-11-03: background Holy worker notification, no GUI focus takeover; standalone agent-do'
base_commit: e571e0e48b7c817a0423584f72f1688ab4a3a32a
scope: 'Holy: background Coord worker notification and human-readable delivery status'
inputs:
- 'Erik conversation 2026-11-03: background Holy worker notification, no GUI focus takeover; standalone agent-do'
binding: sha256:188f5effef9d2d9a656933fb118385a3703d53500f5864ba4c92b24935dca032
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
