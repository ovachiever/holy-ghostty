---
workflow: 2
manna: mn-81584f
track: mn-5db142
source: Erik 2026-11-06 screenshots 08:58:39 and 09:00:02; independent indicator investigation
base_commit: 0baaf16febbd3d021b06625ccd39ace8c35d049d
scope: '[P1][STATE] Keep working indicators current and reserve question badges for real input requests'
inputs:
- Erik 2026-11-06 screenshots 08:58:39 and 09:00:02; independent indicator investigation
binding: sha256:6090fc6db7b5db9fcf2fd6b7b49d20577d6006d3514830da89422ef651832707
---

# Handoff: [P1][STATE] Keep working indicators current and reserve question badges for real input requests

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-81584f
```

## Scope

[P1][STATE] Keep working indicators current and reserve question badges for real input requests

If the claim is refused, stop; never steal ownership. Read canonical state and verify this seal before editing. Establish Coord focus and narrow path ownership. Other workers currently modify HolyWorkspaceStore.swift and the Coord wake implementation; preserve their changes and coordinate any overlapping edit through the shared ownership records.

## Inputs

- Erik 2026-11-06 screenshots 08:58:39 and 09:00:02; independent indicator investigation

## Work order

Erik's 2026-11-06 screenshots show active Claude mn-702ea1 and Codex mn-28e302 incorrectly changing from a working spinner to an exclamation bubble, then to a blue dot after focused viewing. Independent investigation reproduced the shared cause: the generated lifecycle helper deduplicates consecutive PostToolUse working/tool-complete events by source, lifecycle, session and reason. It refreshes the harness identity but leaves the working timestamp frozen. After 30 minutes, Holy derives needsUser from expiry; focused acknowledgment suppresses the warning and exposes usedToday. There was no actual question in either reported case.

Fix the producer's event semantics and the roster's human-attention semantics together. Genuine new work progress must renew working evidence; true replayed completion events must remain idempotent. A stale or missing progress report must not impersonate a question or permission request. Viewing a working session must not itself imply that work stopped. Preserve honest uncertainty for long operations without fresh authoritative evidence, genuine human requests, finished/unread state, host-owned seen/recency, and lost-Stop protection. Deliver generated-helper upgrades through the supported local and remote installation path, not live metadata patches.

Evidence: .dev/indicator-investigation-20261106/investigation.md, probe.py, probe.log, tmux-registers.json and attention-contradictions.log. The unchanged installed hook and exact Swift policy reproduced the failure for both runtimes and the three screenshot rows. Related historical items mn-cf5fb6 and mn-81331d stay closed. Return SUBMITTED for independent review; installed acceptance remains a separate, coordinated gate. Never kill or alter live tmux servers or sessions. No implementation is started by this filing.

## Required behavior

1. Distinct tool-completion events from Claude and Codex must advance authoritative progress even when lifecycle, reason and session are unchanged. Preserve idempotence for genuine event replay, duplicate finish delivery and partial durable-write repair. Do not turn a heartbeat into a new human prompt or finished reply.
2. New work evidence keeps the spinner truthful across the 30-minute boundary and focused/unfocused viewing. Focus acknowledgment belongs to seen/notification state, not proof that a producer stopped working. No arbitrary terminal text, redraw, or mere process existence may become authoritative progress.
3. Reserve the question/permission bubble for an actual unresolved human-input demand. Stale or unverifiable progress gets a distinct, plainly labeled diagnostic state, not the human-request graphic or an asserted normal idle state. Keep genuine failures distinguishable from questions. Retain meaningful lost-Stop/stall detection; do not fix this by extending/removing the timeout or displaying a spinner forever.
4. A long-running tool or thinking interval without fresh authoritative evidence must remain honestly represented. Where supported runtime facts establish continuing work, consume them through the existing producer contract; otherwise show uncertainty. Do not invent a model polling loop, dependency, new service or broad state rewrite.
5. Upgrade the generated helper through the existing ownership/version installer on local and remote hosts. Check whether a generation bump is required so an already installed current-generation helper can be replaced safely. Preserve unrelated user hooks, standalone terminals, harness identity, host journal durability, finished/unread semantics, recency and cross-host seen state.

Primary source: `macos/Sources/HolyGhostty/AgentState/HolyAgentStateBridge.swift` (deduplication around lines 497-530 and PostToolUse mappings); `HolyAgentStateBridgeInstaller.swift`; `macos/Sources/HolyGhostty/Domain/HolyModels.swift` (indicator/notification policy); `macos/Sources/HolyGhostty/Workspace/HolyWorkspaceStore.swift` (attention presentation and seen acknowledgment); `HolySessionRosterView.swift` (glyph and spinner). Follow existing adapters rather than creating a parallel status channel. Touch remote bridge/monitor code only if the traced correction requires it. The current Coord wake worker uses lifecycle evidence: preserve its contract and report any required coordination without folding wake implementation into this lane.

## Verification and acceptance

- First reproduce the defect against the reviewed baseline, using the saved probe and the captured screenshot-state records. Add focused regressions that fail on that baseline and pass on the correction. Test the real generated helper and actual Swift policy together, not just independently fabricated fresh envelopes.
- Cover consecutive distinct PostToolUse events across expiry in both runtimes; true duplicate completion/replay; partial durable-write retry; ordering/late events; focus before and after expiry; a real human request remaining unresolved after viewing; finished/unread behavior; long operations without completion events; and preserved stale/lost-Stop handling.
- Verify generated-helper upgrades from the currently installed generation and preservation of unrelated hooks and local/remote behavior. Use isolated fixture state and repository-root `.dev/` artifacts. Never run helpers against a live pane for verification and never kill a tmux server.
- Discover the canonical commands in this checkout. Execute the applicable tmux-free cases in HolyAgentStateBridgeTests, HolyAgentStateBridgeInstallerTests and HolySessionIndicatorPolicyTests, plus directly affected presentation/seen-state tests. Use serial `xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests` with focused `-only-testing` selectors, repository-root `.dev/` DerivedData and result bundles, and the established isolated app-test environment. Do not run real-tmux mutation tests. Report actual counts from xcresulttool, and identify unrun cases explicitly. Build-for-testing alone is not executed testing.
- Independent review must check the producer-to-policy sequence and the visual meanings. Installed acceptance remains pending until a separately coordinated build is installed: observe an already authorized working Claude and Codex session through progress and focus changes, verify the spinner remains appropriate, and verify a real question and a stale-state diagnostic are visibly different. Do not launch a worker or manufacture a permission prompt for this lane's acceptance.

## Boundaries

This lane authorizes the scoped implementation when claimed, not installs, installed-app launches/restarts, live worker input, worker launches, restore tests, live database/register edits, push, or PR creation. Do not enlarge the connectivity or wake-up rewrites, alter board completion to make acceptance appear passed, reopen historical items, or repair only this machine's metadata. Preserve concurrent work and stage exact owned paths.

## Completion

Commit coherent verified code and regression changes with `Manna: mn-81584f`. Append exact receipts and remaining acceptance to this canonical handoff, then reseal with `agent-do manna handoff seal mn-81584f`. Return SUBMITTED for independent review; do not self-close. An unmanaged item's inability to record a formal submission is not permission to close it. Separate source acceptance from installed acceptance, and name the exact pending gate in the return.

## Report: 2026-11-06, indicator repair, SUBMITTED for independent review

**Outcome.** Source committed as `6d51e7e36` on `main` (local, not pushed). Focused suites executed and green on the exact commit in a clean worktree. The item stays `in_progress`: independent review and installed acceptance are still owed, and nothing here closes it. Claim `claude-9bb86406474d4bf0`; incoming seal verified by recomputing manna's binding (`sha256:88366bbb207f…`) against the board row before any edit.

### What was wrong

1. **Progress was thrown away (the reported defect).** The helper compared source, lifecycle, session and reason, so every `PostToolUse` after the first was "the same fact" and the working timestamp froze. Reproduced on the baseline with the saved probe, unchanged (`.dev/mn-81584f/baseline-probe.log`, exit 0, `REPRODUCED`), and live in this lane's own pane at 17:41Z: working stamp 15.1 minutes old, identity stamp 0.3 minutes old (`.dev/mn-81584f/tmux-registers-1.json`, read-only).
2. **An expired lease posed as a request, and reading it hid it.** The policy returned `needsUser` at expiry and fell through to `usedToday` once the read watermark passed the deadline.
3. **A late tool completion could put the spinner back after a finish or over a question (found here, reproduced on the baseline).** A hook whose clock reading predated the fact in the register stepped its own timestamp one millisecond past it and won. This is the isolated form of Erik's second symptom, a spinner on a session that has stopped.
4. **A generation bump could not reach remote hosts (found here).** A changed helper body needs a new generation, or the installed generation 7 file reads as foreign. The remote transaction recognized only the current generation for the Codex notify block and adapter, so a host on generation 7 answered `blocked` to a generation 8 manifest (`.dev/mn-81584f/remote-upgrade-probe/baseline.log`).

**The 11:23:11 screenshot (mn-702ea1 with a spinner).** That pane was closed before I could read it. The app's own history and the harness transcript agree: `working/user-prompt` recorded at 17:21:22Z, a prompt pasted into that conversation at 17:21:22.034Z, a model request at 17:21:23.327Z, then no reply, interrupt marker or stop before the session was archived at 17:26:21Z. The spinner matched a prompt in flight. What would settle it further is the pane's text at that moment, which no longer exists. The defect class is real regardless (finding 3) and is fixed and tested.

### What changed

Producer, helper generation 8 (`HolyAgentStateBridge.swift`):
- A working report that is not a prompt is progress. Each is its own event and moves the claim's timestamp. Prompts, finishes and the partial durable-write repair keep the one-fact rule, unchanged.
- Progress is written only if strictly newer than the register and only if the register still holds what the hook read. A hook delayed past a finish or a question leaves it alone.
- Progress takes the even millisecond with a timestamp-derived token; a transition takes the odd millisecond above. Two hooks in one instant write one identical value. The host journal refuses two different values under one timestamp, and that refusal fails the register read for the whole host (`.dev/mn-81584f/journal-conflict-consequence.log`). The collision itself did not occur in 320 concurrent hooks with either helper version (`parallel-hooks-*.log`); this closes it by construction.
- A renewal skips the OSC. The register read carries it within one poll.
- Hook commands and the Codex notify adapter are byte-identical to generation 7. Codex trusts a hook by a hash of its declaration (verified in `openai/codex` `codex-rs/hooks/src/engine/discovery.rs`, `main`; the script a command points at is hashed for plugins only), so nothing needs re-approval.

Consumer:
- `unverifiedWork` (`HolyModels.swift`): an expired working claim reads "No recent progress report", detail "Working or stalled, Holy cannot tell: no hook has reported in 30 minutes or more" plus the hook evidence. It is never the `needsUser` kind. Reading it settles the one desktop alert and nothing else. It ends on a newer hook or on proof the producer is gone. The 30-minute lease is unchanged.
- Its own face (`HolySessionRosterView.swift`): a still violet ring of eight dashes, its own colour and its own triage lane ("No Progress Report"). The question bubble is left to real questions, the exclamation bubble to failed turns.
- One ingestion law (`HolyAgentStateEnvelope.swift`, used by `HolySession` and the store): the durable finish outranks an older latest register; a session takes at most one renewal per tick of its lease clock, deferring but never losing the newest, so pane and session name the same event before any expiry alert.
- A renewal is one lifecycle fact (`HolySessionSupervisor.swift`, one line): no timeline row or forced save per tool call.
- The lease-expiry desktop alert keeps its once-only machinery and its strength; only its title and body changed to the same diagnostic wording.

Installer (`holy_host_bridge.py`, manifest gains `ownershipMarkerPrefix` for the guarded block):
- The remote transaction recognizes its own Codex notify block and adapter under a strictly older generation marker: restamp on install, strip on remove. The adapter body must still match byte for byte; an edited body, a foreign notify line and a newer generation all still fail closed.
- Local delivery is the existing launch repair (`needsRepair` → install). Remote delivery is the existing Hosts sheet: a generation 7 host now reads "partial" and "Finish Setup" upgrades it.

### Verification

All from this checkout; serial; private DerivedData; the test host is guarded by `XCTestConfigurationFilePath`. Runner: `.dev/mn-81584f/run-tests.sh <label>`, which runs, from `macos/`:

```
xcodebuild test -scheme Ghostty -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath <.dev DerivedData> -parallel-testing-enabled NO -skip-testing:GhosttyUITests \
  <-only-testing selectors> -resultBundlePath .dev/mn-81584f/<label>.xcresult CODE_SIGNING_ALLOWED=NO
xcrun xcresulttool get test-results summary --path .dev/mn-81584f/<label>.xcresult
```

`HolyAgentStateBridgeTests` is selected case by case so the one real-tmux case cannot be picked up.

| Run | Tree | Total | Passed | Failed | Skipped |
| --- | --- | ---: | ---: | ---: | ---: |
| `test-1-baseline-red` | HEAD `32ef4351f` + the red-phase regression file | 144 | 138 | 6 | 0 |
| `test-6-final` | working tree with the correction | 162 | 162 | 0 | 0 |
| `test-7-clean-commit-6d51e7e36` | clean worktree of the commit, no tracked changes | 162 | 162 | 0 | 0 |
| `test-8-adjacent-6d51e7e36` | same clean worktree, adjacent suites | 46 | 46 | 0 | 0 |

Counts are from `xcresulttool`. These are executed tests, not compiled-only.

- **Failing before.** The six baseline failures: `distinctToolCompletionsRenewTheWorkingClaimAcrossExpiry`, `aSilentWorkingClaimNeitherAsksAQuestionNorTurnsBlueWhenRead`, `theCapturedScreenshotRowsNoLongerWarnAndThenTurnBlue`, `aLateToolCompletionCannotResurrectWorkAfterAFinish`, `aLateToolCompletionCannotAnswerARealQuestion`, and `HolySessionLiveStatusTests/shellEvidenceCannotRenewAnExpiredWorkingLease`. The last was already failing on the baseline (it still described the screen-phase fallback removed on 2026-10-06) and now states the current rule. The red-phase file is kept at `.dev/mn-81584f/red/` (sha256 `5e1811aa…`); the committed file is stronger and uses API the baseline does not have.
- **Per suite on the commit (`test-7`).** `HolyAgentProgressSequenceTests` 12, `HolyAgentStateBridgeTests` 26 (every case but the real-tmux one), `HolyAgentStateBridgeInstallerTests` 8, `HolyAgentStateEnvelopeTests` 16, `HolySessionIndicatorPolicyTests` 37, `HolySessionLiveStatusTests` 41, `HolyAgentWorkingLeaseNotificationTests` 7, `HolyRemoteAgentStateBridgeServiceTests` 14, `HolyRosterIndicatorRenderTests` 1.
- **Adjacent suites on the commit (`test-8`).** `HolyTmuxAgentStateMonitorTests` 27, `HolyCoordWakeReadinessTests` 8 (the wake contract reads the same lifecycle evidence and is unchanged), `HolyAgentNotificationLedgerTests` 6, `HolySessionAttentionDwellTests` 5.
- **Real helper and real policy together.** `HolyAgentProgressSequenceTests` runs the generated helper against a file-backed tmux stand-in, reads the registers through the app's parser and asks the real policy, for Claude and Codex: distinct completions across expiry; a silent claim before and after reading; the three captured screenshot rows; a late completion against a finish and against a question; a later completion after a finish; a whole turn with replayed prompt and finish; a finish committed while a renewal ran, on both sides of the helper's last look; hooks that finish together; a failed register write.
- **Saved probe, adapted.** `.dev/mn-81584f/probe-corrected.py` runs the helper this build generates (sha256 `56b481a6…`, exported by the suite) under `/bin/sh` and `/bin/dash` for both runtimes, then the corrected policy over the captured registers: `defect_reproduced: false`, exit 0. The saved probe is untouched (sha256 `4c1acb7b…`).
- **Python, executed.** `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_bridge.py'` → 6 OK including the new prior-generation case through the real Host Link helper; `test_source_ownership.py` 9 OK; `test_bootstrap.py` 10 OK. The same new case against the HEAD bridge program: 1 failure, `'blocked' != 'partial'` (`python-test-bridge-red-against-HEAD-program.log`).
- **Remote upgrade probe.** Real `holy_host_bridge.py`, private temp HOME: baseline blocked; corrected upgrades, preserves unrelated settings, removes cleanly, and still refuses an edited adapter, a foreign notify line, a newer generation and a foreign notify (`remote-upgrade-probe/fixed.log`, `ALL_EXPECTED`).
- **Visual meaning, measured.** `HolyRosterIndicatorRenderTests` draws every indicator offscreen: the unverified orb is eight separate marks with an empty centre; every other state is fewer marks; the spinner and both bubbles fill their centre. PNGs in `.dev/mn-81584f/indicator-render/`.
- **Static.** Strict SwiftLint on every changed and new Swift file: no new findings (two pre-existing, unchanged). `git diff --check` clean. `sh -n` and `dash -n` clean on the generated helper.

### Not run, by name

- `HolyAgentStateBridgeTests/dcsWrappedOSCTraversesRealTmuxFromHiddenPane`, `HolyHostStateMirrorTests`, `HolyHostLinkMonitoringTests`, and the Python suites that start tmux servers (`test_agent`, `test_operations`, `test_session_operations`, `test_creation`, `test_journal`): they start and kill private tmux servers, which this lane forbids. Read against the new helper: they invoke it only with prompts, finishes, questions and session starts, and that path's logic is unchanged apart from the odd-millisecond timestamp.
- The other Python Host Link suites (`test_notify`, `test_board_archive`, `test_pane_pool`) and the rest of the app's test target: outside this change, not run.
- The corrected tree was not rebuilt after merging anyone else's work. The Hosts lane (`mn-bad108`, its own worktree off `32ef4351f`) also edits `HolySession.swift`, `HolySessionSupervisor.swift` and `HolyWorkspaceStore.swift`; my hunks sit in `applyAgentStateEnvelope`, `observedRuntimeState`, the attention presentation, the snapshot apply, the attention clock and the lease alert. Whether the two merge cleanly is for the integration build to show.
- No app launch, install, screenshot of the app, live session input, or live register or database write. Live state was read only: one `list-panes` format query, one `mode=ro` SQLite query, one transcript read.

### Remaining acceptance (installed, separately coordinated)

1. On an installed build, watch an already authorized working Claude session and a working Codex session across the 30-minute boundary with focus on and off: the spinner stays while tools complete.
2. A real question and the "No recent progress report" state side by side: visibly different, in the roster and in Triage.
3. `~/Library/Application Support/Holy Ghostty/agent-state-hook.sh` reads `…agent-state.v8` after the first launch; Codex `/hooks` still shows the three Holy hooks trusted.
4. A remote host on generation 7: Hosts sheet reads partial, Finish Setup upgrades it.

### Known limits, stated

- **Claude tools that fail do not renew.** `PostToolUse` runs only on success; a failed tool fires `PostToolUseFailure` (code.claude.com/docs/en/hooks), which Holy does not install. Not added here: which Claude Code versions accept that event in settings is unverified, and an unknown event on an older host could invalidate its settings file.
- **An interrupted turn keeps its working claim.** Claude's `Stop` "does not run if the stoppage occurred due to a user interrupt" (same page), and no Claude hook reports the interrupt. Such a row spins until the lease runs out, then reads "No recent progress report". Codex documents an `Interrupt` hook (learn.chatgpt.com/docs/hooks); wiring it means a new Codex hook Erik must trust on each host, so it is a follow-up, not part of this change.
- **OpenCode does not renew.** Its plugin sends one working event per run of work. A long OpenCode turn reads "No recent progress report" after 30 minutes, which is honest, not fixed.
- **One interleaving a shell hook cannot close.** A transition landing between a progress hook's last look and its write leaves the latest register behind it. For a finish the durable finish register settles the order (tested). For a question, a viewer that never saw the question arrive (a relaunch at that moment) would read working until the next event.
- **Local uninstall after an upgrade** leaves a Codex notify block from an older generation in place, as before this change. The remote path now strips it.
- **Lease-expiry alert strength unchanged.** It still requests attention like a question does; only its wording changed. A ruling for Erik, not made here.
- **Coord wake** reads the same lifecycle evidence and is untouched. Its waiting reason still says "agent may be stalled".
- **Codex trust** was verified in source on `main`, not against the installed Codex binary's version.
- **Mixed builds.** A Mac still on an older Holy that views a host whose helper is already generation 8 treats every renewal as a new event: one timeline row and one early save per poll for each busy remote session. Nothing is wrong on screen, but its database grows until that Mac runs this build. Update every viewing Mac together.

Process note: at 12:05 my first regression file did not compile (a nested `#require`) and broke the shared checkout's build for about two minutes. The Hosts lane (`mn-bad108`) moved to its own worktree as a result. Fixed at 12:07; lesson logged.

Artifacts: `.dev/mn-81584f/`. Lessons logged in this lane: 4 (`les-748ea2`, `les-aa21db`, `les-84c382`, `les-580f3e`). Decisions logged: 2 (`dec-dc6f68`, `dec-e73799`).

**TL;DR (12th grade):** Working agents lost their spinner because Holy ignored every tool finish after the first; that is fixed, and each tool finish now keeps the spinner honest. When Holy truly has heard nothing for 30 minutes it now says so with its own purple dashed ring and the words "No recent progress report", never the question bubble, and looking at the row no longer turns it blue. A late tool report can no longer bring a spinner back after an agent finishes. The fix is committed and tested (162 tests pass on the exact commit); it still needs an independent review and a look in the installed app.
