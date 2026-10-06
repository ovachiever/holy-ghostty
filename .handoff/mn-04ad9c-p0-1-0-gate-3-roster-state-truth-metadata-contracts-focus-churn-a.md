---
workflow: 2
manna: mn-04ad9c
track: mn-5db142
source: orchestrator 2026-10-05; mn-f92871 sealed report 2026-09-29; Erik 2026-10-05 16:41
base_commit: 1d40bf9be9b12fcd9b837a1423a7e55cdaee7cd1
scope: '[P0][1.0 GATE 3] Roster state truth: metadata contracts, focus churn, agent alerts, failed surface init (second run)'
inputs:
- orchestrator 2026-10-05; mn-f92871 sealed report 2026-09-29; Erik 2026-10-05 16:41
binding: sha256:a18cbb09a64d16882e1d4f3dc883ac876af6cfa52ca75d8287edf53013a917c5
---

# Handoff: [P0][1.0 GATE 3] Roster state truth: metadata contracts, focus churn, agent alerts, failed surface init (second run)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-04ad9c
```

## Scope

[P0][1.0 GATE 3] Roster state truth: metadata contracts, focus churn, agent alerts, failed surface init (second run)

## Inputs

- orchestrator 2026-10-05; mn-f92871 sealed report 2026-09-29; Erik 2026-10-05 16:41

## Work order

Goal: the roster tells the truth about every session's identity, metadata, focus state, and agent alerts with 40 to 60 sessions across hosts. This is the second run of gate 3. The first run (mn-f92871, worker codex-01a0ef08871d7243, report sealed in its handoff 2026-09-29) delivered the discovery cluster (mn-27d9fd, mn-569b91, mn-12801a are closed) and stopped at a scope boundary: the metadata child needs two files that run's paths did not include. Children, in order: (1) mn-56f896, preserve notes, Today pins, titles, and identity across lifecycle; its sealed report (.handoff/02-mn-56f896-p0-meta-preserve-notes-today-pins-titles-and-identity-across-lif.md) names the exact missing contracts: durable title-edit provenance in Domain/HolyModels.swift and title and conflict support in Tmux/HolyTmuxSessionMetadata.swift; both files are in scope for this run; deliver the backward-compatible extension that report proposes, then the lifecycle paths that use it. (2) mn-a0406e, launch-time focus churn marks every session seen and used. (3) mn-cf5fb6, restore stalled and looping agent alerts via working-lease expiry. (4) mn-ede22a, a failed surface init (engine err=error.OutOfMemory, reproducible under a locked console) must never leave a row claiming a ready shell; create the tmux session detached first so the launch survives.

Paths: macos/Sources/HolyGhostty/Domain/HolyModels.swift, macos/Sources/HolyGhostty/Tmux/HolyTmuxSessionMetadata.swift, macos/Sources/HolyGhostty/Remote, Session, Workspace (roster, attention, spawn regions), AgentState, Supervisor, and their tests under macos/Tests/HolyGhostty. Do not edit Restore/, Archive/, Board/, Tmux/HolyTmuxCommandBuilder.swift, Persistence/, or Database/ without stopping to report.

Execute the tests. The receipt for every child is an executed run: xcodebuild test, never build-for-testing. The test target is app-hosted, so xcodebuild test starts the test host process; that is expected and is not the app launch the worker brief forbids (the brief forbids launching the installed Holy Ghostty app, installing, screenshots, and spawning live sessions). A result bundle whose summary reads 0 total is a run that did not happen and is not a receipt. For each child, from macos/, serially: build the -only-testing flags as a shell array (only=(); only+=("-only-testing:GhosttyTests/<Suite>")); xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests "${only[@]}" -derivedDataPath ../.dev/DerivedData-<this gate id> -resultBundlePath ../.dev/verification/<child>/test-<n>.xcresult (DerivedData and bundles live under the repository's .dev/, never under macos/.dev/, which SwiftLint traverses); read counts only with xcrun xcresulttool get test-results summary --path <bundle>; never count failures by grepping the log; record total, passed, failed, and skipped per suite in the child's report, and distinguish an executed count from a compiled target.

Protocol. Claim this gate item first (agent-do manna claim <this id>). Then for each child in order: agent-do manna show <child> and read its work order in .handoff/; agent-do manna claim <child>. mn-56f896 is still claimed by the stopped first-run worker codex-01a0ef08871d7243: if its claim is refused, do not retry and do not steal it; work it unclaimed, and the board closes it on the landed trailer commit (agent-do manna done mn-56f896 reports authority: evidence). Deliver exactly that work order; run the suites it names as above; commit with a conventional message and the trailer line Manna: <child>, staging by exact path; append a Report section to the child's handoff; agent-do manna handoff seal <child>; agent-do manna done <child>. When every child is done, write the gate summary (child, commit, executed suite counts) into this item's handoff, seal it, and done this item.

Rules. Set agent-do coord focus with this gate's paths and stay inside them; if a child needs a file outside them, stop and report instead of editing. Never touch live app data under ~/Library/Application Support/org.holyghostty.app or the tmux socket named holy; tests use throwaway sockets and remove their socket files. Every quantity comes from an authority or a measurement, never a bare literal. No push and no installer: finish by reporting ready-to-install. Never write markdown containing a manna claim command outside .handoff/ (the shadow-handoff guard refuses claims on it). Environment: the Studio console is usually locked while Erik works from the MacBook, so tests that need a key window or a terminal surface fail for environmental reasons (NSApp.isActive false; embedded_window err=error.OutOfMemory); do not chase those unless they are your child's subject, and mn-ede22a's subject is exactly that failure. Read first: the first run's report in .handoff/mn-f92871-p0-1-0-gate-3-restore-and-roster-truth-at-fleet-size.md, mn-56f896's sealed report, and the 2026-09-26 lane reports in .handoff/ (mn-3c4b23 restore freshness, mn-a7baaa discovery paths, mn-8905ec exact tmux targets, mn-2c8f51 persistence writer, mn-3aeeef notification ledger, mn-59bbbf archive resolver) before changing their areas.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-04ad9c`.
4. Commit with `Manna: mn-04ad9c` and run `agent-do manna done mn-04ad9c` only after the work is verified.

## Report: 2026-10-06, three executed candidates and final-child scope boundary

Outcome: partial, blocked before mn-ede22a implementation. Gate ownership is `codex-01a1122f1b6d7ab1`. The first command successfully claimed this gate, and its incoming normalized binding matched the expected `sha256:8bd246829cba0c6c18f9d02a3ac6cc881983a9fb2db3a02cdb4dc987f164559c` and canonical Manna. Each child claim succeeded in order and each incoming seal was independently verified. No Manna claim was stolen. Three product candidates are committed; the gate and all four children remain in progress because required installed acceptance is unverified and the fourth child is blocked.

| Child | Source commit | Result |
| --- | --- | --- |
| mn-56f896 | `542a1367f` | Versioned title/note/pin merge and host-side stale-write refusal; explicit conflict UI; UUID/order/metadata preservation through lifecycle record boundaries; manual pin until unpinned. |
| mn-a0406e | `c5e8b6aca` | Two-second uninterrupted visible-first-responder dwell before seen marking; restoration/focus loss reset it; genuine use remains committed human prompt evidence. |
| mn-cf5fb6 | `1a87c8960` | Canonical working-lease expiry yields a warning and one auditable notification; screen/process activity cannot renew it; newer evidence and shared acknowledgement retire it. |
| mn-ede22a | None | Read-only diagnosis; caller completion and exact error propagation need out-of-scope files. No implementation or executed test claim. |

All three source commits have their child trailer and the exact gate trailer `Manna: mn-04ad9c`.

Final executed suite receipts, one suite per bundle, serial `xcodebuild test` from `macos/`:

| Child / bundle | Suite | Total | Passed | Failed | Skipped |
| --- | --- | ---: | ---: | ---: | ---: |
| mn-56f896 / test-4 | HolyTmuxSessionMetadataSyncTests | 13 | 13 | 0 | 0 |
| mn-56f896 / test-5 | HolyTmuxLifecycleIdentityTests | 19 | 19 | 0 | 0 |
| mn-56f896 / test-6 | HolySessionMetadataLifecycleTests | 5 | 5 | 0 | 0 |
| mn-a0406e / test-2 | HolySessionAttentionDwellTests | 5 | 5 | 0 | 0 |
| mn-a0406e / test-3 | HolySessionIndicatorPolicyTests | 33 | 33 | 0 | 0 |
| mn-a0406e / test-4 | HolyAgentNotificationLedgerTests | 6 | 6 | 0 | 0 |
| mn-cf5fb6 / test-1 | HolyAgentWorkingLeaseNotificationTests | 7 | 7 | 0 | 0 |
| mn-cf5fb6 / test-2 | HolySessionIndicatorPolicyTests | 34 | 34 | 0 | 0 |
| mn-cf5fb6 / test-3 | HolyAgentNotificationLedgerTests | 6 | 6 | 0 | 0 |

The table totals 128 passing top-level tests across nine final suite runs, including repeated regression suites. These are executed counts from `xcresulttool get test-results summary`, not unique test names or parameterized invocations. Full bundles, logs and summary JSON are in `.dev/verification/<child>/`. The initial metadata attempts 1 and 2 failed compilation on exact-identity key access control, and focus attempt 1 failed lint on a new test identifier. All three have 0 executed tests and are retained as failed receipts. They were fixed before the final successful runs. The earlier combined metadata attempt 3 also executed 37 tests successfully.

The exact canonical command, expanded with the suite and bundle from the table, was:

```bash
only=()
only+=("-only-testing:GhosttyTests/<suite>")
xcodebuild test -scheme Ghostty -destination 'platform=macOS' \
  -parallel-testing-enabled NO -skip-testing:GhosttyUITests "${only[@]}" \
  -derivedDataPath ../.dev/DerivedData-mn-04ad9c \
  -resultBundlePath ../.dev/verification/<child>/test-<n>.xcresult
xcrun xcresulttool get test-results summary --path ../.dev/verification/<child>/test-<n>.xcresult
```

The app and test targets compiled as part of those executed runs. No build-for-testing receipt substitutes for execution. `scripts/build-holy-ghostty-core.sh verify` passed for ReleaseFast / Zig 0.15.2 with input fingerprint `df28bebb6ebfe4a473978513324c78da1f5148e4952f7f59d53e3806f7781141`. No ReleaseLocal or installer artifact is claimed. `git diff --check` passed. Changed files introduced no remaining SwiftLint findings; whole-file strict lint retains seven verified baseline findings across HolyModels (5), HolySession (1), and Supervisor (1). Baseline comparisons and clean-file lint receipts are preserved.

### Required scope extension

The fourth child's sealed report records exact source evidence. `macos/Sources/App/macOS/AppDelegate.swift:1720-1723` discards the launch result. The Automation URL contracts expose no caller completion, and `scripts/holy-spawn-session.sh:164` only invokes `open`. Fixing Workspace alone cannot return session failure to the caller. The engine also logs and discards the error at `src/apprt/embedded.zig:1557`, then AppKit exposes only `Ghostty.Error.apiFailed`. `pkg/macos/video/display_link.zig:11-18` maps every CoreVideo display-link creation error to OutOfMemory, so that label does not prove RAM exhaustion. This is source diagnosis consistent with the existing locked-console receipt, not a new runtime reproduction.

Per this gate's explicit "if a child needs a file outside them, stop and report instead of editing" rule, mn-ede22a source edits stopped. Needed next: authorize the AppDelegate/Automation/spawn-script response boundary and the diagnostic bridge needed to retain exact engine failure information, then implement detached creation, truthful row state, caller completion and unlock recovery through the production path. The existing detached-create builder is local-only; an SSH extension would also require explicit Tmux builder scope. No forbidden source path was edited.

### Required acceptance and coordination

Coord needs `mn-ede22a-spawn-result-scope` and `mn-04ad9c-executed-live-acceptance` record the blockers; the source candidates are separately published. Coordinate a single installed Studio/MacBook pass once the fourth child is implemented: 40-60 sessions across hosts; before/after title/note/pin/UUID/order through Clear plus Attach All, restart, archive/readoption, relaunch and recovery; two relaunches preserving old genuine-use clocks; expired working-hook warnings with redraw/neighbor activity, newer hooks and shared read acknowledgement; locked-console detached spawn, failure response and unlock recovery. The automated lifecycle tests use local/SSH model fixtures and throwaway local tmux sockets, not installed two-host acceptance.

No installed-app launch, install, screenshot, live session spawn, live app-data read, access to the tmux socket named holy, push or PR occurred. Only the authorized test hosts ran. The tree remains buildable by the final executed test receipts. This is not a completed or ready-to-install full gate.

Portable report and receipt export: `.dev/mn-04ad9c/`, mirrored to iCloud Transfer as `mn-04ad9c-2026-10-06/`; the substantive report is also saved to the Erkverse vault under `+/2026-10-06 Holy Ghostty mn-04ad9c Gate 3 Receipt.md`. Exports omit claim commands so they cannot become shadow handoffs. Canonical work orders remain here in `.handoff/`.

Lessons logged: 8 (new) | Decisions logged: 0 (new). Lesson IDs: `les-828b1e`, `les-3c03fc`, `les-fc8253`, `les-16692e`, `les-bdbf25`, `les-16d89f`, `les-7e5a59`, `les-7ba062`. ZPC harvest was inspected with `--dry-run`; no consolidation was applied.
