---
workflow: 2
manna: mn-08f9f5
track: mn-5db142
source: Coordinator review 2026-11-06; late secondary review of mn-bad108 after df61a8587 source acceptance
base_commit: 44ecff52a5b38c80955cfa53d7bae9e714a2469c
scope: '[P1][HOSTS] Finish late-review restore corrections and independent acceptance'
inputs:
- Coordinator review 2026-11-06; late secondary review of mn-bad108 after df61a8587 source acceptance
binding: sha256:a447756a5815de4ffb77e5c2392211dcbd44e900b6212548c4a3f5d3f97bea28
---

# Handoff: [P1][HOSTS] Finish late-review restore corrections and independent acceptance

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-08f9f5
```

## Scope

[P1][HOSTS] Finish late-review restore corrections and independent acceptance

## Inputs

- Coordinator review 2026-11-06; late secondary review of mn-bad108 after df61a8587 source acceptance

## Work order

Follow-up to mn-bad108, which the reviewer closed on df61a8587 before seeing the worker's later secondary review. The existing Hosts worker is already correcting these findings; do not launch another worker. Complete and independently review the pending restore corrections: dismissal must preserve user focus; uncertain viewer evidence must not cause reconnect; Hosts reconnects must attach only; queued viewers need truthful timing and user priority; preserve exact identity through concurrent replacement or rename; preserve selection, metadata and proof freshness; and disposition the secondary review's remaining findings without inventing unmeasured guarantees. Update the stale source-ownership regression to cover the production environment seam without weakening remote deferral. Isolated fixtures only. No live restoration, bulk restoration, attach/detach, input, tmux server/session changes or kills, SSH changes, installation, app launch/restart, wake test, push or PR. Return SUBMITTED with exact committed test evidence and sealed receipts; independent reviewer closes. Existing live field gates remain separate.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-08f9f5`.
4. Commit owned changes with `Manna: mn-08f9f5`, reseal, and return SUBMITTED. Do not self-close. The independent reviewer records source acceptance; installed acceptance remains separate.

## Continuation and evidence

This is the same Hosts workstream, assigned to the existing worker `session-9cfc7f44a85d`. It is not a new worker launch or a request to discard or redo the pending correction. The reviewer closed `mn-bad108` at 20:10:58Z before observing the worker's ongoing secondary-review corrections. That board history remains intact; this item carries the pending work and acceptance.

Read the worker's secondary review and `.dev/combined-hosts-indicators-build-20261106/hosts-feedback/late-review.md`. Preserve the initial correction `df61a8587`, the indicator correction `44ecff52a`, and foreign edits. Current pending changes are in `.dev/mn-bad108/lane`; reconcile with current main before final verification. Include the stale assertion report from Coord `drp-189c2f832d8a`: `macos/Tests/HostLink/test_source_ownership.py` pins the old direct surface-configuration call. Update it to verify the injected production boundary and the same deferral invariant, not simply delete the check.

The source-order preference is stable rows. Do not add a new first-fill sort that moves an existing selection merely to satisfy a reader's preference. Disposition that observation against the approved stability requirement. A restore finishing after Hosts closes must preserve the user's chosen session and focus.

Report each secondary finding as fixed, already fixed, retained limitation, or not reproduced, with the reason and evidence. Keep isolated execution, compilation and live acceptance distinct. Preserve the Debug database incident report and do not attempt data recovery or cleanup. Do not run a real tmux or SSH fixture. No new dependencies, new dashboard, restoration soak or new lead/team implementation.

## Return: SUBMITTED for independent review (claim-holder session-9cfc7f44a85d, 2026-11-06)

**Not self-closed.** The item stays `in_progress` under my claim until the reviewer rules. Installed acceptance was not performed and stays with the field gates.

Source on `main`, not pushed, no PR:

- `333195644a81e6e91c9d926070d935946892b493`, the late-review corrections. It carries the trailer `Manna: mn-bad108` because it was committed before this item existed and before I knew `mn-bad108` had been closed.
- `062c252d0`, the source-ownership pin, trailer `Manna: mn-08f9f5`.
- `5139bc5b2c29165505ed9198cd9924ba734a647c`, the last two points of the secondary review: a pane already queued is moved ahead, and the remote proof is held to the row's incarnation.
- `fed2f088ad4846b87133e687feb3f6ba43ce86a1`, the viewer-turnover correction from the independent executed finding (`drp-005a6c7d2151` r2, `viewer-turnover-review.md`), with its three race regressions. **This is the revision to review**, and the one the final receipts ran on. It is separate from the queue-priority correction in `5139bc5b2`.

They sit on `0c38ef2b3` and `44ecff52a` from the indicator lane, which touch none of these files. This return was first sealed at `e292e0a1d`, resealed for `5139bc5b2` at `d3e8bd7d4`, and is resealed here for `fed2f088a`. The `5139bc5b2` return said L5 was fixed with no test; the reviewer's probe showed it was not fixed where it mattered. That statement is corrected below.

One correction to my own record: I resealed and committed the `mn-bad108` work order at 14:22 (`4912f274a`) without noticing the item had been closed at 20:10:58Z. That changed a closed item's seal. Its work order is now restored byte for byte to the accepted `d9834905a` text and its seal is again `sha256:e2ff829037965d837eb65d0f026b1457f93b64d14677e8c7a494f00022ce0570`. The later material lives here instead.

### Secondary review: every finding

The reader inspected `077c0ee57`, read-only. I checked each finding against the code before acting. "Reverted" means the fix was undone in a scratch copy of the store for run `red-02-eight-fixes-reverted`, where exactly those eight tests failed (22 passed, 8 failed) and the file was then restored byte for byte.

| # | Finding | Disposition | Evidence |
| --- | --- | --- | --- |
| M1 | A restore finishing after Hosts was dismissed pulled the selected terminal away. | **Fixed.** The terminal comes forward only while Hosts is still open; the restore completes either way. | `aRestoreThatFinishesAfterHostsWasClosedTakesNothingAway`, reverted |
| M2 | A queued remote pane had no user priority and its queue wait was charged to the attach budget, reported as a started terminal that failed. | **Fixed.** Hosts adoptions take a user's turn in the pane queue, and a pane Holy had already queued in the background is given one when the user restores it (`5139bc5b2`). Queue wait and attach each get one request's budget, the attach's from the moment its process starts. A pane that has not had its turn says so (`stillQueued`). | `aRestoreWaitingItsTurnSaysSoAndGoesAheadOfBackgroundOpenings`, reverted; `aPaneAlreadyQueuedTakesAUsersTurnWhenRestored`, reverted on its own in run `red-03-promotion-reverted` (1 failed, 30 passed) |
| M3 | A list that starts empty is ordered by census facts and not re-ordered when details land. | **Retained, by the work order.** Rows hold their place through initial discovery. The order is refreshed when Hosts opens, on Refresh and on a host switch. No first-fill sort was added. | `aRowKeepsItsPlaceWhileItsDetailsArrive` |
| M4 | A thrown viewer check was read as "not attached", so `Open` on a working remote terminal could detach and restart it. | **Fixed.** Unanswered is its own result: nothing is touched, the row says the host did not answer. | `aViewerQuestionThatGoesUnansweredChangesNothing`, reverted |
| L5 | An object-identity check after an await read a session replaced by another path as closed or exited. | **Corrected at `fed2f088a`, after an executed finding.** My `5139bc5b2` return called this fixed with no test. That was true only of the confirmation loop, which finds the record again by id and keeps polling when the viewer has changed. The decision in `performHostsRestore` still acted on the answer about the old viewer: an attached replacement inherited the old viewer's proof and was reported Open unasked, and a disconnected old answer reconnected the replacement unasked. The reviewer's `viewer-turnover.py` failed both replacement cases at `5139bc5b2`. Now the record is found again after the await; a changed viewer is asked about once, in its own right; a record that changes again during that question is refused with its own reason and left as it is. | `aViewerReplacedDuringItsQuestionIsAskedAboutBeforeAnyDecision` (old answer attached, and prepared), `aReplacementFoundDisconnectedIsReconnectedAfterItsOwnQuestion`, `aTerminalReplacedTwiceDuringItsQuestionsIsLeftAlone`; all three reverted in `red-05-turnover-reverted` |
| L6 | `.opened` recorded no proof. | **Already fixed** in `df61a8587`. | `aRemoteRestoreThatIsNeverConfirmedKeepsItsFailureWhileAnotherClientIsAttached` |
| L7 | A reconnect of a session Holy created reused a launch that may create the session. | **Fixed.** A reconnect from Hosts runs its viewer attach-only; the stored record is unchanged. | `aReconnectFromHostsOnlyEverAttaches`, reverted |
| L8 | A refusal could show an older note left on the row. | **Fixed.** Only a reason this attempt produced is shown. | no test of its own |
| L9 | `updateActivity` added an empty entry for a connection nobody refreshed. | **Fixed.** | `anUpdateThatChangesNothingAddsNoConnection` |
| L10 | A census row that was never inspected handed its older census facts on. | **Fixed.** Only inspected details are handed on (`remembersInspection`). | `aNewCensusKeepsKnownDetailsForTheSameSession`, extended |
| L11 | Census and inspector decide `hasHolySessionOptions` differently, republishing some remote rows twice per refresh. | **Fixed.** The remembered row keeps the inspector's value. | no test of its own |
| L12 | Roster metadata applied from census rows whose inspection failed (older than this work). | **Fixed.** Roster metadata follows inspected rows only. | no test of its own |
| L13 | Switching hosts cleared the selection, including a running bulk restore's failures. | **Fixed.** Each connection keeps its own selection. | `openingClosingSearchingAndSwitchingHostsDuringARefreshLeaveNothingBehind`, extended |
| L14 | A proof could be written for a row that had left the list. | **Fixed.** Same guard as the failure path. | no test of its own |
| L15 | A row matching a record Holy was still creating could reach remote creation, and the confirmation proved the record's identity rather than the row's. | **Fixed.** Refused with its own reason. The remote proof is asked only for the incarnation the row carries (`5139bc5b2`). | `aRecordStillBeingCreatedIsNotRestored`, reverted; the identity check has no test of its own |
| L16 | A remote session renamed on its host could be adopted twice from a stale row. | **Fixed.** The roster record is found by incarnation first. | `aRenamedRemoteSessionIsFoundByItsIncarnation`, reverted |
| L17 | Boundedness depends on each Host Link call returning. | **Retained limitation.** The waits are bounded between calls, not inside one. I did not trace Host Link far enough to claim more. | none |
| L18 | A bulk restore on an unreachable host spent a request's budget on every row. | **Fixed.** The first unanswered row answers for the rest; every row still gets an outcome. | `aBulkRestoreStopsAskingAConnectionThatDoesNotAnswer`, reverted |
| Note | With another client already attached, a local count above zero proved nothing about Holy's viewer. | **Fixed.** A viewer this restore starts is proven by one client more than before; one an attempt could not prove is not proven by the same count on the next. | `aLocalRestoreIsProvenByOneClientMoreThanBefore`, reverted |

Tests the reader called unable to fail:

| Test or line | Disposition |
| --- | --- |
| Counter of a `static let` initializer | **Replaced** by `aPublicationIsOrderedByIdentityWhateverItsTitlesSay`; the counter is gone from the source. |
| Search assertion with an empty search across a host switch | **Fixed.** It now searches `codex`, 20 of 40 local rows, and checks the search survives the switch. |
| "A freed hosting view proves no Task leaked" | **Reworded.** It shows no refresh still holds the view, which is all it proves. |
| Two "nothing in flight" checks after tests that start nothing | **Removed.** |
| Unchanged-refresh test held only with a closed sheet | **Tightened.** Hosts is on screen during the measured refreshes. The roster is still empty there. |
| Socket listing detects a new tmux server, not contact with an existing one | **Retained limitation, stated.** The evidence of no contact is the launch log and the inert viewer commands. |
| Fixture stores asked macOS for notification permission | **Fixed.** Run 25 has no such request. |
| Profile suite keeps production dependencies | **Retained.** The file must compile on the unmodified tree to be the same file on both sides; it creates no host and no session, and its runs leave the debug container untouched. |
| Pixel comparison could flake with overlay scrollers | **Not reproduced** in any run from 11 to 25. |
| Not covered: a session object replaced during verification | **Covered at `fed2f088a`.** The fixture's `whileAnsweringViewer` runs a main-actor action before each answer about a viewer, so a test replaces the roster object inside the question, deterministically, with the record's own launch spec and a viewer admitted by the fixture's pane queue. |

### Viewer turnover: the executed finding

The reviewer extracted `performHostsRestore` from `5139bc5b2`, compiled it against inert stubs, and replaced the roster object inside the evidence call. Both replacement cases reconnected a viewer nobody had asked about (`viewer-turnover-5139.log`, receipt `viewer-turnover-1793997453981210000`). My 65 tests passed on that revision because none of them changed the roster between the question and the decision.

`fed2f088a` changes the existing-record branch only. After the evidence await the record is found again by id. If its viewer is the one that was asked about, the answer stands. If not, the replacement is asked about once, in its own right; if the record has changed again by then, the restore is refused with its own reason ("The terminal was replaced while the host was asked about it, twice. Retry.") and nothing is touched. Only an answer about the current viewer decides: attached opens it and records the proof for that viewer, so the row says Open; not attached runs the ordinary reconnection for that viewer. The unanswered case is unchanged. The probe's anchors and stubs needed no change: the method still begins at `private func performHostsRestore(` and ends at the roster-record comment, and it uses no new case or dependency.

Three regressions, all in `HolyHostsRestoreTests`, each a real store with the fixture's inert dependencies:

| Test | Old answer | Replacement | Expected, and checked |
| --- | --- | --- | --- |
| `aViewerReplacedDuringItsQuestionIsAskedAboutBeforeAnyDecision`, two cases | attached; prepared | attached | questions `[old, new]`, `.opened`, no reconnect, row `.open` |
| `aReplacementFoundDisconnectedIsReconnectedAfterItsOwnQuestion` | prepared | prepared, then attached after the reconnect | questions `[old, new, new]`, exactly one reconnect, of the new viewer, recorded as already asked about at that moment; `.restored` |
| `aTerminalReplacedTwiceDuringItsQuestionsIsLeftAlone` | prepared | replaced again during its own question | `.failed(.hostUnavailable)`, no reconnect, the third viewer untouched |

Mutation, honestly: the first reverted run (`red-04-turnover-reverted`, the `5139bc5b2` store with the new tests) failed only two of the three. The disconnected-replacement test checked which viewer was reconnected and not whether it had been asked about first, and the old code reconnects the same viewer, only unasked. The reconnect stand-in now records whether the host had been asked about that viewer at the moment of the reconnect ("asked first" / "never asked"); `red-05-turnover-reverted` fails all three, the disconnected one with "never asked", the reviewer's finding in the fixture's own words.

### The source-ownership pin

`macos/Tests/HostLink/test_source_ownership.py` is a static test: it imports only `pathlib` and `unittest` and reads source files. It asserted the literal call to `HolyTmuxCommandBuilder.surfaceConfiguration` inside `HolySession`, which `077c0ee57` moved behind `HolySessionEnvironment`. The invariant it guards was intact: a deferred or queued session is built with no surface configuration.

The old expectation named a call site; the contract is the conditional in front of it. `062c252d0` pins the contract where it now lives: the conditional `shouldDefer || queuePane ? nil :` in front of the environment's configuration, a queued pane rendering its command only inside its opening permit, the environment's production value as the one place the builder is asked, and production as the default for every session and supervisor.

- Before, on `333195644`: `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p test_source_ownership.py` ran 9 tests, **1 failed**.
- After, on `062c252d0`, again on `5139bc5b2`, and again on `fed2f088a`: 9 tests, **OK**.
- In scratch copies of the tree, never the lane itself, the updated test **fails** when the conditional is removed, when production stops asking the builder, and when production stops being the default.

I ran only that file. The other Host Link Python suites start and stop tmux servers and were not run.

### Executed, not merely compiled

Same machine and command as the `mn-bad108` return: Mac Studio M3 Ultra, 256 GB, macOS 26.6.1 (25G76), Xcode 26.4.1 (17E202), Debug, 60 Hz, through `.dev/mn-bad108/run-tests.zsh`.

| Run | Tree | What | Result |
| --- | --- | --- | --- |
| `run-31-viewer-turnover` | `fed2f088a` (the working tree whose bytes were committed; store sha256 `4036385f7ad50ab4…`) | `HolyHostsDiscoveryTests`, `HolyHostsPresentationTests`, `HolyHostsRestoreTests`, `HolyHostsSheetTests` | **68 of 68 passed**, 76 runs, 0 failed, 0 skipped; both cases of the parameterized turnover test ran |
| `red-05-turnover-reverted` | `fed2f088a` tests, the `5139bc5b2` store | `HolyHostsRestoreTests` | 31 passed, **3 failed** as intended |
| `red-04-turnover-reverted` | the same, before the disconnected test was tightened | `HolyHostsRestoreTests` | 32 passed, 2 failed: the weak test, since corrected |
| `run-30-viewer-turnover` | the fix and the tests before that tightening | the same four suites | 68 of 68 passed |
| static pin | `fed2f088a` | `test_source_ownership.py` | 9 of 9 passed |
| reviewer's `viewer-turnover.py`, unmodified | `HOLY_HOSTS_REVIEW_REVISION=fed2f088a`; method sha256 `c43ad52d479a1746…` | stable connected, stable disconnected, replaced connected, replaced disconnected | exit 0, **4 of 4**; receipt `hosts-feedback/viewer-turnover-1794005621191958000/receipt.json` |
| reviewer's `probe.py`, unmodified | `fed2f088a` store file, sha256 `4036385f7ad50ab4…`; row-status method sha256 unchanged `926f9eb6636c6598…` | the four row-label cases | exit 0, 4 of 4; `.dev/mn-bad108/evidence/reviewer-probe-on-fed2f088a/probe.log` |
| `run-28-5139bc5b2` | `5139bc5b2` | `HolyHostsDiscoveryTests`, `HolyHostsPresentationTests`, `HolyHostsRestoreTests`, `HolyHostsSheetTests` | **65 of 65 passed**, 0 failed, 0 skipped |
| `run-29-profile-5139bc5b2` | `5139bc5b2` | `HolyHostsProfileTests`, a measurement | completed, machine at load 11 to 13 |
| `red-03-promotion-reverted` | `5139bc5b2` tests, the promotion removed from the store | `HolyHostsRestoreTests` | 30 passed, **1 failed** as intended |
| static pin | `5139bc5b2` | `test_source_ownership.py` | 9 of 9 passed |
| reviewer's `probe.py`, unmodified | `5139bc5b2` store file, sha256 `70e7f9a82df03905…` | the four row-label cases | exit 0, 4 of 4 |
| `run-25-333195644` | `333195644` | the same four suites | 64 of 64 passed |
| `red-02-eight-fixes-reverted` | `333195644` tests, eight fixes reverted in the store | `HolyHostsRestoreTests` | 22 passed, **8 failed** as intended |

Around every run: no tmux socket file appeared, all nine files of the debug container kept their size and modification time, the test host's descendants were `login` and `sleep` (`ld` belongs to the build), and from run 25 no notification-permission request was made.

Profile on `5139bc5b2`, at the same machine load as the baseline run (11 to 13 against 11 to 14), one unchanged refresh while scrolling:

| | Before `32ef4351f` | After `5139bc5b2` |
| --- | --- | --- |
| 60 sessions: wall, main-thread CPU | 17.4 s, 13,821 ms | 0.26 s, 109 ms |
| 60 sessions: late probes, scroll steps | 1,875 of 1,911, 73 of 1,043 | 0 of 29, 15 of 15 |
| 200 sessions: wall, main-thread CPU | 134.4 s, 107,204 ms | 0.58 s, 217 ms |
| 200 sessions: late probes, scroll steps | 14,719 of 14,750, 218 of 8,065 | 2 of 64, 33 of 34 |
| Workspace-store publications | 131 and 411 | 0 and 0 |

Still measurable after: once per refresh the worst scroll gap is 29 to 43 ms, a search edit during a refresh at 200 sessions costs up to 41 ms of main-queue delay, and idle scrolling delivers every step with a p95 delay of 10 to 12 ms against 4 to 9 ms before. Tables for every revision: `.dev/mn-bad108/evidence/profile-before-after.md`.

Compiled only: the whole `GhosttyTests` target builds on `fed2f088a` (every `xcodebuild test` above compiles the whole target before `-only-testing` selects what runs). No other suite was executed.

### Passed on, not mine

An automated security review that ran in this session flagged `macos/Sources/HolyGhostty/AgentState/HolyAgentStateBridge.swift` line 684 (the indicator lane's `44ecff52a`): a tmux command string that embeds a wire value. I did not change that file and did not verify the finding. I sent it to that lane's worker and to the reviewer as Coord drop `drp-7f1428cd2f07`.

### Boundary

Isolated fixtures only. No live restoration, bulk restoration, attach or detach, session input, tmux server or session change, SSH change, install, app launch or restart, wake test, push or PR.

The debug-database incident is unchanged and its report stands: `.dev/mn-bad108/INCIDENT-debug-database-2026-11-06.md`. The debug build's `remote_hosts` table still holds my one fixture row. I have not cleaned or restored anything.

### Remaining

- Independent review of `333195644`, `062c252d0`, `5139bc5b2` and `fed2f088a`.
- Rebuild of the combined candidate from the accepted revision, by the coordinator.
- Installed acceptance under `mn-b6f422` and the existing release gates, on Erik's separate authorization.
- Open for a lane allowed to run tmux: a census that reports the live pane path, and a local incarnation identity.
