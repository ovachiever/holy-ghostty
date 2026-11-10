---
workflow: 2
manna: mn-0a810a
track: mn-eb7a80
source: .dev/terminal-interactivity-20261109/investigation.md
base_commit: 31fa4a6ca4cabe67ddb38d6115acf92e9382f7b8
scope: 'Terminal responsiveness: incremental background saves, stable roster and nonblocking Git reads'
inputs:
- .dev/terminal-interactivity-20261109/investigation.md
binding: sha256:a88ee6594445d986183ea49d6f36db2551c102bb0d78628c7e7d67210a4e30ad
---

# Handoff: Terminal responsiveness: incremental background saves, stable roster and nonblocking Git reads

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-0a810a
```

## Scope

Terminal responsiveness: incremental background saves, stable roster and nonblocking Git reads

## Inputs

- .dev/terminal-interactivity-20261109/investigation.md

## Work order

Implement the terminal responsiveness correction authorized by Erik on 2026-11-09. Evidence: .dev/terminal-interactivity-20261109/investigation.md. Scope: incremental ordered background autosaves preserving synchronous durable boundaries and archived history; avoid unchanged Git snapshot decode; cache roster ordering inputs and decouple terminal title animation from durable state; fix local Git pipe deadlock with bounded/cancellable reads. No schema migration or manual live DB cleanup. Focused isolated regressions only: Erik explicitly declined full-workspace simulation and will perform normal-use acceptance. Never terminate existing tmux servers, sessions or panes. Preserve foreign edits. Build verified replacement; no push or PR. Leave installed normal-use acceptance explicit. Existing mn-490160 overlaps the title path; do not close it without its own acceptance.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-0a810a`.
4. Commit with `Manna: mn-0a810a` and run `agent-do manna done mn-0a810a` only after the work is verified.

## Implementation return, 2026-11-09

Source `21e64b7f1b45bf74554d6d70bc9504b33256bd55` is implemented, tested and installed for Erik's normal-use acceptance. 185 Swift tests and 9 source checks passed. The universal ReleaseLocal build is signed and running on the Studio. Existing 7 tmux servers, 51 sessions and 51 panes retained identical identities. No manual database/cache cleanup, full-workspace simulation, remote installation, live restore/attach/wake test, push or PR.

Receipt: `.dev/terminal-interactivity-20261109/implementation-receipt.md`. Test results, artifact hashes and preservation checks are beside it under `verification/`. The saved 75 MB comprises changed-file lists, not repository content. Active copies would regenerate after removal; archived copies retain captured status, so both were preserved.

Status: ready for user acceptance, still in_progress. Erik will test normal typing and scrolling. Implementation complete; measured user-facing responsiveness remains unverified. Older mn-490160 is not self-closed here.

## User acceptance finding and correction, 2026-11-09

Erik reported partial improvement but seconds-long session switches with all throbbers pausing. Read-only samples of his MacBook caught `handleRosterSelect`, selected-session seen marking and incoming agent-state updates waiting on synchronous workspace saves. The first implementation missed these direct UI paths.

Correction `d91a172a1fc25737a90e0ed364144d7f5f5772bf` queues those UI/status saves and coalesces pending value snapshots while preserving all event receipts and explicit lifecycle/quit durability barriers. Both new UI-path tests fail against the shipped store and pass on the correction. Executed: 73 navigation/Hosts tests, 50 durability/attention/layout tests, and 9 source checks. No workload simulation or live tmux operation.

Receipt: `.dev/terminal-regression-20261109/review-and-correction.md`, with raw read-only samples, red/green xcresult bundles and exact input hashes beside it. The signed universal ReleaseLocal replacement is installed and running on the Studio; all 7 pre-existing tmux servers, 51 sessions and 51 panes retained identical identities. The signed MacBook copy is exported as `Transfer/Holy-Session-Switch-d91a172a1/Holy-Ghostty-d91a172a1.zip`. No remote installation occurred.

This supersedes the earlier implication that the complete responsiveness goal had been met. The confirmed blocking paths are corrected and tested. Status remains in_progress until Erik's normal-use acceptance; no self-close, push or PR.
