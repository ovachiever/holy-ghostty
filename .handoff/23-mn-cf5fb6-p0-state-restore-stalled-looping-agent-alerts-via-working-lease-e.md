---
workflow: 2
manna: mn-cf5fb6
track: mn-eb7a80
source: null
base_commit: bda6d543abafdbfe0f663fc6605de4d83bc5fbce
scope: '[P0][STATE] Restore stalled/looping agent alerts via working-lease expiry'
inputs: []
binding: sha256:345f143b83d6aaf6c03734aec353598b115e18737e991049dcfec0a9be490afc
---

# Handoff: [P0][STATE] Restore stalled/looping agent alerts via working-lease expiry

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-cf5fb6
```

## Scope

[P0][STATE] Restore stalled/looping agent alerts via working-lease expiry

## Inputs

- None declared.

## Work order

xhigh review finding (CONFIRMED, HolySessionSupervisor.swift:1453): the screen-derived 'may be stalled/looping' notifications were deleted and the wire contract (working|needs-user|finished|failed|idle|ended) has no stalled lifecycle — a wedged agent that never emits finished/needs-user is now silent and decays to age dots while burning budget. Design: the working-claim lease expiry (envelope timestamps already bound working claims) should raise an 'agent may be stalled' alert through HolyAgentNotificationPolicy with auditable evidence. This is a hole in mn-8179b6's own acceptance ('every alert has auditable evidence' — a wedged agent produces no alert at all).

P0 2026-08-07 (Erik, /board audit decision): mn-8cec74's lease-extension work made this strictly worse — a wedged agent whose TUI keeps redrawing satisfies producerProcessAlive + fresh producerLastOutputAt and extends the working claim indefinitely (HolyModels.swift:421-441); the 30-minute cutoff no longer bites for exactly the wedged-agent case this issue exists to catch. Note also producerLastOutputAt is window-scoped (tmux window_activity), so a chatty neighbor pane in the same window can hold a dead claim alive.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-cf5fb6`.
4. Commit with `Manna: mn-cf5fb6` and run `agent-do manna done mn-cf5fb6` only after the work is verified.

## Report: 2026-10-06, Gate 3 lease-expiry implementation

Outcome: source committed as `1a87c8960`, focused suites executed and green, installed notification acceptance pending. Canonical Manna claim succeeded for `codex-01a1122f1b6d7ab1`; incoming binding verified as `sha256:2ee77982431559fde3b5245f7e01388d323ac2b39b1fe6f75f3e7d8091da61e6`.

Live source had already removed process/window-activity lease extensions, but still fell back to screen-derived Working after expiry. That fallback is removed. A latest, unambiguous working hook whose canonical 30-minute lease expires now yields an exclamation warning and an Agent may be stalled desktop notification through the existing notification policy, delivery retry and ledger. Process death invalidates the claim; screen activity never renews it.

The alert retains the real hook lifecycle and derives its identity from that hook plus `working-lease-expired`. Its audit detail includes the source/event token, hook time and expiry deadline. The persisted notification watermark uses the deadline, so it notifies once across restart. The shared seen watermark can acknowledge the deadline only after expiry; a read during the original work cannot silence a later stall. A newer hook, process exit, or conflicting producer state retracts the old derived alert and cancels its retry. No synthetic producer envelope or new wire lifecycle is emitted.

Executed validation from `macos/`, serially:

```bash
only=()
only+=("-only-testing:GhosttyTests/<suite>")
xcodebuild test -scheme Ghostty -destination 'platform=macOS' \
  -parallel-testing-enabled NO -skip-testing:GhosttyUITests "${only[@]}" \
  -derivedDataPath ../.dev/DerivedData-mn-04ad9c \
  -resultBundlePath ../.dev/verification/mn-cf5fb6/test-<n>.xcresult
xcrun xcresulttool get test-results summary --path ../.dev/verification/mn-cf5fb6/test-<n>.xcresult
```

| Bundle | Suite | Total | Passed | Failed | Skipped |
| --- | --- | ---: | ---: | ---: | ---: |
| `test-1.xcresult` | `HolyAgentWorkingLeaseNotificationTests` | 7 | 7 | 0 | 0 |
| `test-2.xcresult` | `HolySessionIndicatorPolicyTests` | 34 | 34 | 0 | 0 |
| `test-3.xcresult` | `HolyAgentNotificationLedgerTests` | 6 | 6 | 0 | 0 |

Counts come from xcresulttool summaries, all executed with exit 0. The new suite covers exact expiry, restart deduplication, newer/future hooks, process death, historical/offline expiry, cross-host read watermarks and producer-token separation. Existing indicator and ledger suites cover redraw non-authority and repeated retraction behavior. Logs, bundles and summaries are in `.dev/verification/mn-cf5fb6/`.

`git diff --check` passed. Strict SwiftLint passed on Workspace and both changed test files. HolyModels retains five pre-existing implicit-optional-initialization findings, reproduced against HEAD before this change; both JSON lint reports are saved. No new findings or suppressed rules.

Required installed acceptance: observe a genuine latest working hook across the 30-minute deadline, including a redrawing agent or chatty neighbor, verify one warning with its source/time evidence, then verify a newer hook and shared read acknowledgement retire it without repeated notification-center removal. Coordinate this with the full gate pass; no installed launch, install, screenshot, live session spawn or live app-data read was performed here. This item stays in progress until required acceptance is verified.

Lessons logged in this gate so far: 7 (new) | Decisions logged: 0 (new). New lesson: `les-7e5a59`.
