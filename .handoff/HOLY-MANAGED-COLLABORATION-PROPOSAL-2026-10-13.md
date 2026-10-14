# Holy Managed Collaboration

## Engineering proposal for approval

**Status:** Proposed, awaiting engineering approval\
**Date:** October 13, 2026\
**Owner:** Erik\
**Audience:** Engineering lead and implementation owners for Holy and agent-do\
**Scope:** Make the existing lead, Manna, worker, and review workflow run as one dependable system.

## 1. Decision requested

Approve an incremental extension of Holy and agent-do that lets the lead manage a complete round of work: dispatch agents, answer ordinary questions, collect results, request verification, route corrections, recover interrupted assignments, update the board, and retire finished sessions. Erik continues to discuss, direct, inspect, and change the work through the lead.

This workflow already exists. Erik and the lead currently supply much of its continuity by checking coord, relaying results, reopening sessions, resolving ownership, and arranging cleanup. The proposed change makes that coordination a supported capability of the tools.

The product goal is simple: **an entire project stays steerable while agents work, disagree, fail, and get replaced.**

The shortest route is to finish the existing return and attention paths, retain the relationship between an assignment and its sessions, and add a small delivery and lifecycle helper. Keep Manna as the work ledger, coord as shared coordination state, and Holy as the session and human interface. Use native harness interfaces for delivery. Start with the installed Claude and Codex harnesses, with the same contract available to either role.

There are two benefits. First, the routine chores disappear. Second, a complete round of collaboration becomes something Erik can delegate. Larger efforts and inexpensive comparisons between alternative implementations then become practical extensions of the same system.

Approval covers the build described below. It does not itself publish, deploy, apply a production migration, or start a worker campaign. Those actions retain the repository's existing authorization rules.

## 2. What the current code already provides

This proposal uses the source and board state inspected on October 13, 2026. Source pins and exact entry points are in section 12. The table distinguishes checked-in behavior from the additions being proposed.

| Area | Existing behavior | Required extension |
|---|---|---|
| Board | Holy reads canonical `manna state --json` and `manna estate --json`; mutations go through the CLI. | Render questions, results, review, and managed execution alongside each item. |
| Dispatch | Holy validates a ready item and sealed handoff, confirms the exact request, resolves the executable and directory on the destination host, and launches a worker that claims first. | Retain a durable assignment-to-session record after claim convergence. |
| Dispatch tracking | `HolyMannaWorkerFeedback` tracks launch-to-claim convergence. Its entry is removed when the claim or completion appears. The Manna ID also survives in the session note. | Follow the assignment through submission, review, correction, acceptance, and retirement. |
| Attention | Holy has provider identities, lifecycle metadata, host journals, and process-aware indicators. Agent-do's checked-in Codex hook template includes pulse writes and the coord doorbell. | Verify actual hook installation and event coverage, repair missing joins, and connect Holy's verdict to the existing coord write contract. |
| Wakeup | Coord already has a payload-free bell checked at turn boundaries. | Deliver a ledger-change wakeup to an idle managed lead or worker, with a recorded acknowledgement. A future user prompt must not be necessary to deliver it. |
| Completion | Manna can close from landed source-touching trailer evidence, operator authority, or claimant authority. The current `done` command accepts an ID. | Persist the report and review before closure. Keep work submission distinct from acceptance. |
| Ownership | Manna authenticates claims; a known label alone cannot impersonate an owner. | Add an explicit managed reassignment operation that invalidates the old attempt. |
| Cleanup | Holy has verified tmux liveness and kill operations, plus provider transcript indexing in Archive. | Retire the exact managed worker only after its work and transcript are preserved and it is safe to stop. |

Two earlier diagnoses are too broad to build against. Codex pulse support is now present in the checked-in hook template. Manna closure is no longer universally restricted to the original claimant. The remaining problems are delivery coverage, retained relationships, reports, and the complete lifecycle. Source availability still needs an installed acceptance test; this proposal does not treat it as proof that every current session emits the right events.

## 3. The experience to deliver

1. Erik and the lead agree on a change. The lead creates or updates the usual Manna items and sealed work orders.
2. Erik authorizes the selected work as a managed run. The run records its lead, allowed work, chosen harnesses, and action boundaries.
3. The lead dispatches ready work through the managed path. Holy shows every worker, its assignment, and its actual state. The worker claims before editing.
4. A worker records a question on the item. The lead is notified, reads the shared record, and answers there. The worker receives a wakeup and reads the answer. Erik can inspect the entire exchange.
5. A worker submits its report, commit references, and executed checks. The lead routes it to a reviewer. A review requiring changes returns to that assignment without a human relay.
6. Compatible changes are assembled in an integration checkout. The lead presents the candidate, review findings, and anything still unverified. Product inspection happens through the project's existing approved test or preview path.
7. Erik changes direction. The lead records the decision, updates the affected orders, pauses or redirects affected workers, and repeats only the acceptance work invalidated by the change.
8. Accepted work closes with its report attached. Finished workers retire after preservation and liveness checks. The lead remains available for the next discussion.

The lead communicates consequential actions, changed assumptions, disagreements, and failures as they happen. Each summary opens the underlying record or evidence. Routine state chatter is grouped in the work view. The full action history remains inspectable; the product does not promise access to a model's private reasoning.

## 4. The smallest architecture

### Keep the current division of responsibility

| Component | Owns | Does not decide |
|---|---|---|
| Manna | Work orders, dependencies, shared question/answer records, reports, reviews, acceptance, and claim authority. | Whether a process is alive or a terminal is safe to retire. |
| Coord | Presence, focus, path ownership, needs, artifact pointers, attention verdicts, and the existing bell. | Product acceptance or authoritative reassignment of a Manna claim. |
| Agent-do work helper | The durable link between work and execution attempts; native delivery; acknowledgements; recovery bookkeeping. | Product direction, acceptance criteria, or permission to exceed the approved run. |
| Holy | Session launch and terminal side effects, authoritative session observation, the work view, and human control. | A separate backlog or a competing copy of Manna's work state. |
| Lead and reviewing agents | Planning, interpreting questions, inspecting changes, reviewing evidence, and deciding the next in-scope action. | Elevating their own permissions. |

**Proposed entry point: `agent-do work`.** This is a small helper with a CLI and a local control connection. It is the one new tool proposed for taxonomy approval. It adds execution support without turning coord into private agent mail or turning the lead into a second background model.

Use one local SQLite database for execution metadata and delivery receipts, using the existing Python standard-library stack. Store it beneath the canonical repository's Git common directory, outside the tracked source tree. All linked worktrees resolve to that same store. Manna remains the durable, human-readable record of what was requested and returned.

Run the helper on demand, independently of a lead turn. A single owner lock prevents two helpers from controlling the same run. Reconnecting clients restart a stopped helper and reconcile its saved attempts with actual harness and Holy state before acting. The database is local to the run's controlling host; another machine connects through the existing SSH transport. There is no replicated database or automatic controller failover in this build.

Expose only the Holy operations needed by the helper: launch a managed worker, observe its exact identity, request interruption, and retire it. Route these to existing Holy implementations through a local authenticated endpoint. Reuse the planned `holyctl` observation contract where it fits. A request names a run and exact session, never an arbitrary terminal command.

If Holy is unavailable, its launch and terminal-control operations remain visibly pending. Existing workers can continue; the next connection reconciles their records. The helper must not start a second, hidden launch path to compensate.

### Keep records small

The helper needs three record types:

| Record | Essential fields |
|---|---|
| Run | Run ID; canonical board/host; lead session; authorized items or track; action scope; active/paused/complete state. |
| Attempt | Item ID; work-order revision and binding; attempt ID; controlling run; harness/thread identity; Holy/session/tmux identity where present; checkout; execution state; last durable result. |
| Delivery | Delivery ID; sender and recipient attempt; Manna record ID and revision; pending/acknowledged/failed state; provider receipt. |

Use existing identifiers and record their relationships. An item, an execution attempt, a provider conversation, and a tmux session are different objects. One item can have several attempts. A human-readable Manna label is never an ownership credential.

Do not put transcript streams or a duplicate backlog in this database. Preserve provider transcripts through Archive. Persist work-order changes and substantive exchanges through Manna. The helper database holds the operational facts needed to reconnect and avoid duplicate actions.

## 5. Finish the shared ledger and return path

Extend Manna with one item-record mechanism for **question, answer, decision, result, and review**. Each record has an immutable ID, author, item, attempt where applicable, work-order revision, optional reply-to ID, body, and evidence references. Show these records through the CLI and Holy's item inspector.

Use the existing Manna locking and transaction patterns. Proposed CLI additions are `manna record` and `manna records`; extend `manna done` to accept a report file or standard input through the same mechanism. Final spellings are part of taxonomy approval, not an invitation to create several overlapping tools. A managed run requires compatible Manna and adapter capabilities on every participating host before dispatch.

A result must be recordable while the item is still in progress. A worker finishing its turn is a submission event. Review and required acceptance decide whether the item can close. A managed item must not bypass its declared acceptance because a source-touching trailer exists. Extend the managed completion path inside Manna so all supported CLI callers observe that rule; preserve current behavior for ordinary unmanaged items.

The result contains the full readable report plus a small structured envelope:

- The assignment revision and exact commit or source tree inspected.
- What changed and how to exercise the result.
- Checks actually executed, their exit results, and evidence paths.
- Assumptions that affected implementation and anything still unverified.
- Outcome: submitted, blocked, or failed.

A review names the exact submitted result and source tree it evaluated, its findings, and whether changes are required. Integration acceptance names the combined tree. The system must never apply a passing review of an older tree to a newer one automatically.

Store these records separately from the sealed work-order body. Adding a report must not change the order's binding and invalidate the assignment it is reporting on. A scope change deliberately creates a new work-order revision and seal.

Existing item `mn-42501b` supplies the report-at-done starting point. Expand its scope to include submission before closure and shared item records when implementation is approved. Use one canonical report; drops and wakeups carry pointers.

## 6. Connect the agents through supported interfaces

### The ledger carries the conversation

A worker records a question, creates the usual coord need or pointer, and the helper delivers a wakeup to the lead. The lead reads the item, writes its answer, and the helper wakes the worker. Native delivery carries the record reference and fixed routing context. It does not create a second private conversation containing the only copy of a decision.

Record delivery before sending. Use a delivery ID and recipient attempt to deduplicate. Mark it acknowledged only after the adapter confirms the corresponding input was accepted or the recipient acknowledges reading the record. After an ambiguous send, inspect provider state before retrying. If acceptance cannot be established, show delivery as uncertain and stop automatic replay of that action.

The existing bell remains useful. Its turn-boundary behavior alone does not prove that a fully idle session can be woken. Keep inexpensive reconciliation where it protects against missed events; replacing every existing poller is outside this change.

### One adapter contract

Each adapter exposes: **launch or adopt, inspect, deliver, interrupt, resume, and observe events**. It declares which operations it supports and returns the native session identity. It translates native activity into the common record without guessing completion from terminal text.

| Initial adapter | Proposed native path | Required proof |
|---|---|---|
| Codex | A dedicated app-server connection for managed sessions, using thread/turn operations and native notifications. | Delivery, questions, interruption, resume, and the correct thread-to-Holy identity. Existing `--no-daemon` TUI sessions are not assumed to be controllable through a different app-server. |
| Claude Code | Native channel delivery for an attached interactive lead where available; structured CLI/SDK input and event streams for managed sessions. | An idle session receives the pointer, its response is visible, questions and permissions route correctly, and resuming preserves the intended session. |
| Additional harness | Implement the same small contract using the harness's supported interfaces. | Advertise missing capabilities. A session without inbound delivery can participate in manual mode but cannot be labeled fully managed. |

Current installed versions inspected were Codex CLI 0.157.1 and Claude Code 2.1.296. Official Codex documentation describes thread resume, turn start/steer/interrupt, and notifications. Claude documents structured output, session continuation, and channels, with channels still a preview feature. These establish implementation paths, not completed integration tests. [E1][E2][E3]

Prove the two adapters before expanding the UI. Use the supported authenticated path for each harness and retain existing permissions. Do not replace subscription authentication with an assumed API-key billing route. Do not type answers or permission responses into panes.

Managed sessions must remain visible in Holy. Reuse the roster and Archive transcript rendering for a live managed transcript where an adapter cannot retain its native terminal view. Human input and approvals go through that adapter. An observer display must be labeled as such. Existing ordinary terminal sessions keep their current behavior; adoption requires a real native connection and an exact identity match.

## 7. Authority, recovery, and retirement

### Give the lead useful authority once

The approved run identifies the work it may coordinate. Within that scope, the lead can dispatch assignments, answer implementation questions, request review, return findings, refine tasks, and perform authorized recovery without Erik approving every message.

A change to the agreed product direction or action boundaries comes from Erik or is presented to him. Existing requirements for production schema changes, deployment, publishing, secrets, and destructive operations still apply. A readable decision on Manna is not a new permission grant.

Adapters distinguish an ordinary work question from a native permission request and a dependency wait. The lead can answer the first within the approved scope. A permission request follows the existing human approval path; a generic blocked or idle indicator cannot authorize an answer on the human's behalf.

The older Second Chair design structurally required human Enter for every relay. This proposal changes that rule **for explicit managed runs using native interfaces and the shared ledger**. It does not implement the parked autonomous pane-typing system. The approval in section 11 makes this change explicit instead of leaving two contradictory rules in force. [S8]

### Recovery belongs to the managed assignment

Add a Manna reassignment operation that checks the expected current owner and attempt under the board lock, records the reason, advances the attempt, and invalidates the old claimant's managed authority. Give the run controller a scoped authority to perform this operation; give each worker its own attempt credential. Do not distribute one reusable claim secret among the lead, worker, and UI.

Before reassignment, establish that the old worker stopped or isolate its checkout from the replacement. A failed SSH probe means unknown, not dead. An unreachable worker keeps its existing files; a replacement cannot become a simultaneous writer in that checkout. Preserve uncommitted changes, report them, and recover them through review. Cleanup never deletes the only copy.

The scope of this protection is coordination correctness among trusted local agents. The processes share the user's account; this proposal does not claim hostile-process isolation.

| Event | Required behavior |
|---|---|
| Worker ends unexpectedly | Preserve its worktree and last result; expose interruption; resume or replace through the managed reassignment path. |
| Worker asks a question | Keep the claim; show the question and its intended recipient; wake the lead. |
| Lead disconnects | Preserve incoming results and questions. Reconnect the same lead, or explicitly attach a successor with the current plan and unresolved records. |
| Holy or helper restarts | Reload records, observe real sessions, and reconcile before sending or launching anything. |
| Connection or delivery is uncertain | Show unknown/pending. Do not infer failure, release ownership, or replay a consequential action blindly. |
| Scope changes | Pin the new order revision; identify affected work; invalidate dependent acceptance; acknowledge the revision before affected work resumes. |

### Retire only a finished managed worker

Automatic retirement requires an accepted assignment or an explicitly canceled attempt, preserved reports and transcript, accounted-for working-tree changes, and confirmation that the exact worker is no longer doing useful work. Use Holy's existing verified kill path for tmux sessions. A permission prompt or an unanswered question is never cleanup eligibility.

Keep the transcript and work artifacts after retirement. Retiring a session does not delete its worktree. A failed archive or uncertain liveness check leaves the session visible with the reason. Lead sessions retire only through an explicit lead change or human action.

## 8. Make the work visible and correctable

Extend the existing Board inspector with a work section containing:

- Current assignment revision, agent, attempt, and checkout.
- Questions, answers, and decisions in order.
- Submission and review with direct evidence links.
- The latest integration candidate and remaining acceptance.
- Delivery or recovery failures and a direct way to pause the run.

The roster keeps session identity stable and adds the linked item and reason for attention. Preserve the distinction between process state, work state, and acceptance. An idle process can own blocked work; a finished turn can contain a question; a closed item can still have a session awaiting safe retirement.

When Erik changes direction, the lead records what changed and names the affected items. The helper enforces the declared revision boundary; it does not use an LLM to guess that two requirements are equivalent. Unaffected work and valid checks stay intact. Where the lead cannot establish the impact, it requests a narrow investigation before continuing dependent work.

A reviewer or integration agent uses a separate checkout and the repository's canonical full validation path. Workers retain focused validation. The lead coordinates this work and discusses its consequences with Erik. Different model families are selectable; they are not a substitute for independent checks and a working product.

Show an integrated candidate as soon as it is useful to inspect. Live app launches, installs, and visual acceptance still use the repo's coordinated acceptance path. This feature must not accidentally launch the installed Holy app merely because a worker submitted a result.

## 9. Build in this order

Each step extends the production path and has a concrete exit condition. There is no scheduling estimate or separate platform build.

| Step | Implementation | Exit condition |
|---|---|---|
| 1. Put the return on the item | Extend Manna records and report submission; expose them in canonical state/show and Holy's inspector. Update the worker brief to submit its report separately from the work order. Build on `mn-42501b`. | A worker submits while the item remains open for acceptance. The lead reads the full report and evidence directly from the item. |
| 2. Keep the worker attached to its work | Persist run/attempt/session mappings beyond claim convergence. Join existing pulse and Holy state; complete `mn-7a8cae` against the shipped coord write contract. | Restart Holy and recover the exact assignment, worker, question state, and submission without relying on a session title. |
| 3. Close the communication loop | Add the `agent-do work` helper, ledger-reference delivery, adapters, acknowledgements, and Holy's narrow control endpoint. | An idle lead receives a worker question, answers it, and the worker continues with no human relay. Repeat with the two harnesses swapping roles. |
| 4. Close the work loop | Add scoped managed claim transfer, review/correction routing, integration acceptance, and verified retirement. | A failed worker can be replaced safely; a reviewer can request and receive a correction; accepted work closes and its worker retires with records preserved. |
| 5. Prove steering during execution | Apply work-order revisions to affected attempts and checks, retain unaffected results, and surface the integrated candidate. | Erik changes a running assignment and the final accepted candidate follows the revised intent, with the revision and review visible. |

Put portable helper code under a single new `tools/agent-work/` package in agent-do, with the normal registry, contracts, help, and tests. Manna changes belong in its existing Rust implementation. Holy changes stay in Board, session launch/observation, a small local command endpoint, and existing transcript/lifecycle surfaces. Exact new filenames can follow the repository's conventions; no shared renderer or terminal-engine rewrite is required.

Use the existing primary Manna board as the canonical work root while agents build in isolated worktrees. Add canonical-root resolution to coord and use it from every managed attempt; do not copy boards or create competing coordination stores. The current coord resolver uses each checkout's Git directory, so linked worktrees need deliberate handling. [S7]

## 10. Acceptance

The initial proving run uses one lead, two workers, and one reviewer across the two supported harnesses. This is a test arrangement, not a required team size. Use an ordinary change that has an observable integrated result.

| Scenario | Pass condition |
|---|---|
| Dispatch | The ready item and sealed revision are checked at execution. The worker claims before editing; duplicate requests do not create a second active attempt. |
| Shared question | A question is visible on Manna and Holy, reaches an idle lead, and receives a recorded answer that reaches the worker. No copying, pasting, or extra user turn is required. |
| Return and correction | Submission retains its report and exact commit. A reviewer requests a correction, the worker returns it, and review references the corrected tree. |
| Worker failure | Interrupt a worker process in the test run. Recovery preserves its files, records reassignment, and prevents the old attempt from submitting authoritative completion. |
| Changed direction | Revise an affected requirement while work is in progress. The affected worker acknowledges it; stale acceptance is rejected; unrelated accepted evidence survives. |
| Lost connection | Simulate an unreachable endpoint. The system shows unknown and does not steal the claim, create a competing writer, or silently mark delivery successful. |
| Reconnect | Restart Holy and the helper at a delivery boundary. Reconciliation restores the run without duplicate dispatch or duplicate correction orders. |
| Human control | A pause stops new dispatch and new coordination actions; active execution is interrupted where supported and otherwise shown as stopping. A human can inspect and take over any live question. |
| Integrated acceptance | Canonical full checks run against the combined tree and the actual user journey is inspected through the approved project path. Individual worker success cannot substitute for this result. |
| Cleanup | Only eligible managed workers retire. The report, transcript, and changes remain available. A worker awaiting an answer or permission stays visible. |
| Interoperability | Swap lead and worker harnesses. The same ledger, review, and recovery flow works without changing the work-order format. |

Automated coverage belongs beside the existing Manna transaction tests, coord pulse/doorbell tests, and Holy Board action tests. Add adapter contract fixtures, then run real delivery and recovery tests through both installed harnesses. Fixture passes do not replace the real loop.

For Holy, use `HolyMannaBoardActionsTests`, the relevant lifecycle and identity suites, and the repository's existing build contract. Execute app-hosted tests in the coordinated test window; compilation alone is not a passing test receipt. Agent-do additions must pass its registry/contracts validation and focused Python/Rust tests.

Completion means the whole proving run succeeds with no manual transport or ownership repair. Remaining product decisions can still reach Erik. Track the number of manual relay/recovery interventions and unresolved lifecycle faults during the run; do not use ticket closure counts as the quality measure.

## 11. Approval and deliberate limits

Approve these decisions together:

| Decision | Recommended approval |
|---|---|
| Product | Make managed collaboration an optional capability of Holy and agent-do, preserving the existing lead conversation and Manna workflow. |
| Lead authority | Allow direct coordination within an explicitly approved run, with shared records and existing side-effect permission boundaries. This replaces per-message human Enter for this mode. |
| Data and ownership | Add Manna item records, managed acceptance, and scoped reassignment. Add the small local execution store without duplicating the backlog. |
| Interfaces | Approve the `agent-do work` tool and narrow Holy control endpoint; use native harness adapters with visible capability limits. |
| Delivery | Build the five steps above and accept the complete mixed-harness proving run, including failure and changed direction. |

**Reviewer disposition:** Approve / Approve with changes / Return for revision\
**Required changes:** ______________________________________________\
**Approver:** __________________________

Keep the first build local to one controlling host, with existing SSH reach to execution hosts. Retain present source-control and release boundaries. Use the user's installed harnesses and normal authentication. Avoid a new cloud service, workflow framework, message broker, universal agent standard, model-routing system, voice interface, or replica of every provider's UI.

Two failure modes deserve explicit design attention: native delivery may not support an existing interactive session, and ownership can remain ambiguous after a connection loss. The adapter proof and exact-attempt reconciliation above address them directly. Do not hide either behind terminal typing or automatic claim release.

**Optional after core completion:** competing small implementations, broader harness support, and several managed runs progressing together. These become cheap extensions after dispatch, delivery, review, recovery, and retirement work reliably. They are not prerequisites for removing today's chores.

## 12. Source map and existing work

### Pinned repositories

- Holy: `/Users/erik/Custom-Coding/holy-ghostty`, HEAD `28477d312560878d5d31499bbbc8f05cc84556c7`.
- Agent-do: `/Users/erik/Custom-Coding/agent-do`, HEAD `fe91113e84b8347991740c5965488c61a04b0886`.
- The inspected production paths below had no working-tree changes against these pins at the review checkpoint. Board status is a separate live snapshot and can change independently.

| Ref | Repository and source | Supports |
|---|---|---|
| S1 | Holy: `macos/Sources/HolyGhostty/Board/HolyMannaBoardWorker.swift`, `HolyMannaWorkerDispatch.brief` and `launchSpec`; `HolyMannaBoardClient.swift`, `state` and `estate`. | Existing dispatch, claim-first brief, native command arguments, and canonical Board reads. |
| S2 | Holy: `macos/Sources/HolyGhostty/Board/HolyMannaBoardStore.swift`, `HolyMannaWorkerFeedback`, `confirmWorker`, `trackWorker`, claim convergence, and `availableMutations`. | Current launch tracking and UI action scope. |
| S3 | Holy: `macos/Sources/HolyGhostty/AgentState/HolyAgentStateEnvelope.swift`; `docs/holy-ghostty/engineering-spec.md`, Harness Identity and Attention and Host Journal. | Existing identity, event, attention, and host persistence contracts. |
| S4 | Holy: `macos/Sources/HolyGhostty/Tmux/HolyTmuxLifecycleService.swift`, `verifyLiveIdentity` and `killVerified`; `Archive/HolyArchiveProviders.swift`. | Exact-session liveness, retirement, and provider history integration. |
| S5 | Agent-do: `tools/agent-manna/src/main.rs`, `Done`, `get_session_identity`, and `cmd_done`; `issue.rs`, `SessionIdentity` and `require_owner`; `store.rs`. | Current report gap, authenticated claims, evidence-based closure, and transaction mechanisms. |
| S6 | Agent-do: `hooks/codex/hooks.json.example`; `hooks/claude/agent-do-coord-doorbell.py`; `tools/agent-coord`, `record_explicit_pulse`. | Checked-in pulse and turn-boundary doorbell support; supervisor writes preserve hook-owned fields and do not renew liveness. |
| S7 | Agent-do: `tools/agent-coord`, `resolve_project_paths`. | Current worktree-local Git-directory resolution. |
| S8 | Holy: `.handoff/OVERSEER-JARVIS-PLAN-2026-07-16.md`, Second Chair pivot, architecture split, and July 17 review outcomes. | Previous human-Enter boundary and ownership split that this managed mode deliberately revises. |
| S9 | Holy: `macos/Tests/HolyGhostty/HolyMannaBoardActionsTests.swift`; `.github/workflows/holy-build-contract.yml`; `docs/holy-ghostty/engineering-spec.md`, release/test procedure. | Existing regression-test seams and actual app-hosted acceptance constraints. |

### Reuse existing board items

| Board and item | Observed state | Treatment |
|---|---|---|
| Agent-do `mn-42501b` | Open | Starting point for reports on the item; extend for submission and shared records. |
| Agent-do `mn-dd4384` | Done | Reuse the ledger-only doorbell; add native idle delivery without private message state. |
| Agent-do `mn-86a41b` | Done | Reuse the explicit supervisor pulse write API. |
| Holy `mn-7a8cae` | Open | Complete the Holy-to-coord attention connection. |
| Holy `mn-e13961` | Open | Its own description says identity and lifecycle foundations substantially landed; reuse them and finish coverage/versioning relevant to the managed adapters. |
| Holy `mn-e59548` | Open | Reuse planned read-only observation semantics when shaping the narrow control endpoint. |
| Holy Second Chair and parked relay items | Mixed open/blocked | Review overlap after this proposal is approved. Do not make the entire old Jarvis or Second Chair roadmap a dependency. |

### Provider references

- **E1:** [Codex App Server](https://learn.chatgpt.com/docs/app-server). Native thread and turn lifecycle, delivery, events, and approval interfaces. Accessed October 13, 2026.
- **E2:** [Run Claude Code programmatically](https://code.claude.com/docs/en/headless). Structured output and continuation interfaces. Accessed October 13, 2026.
- **E3:** [Push events into a running session with channels](https://code.claude.com/docs/en/channels). Native inbound events and the current preview restrictions. Accessed October 13, 2026.

**TL;DR (12th grade):** Build on the system already in use. Put questions and results on Manna, keep every assignment linked to its workers, and let a small agent-do helper deliver updates and manage the execution records. Let the lead coordinate directly within the approved work while Holy shows the conversation, evidence, and actual session state. Finish the loop with review, safe recovery, and cleanup. Prove it by completing a real change across two harnesses, recovering a failed worker, and changing direction during the build without Erik having to relay messages or repair ownership.
