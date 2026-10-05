---
workflow: 2
manna: mn-04ad9c
track: mn-5db142
source: orchestrator 2026-10-05; mn-f92871 sealed report 2026-09-29; Erik 2026-10-05 16:41
base_commit: 1d40bf9be9b12fcd9b837a1423a7e55cdaee7cd1
scope: '[P0][1.0 GATE 3] Roster state truth: metadata contracts, focus churn, agent alerts, failed surface init (second run)'
inputs:
- orchestrator 2026-10-05; mn-f92871 sealed report 2026-09-29; Erik 2026-10-05 16:41
binding: sha256:8bd246829cba0c6c18f9d02a3ac6cc881983a9fb2db3a02cdb4dc987f164559c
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
