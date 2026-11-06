---
workflow: 2
manna: mn-bad108
track: mn-5db142
source: 'Erik conversation 2026-11-06: Studio Hosts is unusable, Attach gives no result, refresh loses place; approved investigation and restore-screen design'
base_commit: 1426aaf3628c7979ce8b54c1717695d39c4f3b8a
scope: '[P1][HOSTS] Make session restoration clear, responsive and stable during refresh'
inputs:
- 'Erik conversation 2026-11-06: Studio Hosts is unusable, Attach gives no result, refresh loses place; approved investigation and restore-screen design'
binding: sha256:5a08382f60aa6d578ab08ff31de4f0d3116ece8884817039f095dabbc3938fe5
---

# Handoff: [P1][HOSTS] Make session restoration clear, responsive and stable during refresh

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-bad108
```

## Scope

[P1][HOSTS] Make session restoration clear, responsive and stable during refresh.

## Inputs

- Erik's approved Hosts restoration discussion and instruction to prepare this ticket, 2026-11-06.
- Current production source at the audit baseline and the read-only Studio sample summarized below.
- Existing related lane `mn-78b91f` and installed field check `mn-b6f422`.

## Work order

### Verification boundary: isolated fixtures only (Erik, 2026-11-06, binding on every agent)

Erik, 2026-11-06, after this item was claimed: "I do not want it doing any real world test no real restoration or bulk restoration that would screw up my working experience".

This restriction governs every acceptance case and instruction below, and wins wherever another line could be read more broadly:

- Every Restore, Open, Connecting, failure and bulk case in this work order means an isolated fixture test with inert, owned dependencies. None of them authorizes a real restoration, a real bulk restoration, or a live attach or detach.
- Do not touch Erik's running Holy app, its terminals or sessions, any tmux server (live or test), any SSH host or connection, any live board, or his databases. No install, relaunch or quit of the working app. No session input.
- Run an app-hosted test only after its startup and every dependency it reaches are shown inert against live state. Otherwise leave it unrun and report the exact check as unrun.
- Installed and live acceptance stay unperformed in this lane. References below to `mn-b6f422` or to installed checks record a later gate that needs Erik's separate, explicit authorization. They are not permission to test live.

Recorded by the claim-holder at the orchestrator's relay (Coord drop `drp-79f8cf3ede08`); the sentence in quotation marks is Erik's own.

### Report and approved scope

Erik's 2026-11-06 report: on Studio, Hosts is effectively unusable, Attach gives no feedback or visible result, and constant refreshing loses his place. He approved a simple restoration workflow and requested this ticket be prepared for a build agent. This work order supersedes the narrower 2026-11-05 performance-only brief. Filing it does not start implementation or authorize live-session actions.

Build one coherent repair: Hosts lets the user find an existing session, restore or open it, see the actual outcome, and retain their place while discovery continues. Fifty-plus sessions is a normal supported workspace, not a reason to truncate the list or limit the user's workflow.

### Screen and interaction contract

- Keep host selection and search immediately accessible. Search covers the available project, agent, task and session labels. Reuse existing controls and Holy styling; no new dashboard or navigation system.
- Use a compact, stable list with the information needed to identify a session and one clear primary action. Keep runtime/group information useful without moving the user's current row during enrichment.
- Show `Restore` for a discovered session needing a viewer, `Connecting...` while work is pending, and `Open` only when Holy has a usable connection. An existing exited viewer must actually reconnect, not merely be selected. Show a concrete failure and retry on the affected row; no silent nil result or endless spinner.
- A successful single-session restore opens the connected terminal. A failure leaves Hosts open with its error. Clicking `Open` goes to the existing healthy terminal without creating another viewer or worker.
- Bulk `Restore selected` keeps Hosts open, reports progress and an outcome for each requested session, and retains failed selections for a deliberate retry. Disable or deduplicate repeated action requests while the same session is connecting. A bulk partial failure is not overall success.
- Preserve host choice, search, still-valid selection and scroll anchor through initial discovery, refresh and enrichment. Retain known display details while new details are pending. Apply genuine additions/removals and changed data without rebuilding or shuffling the list after every inspection result.
- Keep background refresh status in a compact, stable location. Loading or error text must not repeatedly insert/remove a large block above the rows. Display truthful freshness and failure state with technical details on demand.
- Move SSH editing, bridge setup, raw diagnostics and destructive session actions behind host settings/details or an explicit secondary menu. Preserve their existing safeguards; they are not primary restoration controls.

## Investigation evidence to start from

Source baseline inspected: `1426aaf3628c7979ce8b54c1717695d39c4f3b8a`. Read the current implementation before editing; this pin is an audit reference, not an instruction to roll back. Relevant functions and findings:

1. `HolyWorkspaceStore.startActiveTmuxMetadataRefresh` schedules local refresh every 15 seconds while local sessions exist. Despite the cheap-metadata comment, `refreshLocalTmuxSessions` calls the full census/detail path, which inspects sessions separately and publishes whole inventories after each result.
2. `HolyRemoteTmuxDiscoveryService.discoverHostsInventory` replaces observed rows with census rows and enriches them individually. `HolyHostsDiscoveryProgress.merging` retains failed/unobserved scopes but does not preserve enriched fields of the same observed session. If runtime or display information was obtained only through inspection, it can disappear and return, affecting group and sort order. This is a source-level mechanism for row movement, not proof that every session loses every field.
3. `HolyHostsDiscoveryProgress.merging` sorts by computed display title on each publication. `HolyDiscoveredTmuxSession.localMachineTitleCandidates` asks `Host.current().localizedName` and reads the environment inside title comparisons. The live sample caught this cost on the main thread.
4. The Hosts sheet observes the broad workspace store, renders eager nested stacks, derives groups/sorts repeatedly, and inserts its progress banner above rows. These amplify publication and layout pressure; measure the contribution before choosing the smallest repair.
5. `HolyWorkspaceStore.attachDiscoveredTmuxSession`'s existing-roster branch updates metadata, selects the existing object and persists. It does not test connection health or invoke the existing `repairAttachment` path. The Hosts caller passes `keepHostsOpen: true` and discards the returned session. `HolyDiscoveredTmuxSessionRow` has only a fire-and-forget Attach closure and no pending/result state. This explains a real silent/no-repair path; the investigator did not execute Erik's particular failing click.

### Live sample receipt and its limits

Read-only sample of the installed Studio process: `/Applications/Holy Ghostty.app/Contents/MacOS/holy-ghostty`, PID 29939, app version 0.50 (1), app launch 2026-11-05 13:07:09 -0600. Sample taken 2026-11-06 09:57:15 -0600 with `/usr/bin/sample 29939 2 10 -file .dev/hosts-investigation-20261106/studio.sample.txt`.

Of 69 main-thread sample observations, 41 were in local discovery progress -> inventory merge -> sort -> title normalization. Stack frames include `NSHost.localizedName`, `SCDynamicStoreCopyComputerName` and environment copying. Thirteen observations were in SwiftUI update/layout transactions. The raw sample is local ignored evidence at `.dev/hosts-investigation-20261106/studio.sample.txt`; the facts needed to proceed are included here for agents on another checkout or machine.

This is a short diagnosis sample, not a complete frame-time benchmark, a controlled scrolling test or an Attach acceptance receipt. The installed binary's source pin was not established from its version string. Its sampled functions remain present in the inspected source. No app installation, session action, tmux modification or production-path test was performed by this investigation.

## Implementation responsibilities

1. Repair the production restoration path and return observable action results. Reuse the existing viewer/session supervisor and identity-aware reconnection mechanisms. Distinguish a healthy existing viewer, an exited existing viewer, an archived session and a discovered session not yet represented in Holy. Success means the connection is established according to the existing attachment contract, not simply that a record was created or selected.
2. Preserve exact host, socket and session/incarnation targeting. A stale or replaced identity must be refused with an actionable result. Do not bypass identity fences, auto-create missing server sessions or attach another client to an unintended target to make Restore appear successful. Preserve notes, task context and roster identity on readoption/reconnection.
3. Fix the measured refresh work. Separate cheap membership/metadata needs from expensive enrichment where the evidence warrants it; avoid repeated system lookups within sort comparators, reuse derived data, and publish changed results in bounded/coalesced updates. Keep the final update and error/freshness semantics correct. Consider narrower observation and lazy row rendering based on the measured production path.
4. Preserve list continuity independently of data freshness. Do not treat observation timestamps alone as display changes. A new census must not erase last-known details for the same verified identity while inspection is pending. Old details must never be inherited by a different session incarnation. Failed scopes retain clearly marked observations, never fabricated absence or success.
5. Implement the approved simpler screen and action feedback together. Slower polling alone, disabled updates, a frozen list, row truncation or a spinner wrapped around the existing selection-only Attach branch do not satisfy this ticket.
6. Keep the change within Hosts, its data publication and restoration integration. Reuse the SSH/Host Link architecture. This is not authorization for another connectivity rewrite, a new state store or parallel transport/controller.

## Required acceptance evidence

Run focused regression checks through the actual store/action/view code with isolated dependencies. Demonstrate failures on the pre-fix behavior where feasible, then execute on the fix. Do not replace production decision logic with a parallel test implementation.

| Case | Required result |
| --- | --- |
| Existing healthy session | Open selects/focuses that terminal; no duplicate viewer, roster record or worker. |
| Existing session with an exited viewer | Restore invokes the real reconnection decision path; Connecting and terminal success/failure are visible. Selection alone cannot pass. |
| Archived and newly discovered sessions | Correct identity is readopted/attached through the existing path, preserving saved metadata where present. |
| Identity changes while an action is pending | Refuse the obsolete target, keep an actionable row result, and never open a replacement session by name alone. |
| Slow, failed or refused attachment | Immediate pending feedback, bounded completion, specific failure and retry; no premature success or silently discarded result. |
| Repeated clicks and bulk partial failures | At most one in-flight request per identity; one outcome per selected session; healthy successes open correctly and failures remain discoverable. |
| Unchanged refresh and census/enrichment transitions | No unnecessary full-list reconstruction or known-metadata downgrade; stable row identity, selection and scroll anchor. |
| Real updates, additions/removals and failed scopes | New facts arrive, genuine absence follows authoritative evidence, retained observations remain labeled, final coalesced update is delivered. |
| Open/close, search and host switching during refresh | No accumulated sheet-owned tasks/observers, no completion applied to the wrong host/identity, and required background monitoring remains functional. |

Profile the same production view before and after with at least 50 representative sessions and a larger fixture, including local and remote-shaped data. Record the actual build, hardware, row/host counts, refresh conditions, frame/hitch behavior, main-thread work and publication rates. Exercise scrolling, selection, search and actions during idle display, refresh bursts and unchanged updates. Use the display's real cadence to interpret hitches; do not invent a universal threshold. Capture isolated fixture visuals showing the normal list, pending/failure/success states and bulk outcomes. A compile alone is not performance or visual acceptance.

Existing tests to extend include `macos/Tests/HolyGhostty/HolyHostsDiscoveryTests.swift`, the relevant restore/supervisor and model tests, and safe Host Link boundary tests if those paths change. `macos/Package.swift` provides the non-app-hosted Host Link test target. UI/store tests use the Xcode `Ghostty` scheme, `GhosttyTests` target, serial execution and `-skip-testing:GhosttyUITests` with explicit `-only-testing:GhosttyTests/<relevant suite>` selections. Inspect test startup and dependencies before running; the ordinary Host Link Python discovery command includes tmux-starting/teardown suites and is not an authorized blanket validation command here. Report executed tests, compilation, isolated profiling and installed acceptance separately.

## Safety and concurrent ownership

- Never kill a tmux server, including an isolated test server. Do not run tests whose setup/teardown starts or stops tmux servers under this assignment. Do not stop, restart, attach/detach, send input to, or otherwise alter the user's sessions or SSH connections for tests or profiling.
- Use isolated fixture state and owned dependencies with the real production code. Before any app-hosted test or fixture UI, ensure it cannot start discovery/convergence/wake consumers against live boards, sessions or the user's database. If that isolation is not established, report the exact blocked check instead of running it against the live workspace.
- Builds and safe isolated tests are in scope for the builder. Installation, relaunching the user's Holy app, live restoration, screenshots of private session contents, worker launches, pushes and PRs are not. No sshd/Tailscale/database changes or manual metadata patches as a substitute for repairing the production path.
- Claim this item and verify the current handoff seal before editing. Inspect Coord and split shared file ownership before building; preserve other workers' changes and stage exact owned paths only.

## Related work and release boundary

`mn-78b91f` remains the independent discovery-source enumeration and public-facing status lane. This item owns responsiveness, stable presentation and restoration actions/feedback. Coordinate `HolyRemoteHostsSheet`, discovery progress and workspace publication changes with that lane; do not duplicate its source enumeration work or create an artificial blocker. Reuse its status model when available and keep truthful states in the meantime.

Both repairs still feed installed MacBook-to-Studio acceptance `mn-b6f422`, Host Link P7 `mn-5eb745` and final release certification `mn-3bb820`. Installed checks must cover the Studio local workflow reported here as well as the MacBook remote workflow, including actual restoration and feedback once Erik authorizes that operation. Record any remaining installed checks explicitly for the reviewer and field-check owner. Do not run a live fleet restoration or soak inside this build lane.

Release index: `.handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md`. Its performance-only shorthand predates this approved 2026-11-06 expansion; this sealed item is authoritative for its current scope. No release gate is passed by filing the updated work order.

## Completion

1. Commit the verified implementation and focused regressions with `Manna: mn-bad108`. Preserve foreign edits. No push or PR.
2. Add a concise return with dispositions for the measured causes and restoration cases, exact executed commands/results, before/after profiling evidence, and any remaining installed gate.
3. Reseal with `agent-do manna handoff seal mn-bad108`. Save work-order/return copies to iCloud Transfer and Obsidian `+/Holy Artifacts/Manna` using the explicit folder argument.
4. Return **SUBMITTED for independent review; do not self-close**. If the item is unmanaged, record SUBMITTED in the sealed return rather than claiming the board supports that lifecycle state. The reviewer records source acceptance; installed evidence remains a distinct release requirement.

## Return: SUBMITTED for independent review (claim-holder, 2026-11-06, third submission)

**Not self-closed.** `mn-bad108` is unmanaged, so this line is the record of SUBMITTED. The board status stays `in_progress` under my claim until the reviewer rules. Installed acceptance was not performed and is still owed.

Source, all on `main`, not pushed, no PR:

- `077c0ee57cce1d019f7147b7ed9f95eb8e536c5f`, the change.
- `df61a858770f0f3055e6bc650d64da9ccd882e9b`, the correction the independent review asked for (Coord drop `drp-e1cc66fa5684`).
- `333195644a81e6e91c9d926070d935946892b493`, fixes from a second read of the restore path. **This is the revision to review**, and the one the final receipts ran on. Between the last two sits `44ecff52a` from another lane, which touches none of these files.

Built in a worktree (`.dev/mn-bad108/lane`, branch `mn-bad108-hosts-restore`) because the shared test target was mid-edit under `mn-81584f`, then rebased onto that lane's commits and fast-forwarded. Foreign edits in the checkout were left as they were.

### Independent review finding, and its correction

**Finding** (`.dev/combined-hosts-indicators-build-20261106/hosts-feedback/review.md`): on `077c0ee57`, `refreshHostsRowStatuses()` let a running viewer plus any attached client make a row say `Open`, remote rows included, and it checked that before a recorded failure. A restore that could not confirm its own viewer therefore showed `Open` whenever another machine held a client on the session. The finding is correct. I had listed the count-based remote label as a limitation; it was a defect.

**Correction** (`df61a8587`):

- A failed restore keeps its reason on the row until that row is tried again. Nothing else that attaches to the session clears it.
- A remote row says `Open` only on proof recorded for the session's current viewer: a restore that Host Link confirmed, or an `Open` click that Host Link confirmed (the click now records its proof).
- That proof ages. A refresh that began after it ends it at once when the server counts no client, and otherwise asks the host about that exact viewer again; only `attached` keeps it.
- A local tmux server reports its clients only as a count, so a local row keeps the converge rule, behind the same failure-first order.

**Evidence, executed:**

| Check | Result |
| --- | --- |
| The reviewer's probe, unmodified (`probe.py`, sha256 `2bb363dd5088…`), on the corrected file | exit 0: all four cases pass, the two that failed and the two controls. Log in `.dev/mn-bad108/evidence/reviewer-probe-on-correction/` |
| `aRemoteRestoreThatIsNeverConfirmedKeepsItsFailureWhileAnotherClientIsAttached` | The row shows the failure with another client attached, keeps it when a second one attaches, and says `Open` after a retry the host confirms |
| `aRemoteRowSaysOpenOnlyWhileHolysOwnViewerIsProven` | `Open` after proof; still `Open` when the host re-confirms; `Restore` when the host stops confirming although a client is counted and the process runs; a refresh alone proves nothing; a count of zero ends the proof without a question |
| `anAttachmentThatNeverConnectsEndsInsideItsBudget`, extended | A local failure survives a later client count and clears on the retry |
| The same three tests against the previous file (run `red-01-correction-on-077c0ee57`) | **3 failed**, 19 passed: `.open` where the failure belongs, twice, and no second question to the host |

Source pins, `HolyWorkspaceStore.swift`: sha256 `4cb4921b687760ac48093803a571ed2e1641767b4223ce6949fe427d5d8fe789` at `077c0ee57` (the file the review pinned), `42a086661d7943bb54eec3484e0bbb6d606dd1cc9ba9f736610b906a352ace4a` at `df61a8587`. The corrected method hashes to `926f9eb6636c6598a1f9e388d2460e0d82c034a4247c36245a368b1abd041270` under the probe's own extraction.

What the correction costs: a remote session Holy attached outside Hosts says `Restore` until it is opened once from Hosts, because nothing has yet asked the host about its viewer. The first click asks, opens it without starting anything, and the row says `Open` from then on. Each proven remote viewer costs one Host Link question per refresh of its host.

The row-status method is byte for byte the same at `333195644` (same method hash), and the probe exits 0 there too: `.dev/mn-bad108/evidence/reviewer-probe-on-333195644/probe.log`, file sha256 `b3ecd3954b8b56d0f93796c28dc220adfc295562fe587705226ba20740187b9c`.

### A second read, and what it changed

After the correction I had a fresh reader go through the restore path with no build and no tests, and checked each of its findings against the code before acting. It found no way to open the wrong session. It did find the cases below, all real, all fixed in `333195644`. Each test fails when its fix is reverted (run `red-02-eight-fixes-reverted`: the eight fixes marked * reverted in a scratch copy of the store, **8 failed**, 22 passed, file restored byte for byte).

| Finding | Fix | Test |
| --- | --- | --- |
| A restore that finished after Hosts was dismissed took the selected terminal away, up to a budget later. | The terminal comes forward only while Hosts is still open. The restore completes either way. * | `aRestoreThatFinishesAfterHostsWasClosedTakesNothingAway` |
| A new remote terminal queued behind background openings with no priority, and its wait in the queue was charged to the 30 s budget and reported as a started terminal that failed to connect. | Hosts restores take a user's turn in the pane queue. The queue wait and the attach each get one request's budget. A pane that has not had its turn says so. * | `aRestoreWaitingItsTurnSaysSoAndGoesAheadOfBackgroundOpenings` |
| A viewer question the host could not answer was read as "not attached", so `Open` on a working remote terminal could detach and restart it. | Unanswered is its own result: nothing is touched and the row says the host did not answer. * | `aViewerQuestionThatGoesUnansweredChangesNothing` |
| Reconnecting a session Holy had created reused its stored launch, which may create the session. One that ended between the check and the viewer would have been created anew and reported restored. | A reconnect from Hosts runs its viewer attach-only. The stored record is unchanged. * | `aReconnectFromHostsOnlyEverAttaches` |
| A row matching a record Holy was still creating could reach remote creation. | Refused, with its own reason. * | `aRecordStillBeingCreatedIsNotRestored` |
| On a session that already had a client, the count was above zero before Holy's viewer attached, so a local restore could succeed early. | A new local viewer is proven by one client more than the server counted before it started. A viewer one attempt could not prove is not proven by the same count on the next, and is replaced. * | `aLocalRestoreIsProvenByOneClientMoreThanBefore` |
| A remote session renamed on its host could be adopted a second time from a row drawn under the old name. | The roster record is found by incarnation first. * | `aRenamedRemoteSessionIsFoundByItsIncarnation` |
| A bulk restore on a connection that did not answer waited out a request's budget for every row. | The first unanswered row answers for the rest. Every row still gets its outcome. * | `aBulkRestoreStopsAskingAConnectionThatDoesNotAnswer` |
| A session object replaced by another path during a question read as "closed before it connected". | The record is found again by id, and a proof about a replaced viewer is looked for again. | covered by the suite; no test of its own |
| A refusal could show an older note left on the row. | Only a reason this attempt produced is shown. | no test of its own |
| A census row that was never inspected handed its older census facts to the next census. The census and the inspector also disagreed on one flag, republishing some remote rows twice per refresh. | Only inspected details are handed on, and the row keeps the inspector's flag. | `aNewCensusKeepsKnownDetailsForTheSameSession`, extended |
| An update that changed nothing added an empty entry for a connection nobody refreshed. | Compared with what a reader would see. | `anUpdateThatChangesNothingAddsNoConnection` |
| Switching hosts cleared the selection, including the failures a running bulk restore leaves selected. | Each connection keeps its own selection. | sheet test, extended |
| Roster metadata was applied from census rows whose inspection had failed (older than this work). A census reports the directory a session was created in. | Roster metadata follows inspected rows only. | no test of its own |

Tests it showed to be unable to fail were replaced or removed: a counter of a `static let` initializer, a search assertion with an empty search, and two "nothing in flight" checks after tests that start nothing.

Left as it is, on purpose: a list that starts empty is ordered by what the census knows and holds that order while details arrive. The reader proposed sorting once more when the first details land. That moves rows under a user who is already reading, which the work order rules out; the order is refreshed when Hosts is opened, on Refresh, and on a host switch.

Not addressed: the reader could not rule out a Host Link call that never returns, which would leave a row on Connecting. The waits here are bounded between calls, not inside one.

### What the user gets

- One list per connection, with search and host choice always in reach, and one primary action per row.
- `Restore`, then `Connecting…`, then `Open`, or the reason and `Retry`, on the row it concerns. A single restore brings the terminal forward and closes Hosts only after the connection is proven. A failure leaves Hosts open.
- `Restore Selected` keeps Hosts open, counts progress, lists an outcome for every session under Results, and leaves the failures selected.
- A refresh updates rows where they stand. Host, search, selection and scroll position are the user's.
- Freshness and failure in one line of fixed height, technical detail behind Details. SSH editing and bridge setup behind Host Settings. Kill behind a secondary button and the context menu, with the same confirmation as before.

### Measured causes

| # | Cause from the investigation | Disposition |
| --- | --- | --- |
| 1 | The 15 s timer runs the full census and one inspection per session, publishing the whole inventory after each result. | **Cost removed, fan-out kept.** An unchanged refresh now publishes no rows and nothing through the workspace store (was 131 store publications at 60 sessions, 411 at 200). Detail results repaint at most once per 250 ms and every tmux server's last result is always delivered. The timer still starts one inspection process per session: its job is the live pane path for the roster name, and today only the per-session inspector reports that (the one-query identity census prefers `@holy_working_directory`). A single cheap query needs new tmux command text, which this lane could not verify without contacting a tmux server. |
| 2 | A new census replaces rows and drops what inspection had found. | **Fixed.** A census row keeps the last inspection's details for the same session until this refresh inspects it: same row, host, exact remote incarnation and session name, and creation registers that agree. A recorded runtime that differs blocks it. Nothing crosses to another incarnation. |
| 3 | Every publication sorted by display title, and the comparator asked the system for this Mac's name and copied the environment. | **Fixed.** Publications are ordered by identity and the list owns where a row stands. Remaining sorts derive each key once. The Mac's names are read once per launch. |
| 4 | The sheet observed the whole workspace store, built every row eagerly, regrouped on each pass, and inserted a banner above the rows. | **Fixed.** Hosts state lives in `HolyHostsPresentation`, observed by the sheet alone. The list is lazy, rows are one fixed height and compare equal when nothing they draw changed, and status has its own fixed line. |
| 5 | Attach on a session Holy already held only selected its row. No health check, no repair, no result. | **Fixed.** One restore path, described below. The old attach functions are gone. |

Also fixed on the way: `HolyLocalMachineIdentity` ran `scutil` with `waitUntilExit()` inside a lazy static initializer. That spins the main run loop, a SwiftUI body re-entered the same static, and the process trapped in `dispatch_once`. It aborted the test host three times before I read the minidump. It now waits without servicing the run loop.

### The restore path

1. Ask the server about the exact target before anything starts: one identity census of its socket for a local row, Host Link's census held to the row's incarnation for a remote one. Ended, replaced or unreachable ends here with the reason.
2. Classify. A roster record bound to another incarnation is refused, never retargeted. A healthy viewer is opened. A record whose viewer is gone is reconnected through the existing `repairAttachment`. An archived record is re-adopted with its notes, pins, title and identity. Anything else is attached, never created.
3. Wait, inside the 30 s budget of one Hosts request, for proof: a local viewer by its running process together with the server counting a client (the converge rule), a remote viewer by Host Link's answer for that exact viewer. If the session ended or changed hands meanwhile, the terminal this restore opened goes back to history.

At most one attempt runs per row. A repeat joins it.

### Acceptance cases

All through the production store, supervisor, session and sheet, with fixture dependencies at the outside edge only.

| Case | Evidence (executed) |
| --- | --- |
| Existing healthy session | `openBringsTheExistingHealthyTerminalForwardAndStartsNothing`: same record, same viewer, one launch, Hosts closes. |
| Existing session with an exited viewer | `restoreReconnectsAnExitedViewerThroughTheRealRepairPath`: selection alone leaves it exited; Restore shows Connecting, replaces the viewer through `repairAttachment`, keeps the record and its note. |
| Archived and newly discovered | `anArchivedSessionIsReadoptedWithItsIdentityAndSavedMetadata`, `aNewlyDiscoveredSessionIsAttachedByItsExactIdentity`. |
| Identity changes while pending | `aRemoteRowWhoseNameWasReusedIsRefusedBeforeAnythingStarts`, `aRosterRecordBoundToAnotherIncarnationIsNeverRetargeted`, `aSessionReplacedWhileItsViewerStartsIsNotLeftOpen`, `localRegistersThatDisagreeProveAReplacement`, `aRemoteCensusIsHeldToTheRowsExactIncarnation`, `aRenamedRemoteSessionIsFoundByItsIncarnation`, `aReconnectFromHostsOnlyEverAttaches`, `aRecordStillBeingCreatedIsNotRestored`. |
| Slow, failed or refused | `aSlowAttachmentShowsConnectingAndNeverSucceedsEarly`, `anAttachmentThatNeverConnectsEndsInsideItsBudget`, `aRefusedAttachmentStartsNothingAndCanBeRetried`, `aSessionThatEndedIsReportedAndNothingIsCreated`, `theReasonAViewerExitedIsItsOwnLastLineNotTheTerminalsNotice`, `aRemoteRestoreThatIsNeverConfirmedKeepsItsFailureWhileAnotherClientIsAttached`, `aRestoreWaitingItsTurnSaysSoAndGoesAheadOfBackgroundOpenings`, `aViewerQuestionThatGoesUnansweredChangesNothing`, `aLocalRestoreIsProvenByOneClientMoreThanBefore`. |
| Repeated clicks and bulk partial failure | `repeatedRequestsForOneSessionShareOneAttempt`, `aBulkRestoreReportsEverySessionAndKeepsFailuresSelected`, `aBulkRestoreStopsAskingAConnectionThatDoesNotAnswer`, `aSingleFailureLeavesHostsOpenAndOnlyTheNewestSuccessComesForward`, `aRestoreThatFinishesAfterHostsWasClosedTakesNothingAway`, and by real clicks `clickingRestoreRunsTheRealRestoreAndOpensTheTerminal`, `aBulkRestoreShowsItsProgressAndEveryOutcome`. |
| Unchanged refresh, census and enrichment | `anUnchangedFleetRefreshesWithoutRepaintingRowsOrTheWorkspace`, `aNewCensusKeepsKnownDetailsForTheSameSession`, `aDifferentIncarnationNeverInheritsDetails`, `aMomentOfObservationIsNotAChangeToTheList`, and in the sheet `scrollPositionSelectionAndRowsHoldThroughRefreshAndEnrichment`: three refreshes of 120 sessions leave offset, height and selection unchanged and the list identical pixel for pixel. |
| Real updates, removals, failed scopes | `realChangesArriveAbsenceIsAuthoritativeAndAFailedServerStaysLabeled`, `aFailedServerKeepsItsRowsWithTheirDetails`, `detailResultsRepaintOnACadenceAndTheLastOfEveryServerIsDelivered`, `aFailedServerStillDeliversItsLastStateUnderTheCadence`, `aRowThatLeavesTheListTakesItsFailureWithIt`. |
| Open, close, search, host switch during refresh | `openingClosingSearchingAndSwitchingHostsDuringARefreshLeaveNothingBehind`, `aRefreshLeavesNothingBehindWhenHostsClosesAndASecondRequestIsNotASecondRefresh`. |
| Remote decisions | `aRemoteRestoreIsProvenByItsExactViewer`, `anotherMachinesClientNeverStandsInForHolysOwnRemoteViewer`, `aRemoteRowSaysOpenOnlyWhileHolysOwnViewerIsProven`: a client another machine holds on the same session makes neither the action nor the label treat Holy's terminal as open. |

### Executed, not merely compiled

Machine: Mac Studio, Apple M3 Ultra (20 performance and 8 efficiency cores), 256 GB, macOS 26.6.1 (25G76), Xcode 26.4.1 (17E202), Debug configuration, display at 60 Hz. Other agents kept the load average between 11 and 15 throughout, on both sides of every comparison.

Every run used the same command through `.dev/mn-bad108/run-tests.zsh`:

```
cd <tree>/macos && nice -n 10 xcodebuild test -scheme Ghostty -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath <.dev/mn-bad108/dd-…> \
  -parallel-testing-enabled NO -skip-testing:GhosttyUITests \
  -only-testing:GhosttyTests/<Suite> … -resultBundlePath <.dev/mn-bad108/results/<run>.xcresult> \
  CODE_SIGNING_ALLOWED=NO
```

| Run | Tree | Suites | Result |
| --- | --- | --- | --- |
| `run-25-333195644` | `333195644` | `HolyHostsDiscoveryTests`, `HolyHostsPresentationTests`, `HolyHostsRestoreTests`, `HolyHostsSheetTests` | **64 of 64 passed**, 0 failed, 0 skipped |
| `run-26-profile-333195644` | `333195644` | `HolyHostsProfileTests` (a measurement over four fixtures, not a gate) | completed, with the machine at load 41 to 51 |
| `red-02-eight-fixes-reverted` | `333195644` tests, eight fixes reverted in the store | `HolyHostsRestoreTests` | 22 passed, **8 failed** as intended |
| `run-21-df61a8587` | `df61a8587` | the same four suites | 55 of 55 passed |
| `run-22-profile-df61a8587` | `df61a8587` | `HolyHostsProfileTests` | completed, load 30 to 38 |
| `red-01-correction-on-077c0ee57` | `df61a8587` tests, `077c0ee57` store file | `HolyHostsRestoreTests` | 19 passed, **3 failed** as intended |
| `run-18-rebased` | `077c0ee57` | the same four suites | 53 of 53 passed |
| `run-19-profile-rebased` | `077c0ee57` | `HolyHostsProfileTests` | completed, load 12 to 15 |
| `base-01-probe` | `32ef4351f`, unmodified | three probes of the required behavior, written against the old API | **3 of 3 failed**, as the investigation predicted |
| `base-02-profile` | `32ef4351f`, unmodified | the same profile file, byte for byte (sha256 `043b8948b137…`) | completed |

Compiled only: the whole `GhosttyTests` target builds on `333195644`, including the `mn-81584f` suites. I executed none of the other suites. `HolyRosterInstantKillTests` and `HolyWorkspaceClearLifecycleTests` build a real workspace window (the second orders it front), and the first runs the production tmux command against a fixture socket name, so neither is provably inert under this boundary.

Results, logs and reports stay in `.dev/mn-bad108/` (`results/`, `logs/`, `evidence/`).

### The unmodified build fails the same checks

- `aNewCensusKeepsKnownDetailsForTheSameSession`: the census returned the row with no runtime, title or git summary.
- Unchanged refresh of 60 sessions: 63 list publications, 131 workspace-store changes, 60 rows downgraded.
- Attach on a record with no running viewer: the row was selected, the same object stayed, no viewer started and no issue was recorded.

### Profile, same view before and after

The production `HolyRemoteHostsSheet` in an invisible off-screen window, scrolled one step per display frame while the store refreshes from a fixture. One socket of 60 or 200 sessions, local-shaped rows and rows shaped like another host's (host label, git summary and a task on each). The remote-shaped rows travel the local discovery path: Host Link was not exercised. Each inspection answers after 10 ms where a real one takes far longer, so the timeline is compressed and the main-thread work per refresh is what compares. "Late" counts probes of the main queue, two per frame, that ran more than one frame (16.7 ms) behind.

| One unchanged refresh while scrolling | Before `32ef4351f` (load 11 to 14) | After `333195644` (load 41 to 51) |
| --- | --- | --- |
| 60 sessions: wall | 17.4 s | 0.28 s |
| 60 sessions: main-thread CPU | 13,821 ms | 126 ms |
| 60 sessions: late probes | 1,875 of 1,911 | 1 of 30 |
| 60 sessions: delay p50 / p95 / max | 176 / 354 / 429 ms | 0 / 14 / 17 ms |
| 60 sessions: scroll steps delivered | 73 of 1,043 | 16 of 16 |
| 60 sessions: worst scroll gap | 435 ms | 28 ms |
| 200 sessions: wall | 134.4 s | 0.56 s |
| 200 sessions: main-thread CPU | 107,204 ms | 221 ms |
| 200 sessions: late probes | 14,719 of 14,750 | 1 of 62 |
| 200 sessions: delay p50 / p95 / max | 391 / 876 / 1,225 ms | 0 / 10 / 24 ms |
| 200 sessions: scroll steps delivered | 218 of 8,065 | 31 of 33 |
| 200 sessions: worst scroll gap | 1,230 ms | 40 ms |
| Workspace-store publications per refresh | 131 and 411 | 0 and 0 |
| Hosts-model publications per refresh | not applicable | 7 and 9, none of them rows |

The "after" column was measured while other agents held the machine at three to four times the load of the "before" run, which only counts against it. The two earlier revisions gave the same figures: `077c0ee57` at load 12 to 15 (0.27 s and 116 ms at 60 sessions, 0.56 s and 215 ms at 200) and `df61a8587` at load 30 to 38 (0.28 s and 131 ms, 0.57 s and 217 ms).

Remote-shaped rows gave the same picture on both sides. A burst of three refreshes, a refresh during a search and a refresh with one row in ten changed are in `.dev/mn-bad108/evidence/profile-before-after.md`, with the raw reports of all three runs beside it.

What remains after the change, stated as measured:

- **Idle scrolling.** Before and after deliver every step. The worst gap after is 16.7 to 17.2 ms against 16.7 ms before, and main-queue delay p95 is 10.6 to 11.7 ms against 4.4 to 8.5 ms. The lazy list builds a row when it first scrolls into view; the old sheet had built every row up front.
- **Once per refresh** the worst scroll gap is 28 to 40 ms, two to three frames. I did not attribute it.
- **A search edit during a refresh** costs up to 40 ms of main-queue delay at 200 sessions (11 to 14 of 179 probes late), against 44,753 of 44,813 before.
- **Row cost.** SwiftUI's `Menu` put an AppKit pop-up button in every row. A probe that scrolls a fresh 200-row list measured 2.1 to 2.4 ms of main-thread time per row built with it and 1.3 to 1.5 ms with the plain button and popover that replaced it, and scrolling rows that already exist fell from about 290 ms to about 235 ms per pass. The probe is kept in `.dev/mn-bad108/experiment/`, not in the tree.

Visuals from fixtures only, synthetic names: `.dev/mn-bad108/evidence/visuals/hosts-normal-list.png`, `hosts-row-states.png` (Open, Connecting, Retry with its reason, Restore), `hosts-bulk-outcome.png`.

### Boundary kept, and one incident

No tmux server, SSH host, board, session, terminal or installed app was contacted, started, stopped or sent input. Nothing was installed, launched or quit. Each run recorded the tmux socket directory before and after (no socket file ever appeared) and the test host's descendants (`login` and `sleep`, the inert fixture viewer; `ld` belongs to the build).

**Incident, self-reported.** The test host is the debug build, bundle `org.holyghostty.app.debug`, and its database is its own file, never the installed app's (the path derives from the bundle id; asserted in every run). I had treated that as sufficient. It was not:

- A sheet test completes a scripted remote refresh. The store then saves the host list, and that save is `DELETE FROM remote_hosts` followed by an insert. Runs 09, 10, 11, 13 and 14 (12:30 to 13:39; run 02 at 12:15 is uncertain) replaced the **debug** database's `remote_hosts` table with one fixture row, `40E53955-BFE7-4F37-A27F-562488569D9E`, "Fixture Studio", whose address Host Link refuses.
- Every fixture supervisor that held a session also ran the app's alert sweep on that database (the table is empty, so no row changed) and asked macOS for notification permission for the debug bundle (refused each time).

What the table held before is not known. The evidence says empty: every app path that saves a host also writes a host-derived launch profile, and the debug database has only "Local Mac", last updated 2026-09-08, and no SSH session. The exact earlier file is in the local Time Machine snapshot `com.apple.TimeMachine.2026-11-06-121114.local`, which lasts about a day. Every other table is unchanged: read with `mode=ro&immutable=1`, the newest session, event and git rows are from 2026-09-27.

Fixed in `077c0ee57`: `HolyWorkspaceStore.Repositories` and `HolySessionEnvironment.alertHistory`, both defaulting to production behavior, replaced by fixtures. The runner now compares name, size and modification time of every file in the debug container around a run. From run 15 on, including every run in the table above and both runs with fixes reverted, all nine files are identical. Since `333195644` a fixture supervisor asks macOS for nothing either (no permission request in run 25), and a fixture that scripts no remote reconnection declines it instead of reaching Host Link.

I have not written to that database to clean up. The row is inert; removing it is Erik's decision. Full account: `.dev/mn-bad108/INCIDENT-debug-database-2026-11-06.md`, sent to the reviewer as Coord drop `drp-56c7bc3a79f4`. The reviewer's own record is `hosts-feedback/test-isolation.md`; it asks for no cleanup or restoration.

### Not verified here

- **Anything live.** No real restore, attach, detach, tmux server or SSH host. Every restore case above is a fixture.
- **The remote reconnection leaf.** The decision to reconnect a remote terminal is tested up to an injected boundary. `repairAttachment`'s remote branch and Host Link itself did not run. The remote census reading is tested on census data built in the test.
- **Local identity.** Local tmux discovery reports no incarnation, so a local row is held to its name and its creation registers. A name reused by a session with identical registers is not detectable without new tmux command text.
- **Local attachment.** A local tmux server reports clients as a count. A viewer this restore starts is proven by one client more than before. A viewer that was already running, that Hosts did not start, on a session with at least one client is taken as attached, the converge rule: the count cannot say whose client it is.
- **Remote viewer questions.** The label's proof and its re-check after a refresh are tested against a scripted Host Link answer. The real `viewerInspect` call did not run.
- **Rendered text.** SwiftUI exposes no accessibility tree off screen, so the sheet tests read state from pixels, AppKit views and row geometry, and drive it with real mouse events.
- **Release build and other displays.** Measured in Debug, on one 60 Hz display, on macOS 26.6.1.

### Remaining gates

- Independent re-review of this item at `333195644`.
- Installed acceptance on Studio (local) and from the MacBook (remote), including a real restore and a real bulk restore, under Erik's separate authorization: `mn-b6f422`, then Host Link P7 `mn-5eb745` and release `mn-3bb820`.
- Coordination with `mn-78b91f`: this change keeps `HolyHostsDiscoveryProgress` and adds `detailCount` and `inspectedDetailCount`; its status model can replace `HolyHostsActivity.statusLine` when it lands.
- Open, for a lane allowed to run tmux: a census that reports the live pane path, so the 15 s refresh needs no per-session process, and a local incarnation identity.
