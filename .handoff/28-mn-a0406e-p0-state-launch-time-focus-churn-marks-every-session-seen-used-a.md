---
workflow: 2
manna: mn-a0406e
track: mn-eb7a80
source: null
base_commit: bda6d543abafdbfe0f663fc6605de4d83bc5fbce
scope: '[P0][STATE] Launch-time focus churn marks every session seen+used — all dots blue after every restart'
inputs: []
binding: sha256:7a3352a2dc882377f3f45c1070389200eec12254de31b3d7973ce73d1cfe528a
---

# Handoff: [P0][STATE] Launch-time focus churn marks every session seen+used — all dots blue after every restart

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-a0406e
```

## Scope

[P0][STATE] Launch-time focus churn marks every session seen+used — all dots blue after every restart

## Inputs

- None declared.

## Work order

Evidence 2026-07-16: after each app relaunch, persisted attention_metadata shows lastSeenAt == lastUsedAt for 22/25 sessions with timestamps spread across the launch window (18:06–18:13Z for a 18:06Z relaunch). Decode/versioning are NOT the cause (verified: HolyPersistenceCoders symmetric ISO8601; seenTrackingVersion round-trips at v1; persistence reads attention_metadata at HolyWorkspaceDatabasePersistence.swift:159). Mechanism: during window/pane restoration every session's SurfaceView transiently satisfies markSessionSeenIfNeeded's guards (NSApp.isActive + key window + surfaceView.focused, HolyWorkspaceStore.swift:2099) as surfaces initialize, so programmatic focus churn masquerades as the user reading every session. Result: restart erases the entire recency axis — everything reads used-today (blue) for the next 24h.

Fix direction: seen/used marking requires REAL attention, not instantaneous focus — e.g., a dwell requirement (surface focused continuously for 1–2s) and/or a post-restore quiescence window before seen-marking arms. Belongs with mn-596f61's markSeenBaseline/genuine-use split; fix together and verify by relaunching twice and confirming old sessions keep old lastUsedAt.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-a0406e`.
4. Commit with `Manna: mn-a0406e` and run `agent-do manna done mn-a0406e` only after the work is verified.

## Report: 2026-10-06, Gate 3 focus implementation

Outcome: source committed as `c5e8b6aca`, focused suites executed and green, installed relaunch acceptance pending. Canonical Manna claim succeeded for `codex-01a1122f1b6d7ab1`; incoming binding verified as `sha256:7804668ab5de80ee1b7ec51c5f34fa77392eb63b9173360fec3e327d7d5e5a99`.

Seen marking now requires two seconds of continuous monotonic dwell on the selected, mounted, visible terminal that is the key window's actual first responder. Selection changes, focus loss, app deactivation, minimization and state restoration reset the interval. Repeated observations during one continuous dwell do not postpone it. This also guards against SurfaceView's initially true `focused` flag. Genuine use remains restricted to committed `user-prompt` hook evidence; navigation does not advance `lastUsedAt`.

Focused validation from `macos/`, one suite per bundle, serially:

```bash
only=()
only+=("-only-testing:GhosttyTests/<suite>")
xcodebuild test -scheme Ghostty -destination 'platform=macOS' \
  -parallel-testing-enabled NO -skip-testing:GhosttyUITests "${only[@]}" \
  -derivedDataPath ../.dev/DerivedData-mn-04ad9c \
  -resultBundlePath ../.dev/verification/mn-a0406e/test-<n>.xcresult
xcrun xcresulttool get test-results summary --path ../.dev/verification/mn-a0406e/test-<n>.xcresult
```

| Bundle | Suite | Total | Passed | Failed | Skipped |
| --- | --- | ---: | ---: | ---: | ---: |
| `test-2.xcresult` | `HolySessionAttentionDwellTests` | 5 | 5 | 0 | 0 |
| `test-3.xcresult` | `HolySessionIndicatorPolicyTests` | 33 | 33 | 0 | 0 |
| `test-4.xcresult` | `HolyAgentNotificationLedgerTests` | 6 | 6 | 0 | 0 |

Counts are top-level executed tests from xcresulttool summaries. Attempt 1 was a build rejection for a new test's uppercase function identifier, with 0 total tests executed. The identifier was corrected; its failed bundle is retained alongside all logs and summary JSON under `.dev/verification/mn-a0406e/`. Strict SwiftLint passed on all four changed files with zero findings; `git diff --check` passed.

Required acceptance: in the gate's coordinated installed pass, relaunch twice with the established fleet and compare pre/post persisted seen/used timestamps. Older sessions must retain old genuine-use timestamps; only a continuously viewed terminal may become seen. No installed app launch, install, screenshot, live session spawn or live app-data access occurred during this lane. Keep this item in progress until that pass verifies the requirement.

Lessons logged in this gate so far: 6 (new) | Decisions logged: 0 (new). This child's new lessons: `les-bdbf25`, `les-16d89f`.
