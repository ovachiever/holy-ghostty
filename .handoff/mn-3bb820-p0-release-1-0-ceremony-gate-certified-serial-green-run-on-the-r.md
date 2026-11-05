---
workflow: 2
manna: mn-3bb820
track: mn-5db142
source: Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
base_commit: f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
scope: '[P0][RELEASE] Certify the integrated release revision and current test matrix'
inputs:
- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
binding: sha256:9ff50d9a39aa9716e372fe72c8edf655aef60fa6416eed3bcf88964a2616df0f
---

# Handoff: [P0][RELEASE] Certify the integrated release revision and current test matrix

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-3bb820
```

## Scope

[P0][RELEASE] Certify the integrated release revision and current test matrix

## Inputs

- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
- Earlier instructions and receipts remain in Git history; this work order supersedes their stale execution wording.

## Work order

Final integration gate after scoped board integrity mn-ac80c9, installed retention mn-285186, and Host Link P7 mn-5eb745 (which includes the restore and MacBook receipts and both Connections fixes). Pin the actual clean release candidate, run the full serial GhosttyTests suite and current Python Host Link suites, and verify package coverage with actual nonzero executed counts. Reuse applicable prior acceptance by explicit source/build mapping. Preserve the documented GhosttyUITests exclusion; no silent skips, reduced P7 workloads, publishing, or live-session manipulation.

### Entry and candidate

Prerequisites are `mn-ac80c9` (scoped board integrity), `mn-285186` (installed retention), and `mn-5eb745` (Host Link P7). P7 consumes `mn-ffc2a4` and `mn-b6f422`; the MacBook item consumes the two independent Connections repairs. Verify canonical readiness and acceptance receipts, not just the presence of commits. The old September failing-test list is historical diagnosis, not today's fixed test inventory.

Use the clean, integrated release revision prepared through the existing release process in `docs/holy-ghostty/engineering-spec.md`. Record source commit, app/helper build identities, test/runtime versions and receipt paths. Do not reset or stage someone else's work to manufacture a clean tree; use a coordinated clean checkout where needed. If source/build inputs change, assess affected acceptance and rerun what is invalidated. The complete final serial run must match the actual release commit.

### Required test evidence

1. In a coordinated unlocked-console window, run the complete `GhosttyTests` suite serially using the engineering spec's `xcodebuild test -parallel-testing-enabled NO -skip-testing:GhosttyUITests` command and distinct `.dev/release/` result bundle. This executes app-hosted tests; compilation and standalone package tests are not substitutes. Validate test isolation before the run, and never let a fixture touch the user's tmux servers, sessions, SSH links or live database.
2. Read actual result, total, passed, failed and skipped counts with `xcrun xcresulttool get test-results summary`. Require successful command/result, nonzero executed tests, zero failures and an accounted reason for every skip. Preserve the `.xcresult`, logs, commands and exact revision. Grepping logs for failure strings is not certification.
3. Include the Python Host Link tests that Xcode does not execute. At the reviewed baseline the production suite command is `<supported-python> -B -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v`. Enumerate the current tests and supported interpreter matrix from the shipped helper/package and P7 target card. Record actual executed counts/results per runtime, including owned-fixture safety. A zero-test discovery or a skipped helper suite blocks acceptance.
4. Account for the standalone Swift package contract (`swift test --package-path macos --scratch-path .dev/release/<candidate>/swift-build`). Reuse an applicable exact-candidate package receipt where available; otherwise run it. Document coverage overlap with the app-hosted suites so the same test is not misrepresented as additional distinct coverage. Do not expand into unrelated benchmark sweeps.
5. Collect the installed retention, restore, Connections and P7 receipts in one release acceptance report. Reuse a receipt for multiple matching obligations with an explicit source/build/scenario mapping. Older evidence does not automatically certify changed paths, and a fixture that suppresses normal startup does not certify normal installed startup.

### Closure and boundaries

All prerequisites and the current test matrix must pass on an applicable candidate. Preserve P7's existing scale denominators and seven-day duration unless Erik explicitly revises that scope; this work order does not waive them or require repeating an unchanged, applicable soak merely for a documentation commit. Report missing installed coverage, a short soak, an unexplained skip, or a reduced workload as pending, never green.

The authorized `GhosttyUITests` exclusion is documented below and remains a known exclusion, not a repaired UI runner. Every other exclusion needs its recorded justification. This item records release readiness; it does not authorize pushing, tagging, publishing, installation, or disturbing live sessions. Follow the existing session authorization for any coordinated runtime window. This 2026-11-05 edit performs no runtime validation.

## Completion

1. Produce the scoped deliverables and verification receipts. Missing required acceptance keeps the item open or blocked.
2. Update this handoff only when continuation context changes; preserve historical evidence.
3. Seal changes with `agent-do manna handoff seal mn-3bb820`.
4. Commit exact owned paths with `Manna: mn-3bb820`. Run `agent-do manna done mn-3bb820` only after the scoped work and required checks are verified.

## UI-target exclusion receipt: mn-3a4538

The release command excludes `GhosttyUITests` because its runner failed before establishing a test connection. The preserved 2026-09-23 receipt is `.dev/release-readiness/full.xcresult` and `.dev/release-readiness-full.log:1356`; the log's SHA-256 is `e24828b6745f3003116644402a49135e696943d4dcbd917f5d8c831ae6be297e`.

The exact failure reads: `GhosttyUITests-Runner (79405) encountered an error (Early unexpected exit, operation never finished bootstrapping - no restart will be attempted. (Underlying Error: Test crashed with signal kill before establishing connection.))`.

The [mn-3a4538 report](mn-3a4538-p2-tests-ghosttyuitests-target-crashes-at-bootstrap-every-serial.md#report-2026-09-29-documented-exclusion) preserves the source and verification boundary. `docs/holy-ghostty/engineering-spec.md` Build and Validation links the same report. This documents the authorized exclusion alternative only: the UI target is not repaired, and the ceremony item remains open and unclaimed until its exact-release-commit execution. No certified run was performed by the Gate 2 build lane.
