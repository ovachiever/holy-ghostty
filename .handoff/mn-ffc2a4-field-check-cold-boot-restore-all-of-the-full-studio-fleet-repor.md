---
workflow: 2
manna: mn-ffc2a4
track: mn-5db142
source: null
base_commit: 57fceab91f7ff6a8919d5a45682da9142028548e
scope: 'field check: cold-boot Restore All of the full Studio fleet reports 0 failed rows (mn-252fae)'
inputs: []
binding: sha256:df63a93f4fa91fb63a0a4bfca85d293a9a171191c520b5aa7dc69590c2638b95
---

# Handoff: field check: cold-boot Restore All of the full Studio fleet reports 0 failed rows (mn-252fae)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-ffc2a4
```

## Scope

field check: cold-boot Restore All of the full Studio fleet reports 0 failed rows (mn-252fae)

## Inputs

- None declared.

## Work order

Only Erik can run this: after the next Studio reboot (or a deliberate Holy quit + relaunch with the fleet detached), open Restore, Restore All the full fresh batch (~96 rows), and read the newest 'restoreSelected' run in ~/Library/Application Support/org.holyghostty.app/HolyGhostty/restore-runs.json. Pass: failed == 0 and no Retry or Attach click was needed. Fail: any failed row -> file a new item with the row's reason string verbatim (the 'can't find session' and 'tmux did not report' residues from 2026-10-15 are the ones to watch). Context: mn-252fae moved the launch-time journal helper to the app's 5 s lock wait and made it best effort; the 2026-10-15 runs failed 24 and 16 rows.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-ffc2a4`.
4. Commit with `Manna: mn-ffc2a4` and run `agent-do manna done mn-ffc2a4` only after the work is verified.
