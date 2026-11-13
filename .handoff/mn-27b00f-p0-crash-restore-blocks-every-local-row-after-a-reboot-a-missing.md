---
workflow: 2
manna: mn-27b00f
track: null
source: null
base_commit: e39207c303a17932e8f73bf72138b5fc946a9df1
scope: '[P0] Crash restore blocks every local row after a reboot: a missing tmux socket reads as undetermined'
inputs: []
binding: sha256:e7e1e1d3a35b0f1c3c53d51d4ac2f95258564909fe21bcedb5c11a8c62643d16
---

# Handoff: [P0] Crash restore blocks every local row after a reboot: a missing tmux socket reads as undetermined

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-27b00f
```

## Scope

[P0] Crash restore blocks every local row after a reboot: a missing tmux socket reads as undetermined

## Inputs

- None declared.

## Work order

Regression from ebfbc55c1 (mn-92f3fc, 2026-11-03): absenceCasePatterns was narrowed to exact-target lookups, so a probe against a socket with no server returns .undetermined, and HolyRestorePreflight.rowState / HolyRestoreEngine.createIfAbsent block on every .undetermined. After a reboot no tmux server exists, so all 45 interrupted local rows on the Studio showed 'tmux could not report whether the session is alive ... (No such file or directory)' and '45 skipped' (Erik, 2026-11-12 22:36). Repair: the probe script marks tmux 3.8's two nothing-is-listening diagnostics (measured: ENOENT 'error connecting to <path> (No such file or directory)', ECONNREFUSED 'no server running on <path>') as stage serverAbsent, still .undetermined for kill/converge/poll so mn-92f3fc's invariant holds; HolyRestoreTmuxService.restoreLiveness alone maps a local serverAbsent to .absent, because restore's next step is a create that tmux refuses on a duplicate name. Permission denied and every other errno stay blockers. Verification: focused HolyTmuxLifecycleServiceTests, install, Erik restores the 45.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-27b00f`.
4. Commit with `Manna: mn-27b00f` and run `agent-do manna done mn-27b00f` only after the work is verified.
