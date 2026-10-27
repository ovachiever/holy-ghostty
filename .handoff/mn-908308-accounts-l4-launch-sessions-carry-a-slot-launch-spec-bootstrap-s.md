---
workflow: 2
manna: mn-908308
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L4][LAUNCH] Sessions carry a slot: launch spec, bootstrap, schema v14, restore, board workers, roster badge'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:8dc03ad67e22492fee3f1bab62129e14d901e780913122051216ebbc4b677e29
---

# Handoff: [ACCOUNTS][L4][LAUNCH] Sessions carry a slot: launch spec, bootstrap, schema v14, restore, board workers, roster badge

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-908308
```

## Scope

[ACCOUNTS][L4][LAUNCH] Sessions carry a slot: launch spec, bootstrap, schema v14, restore, board workers, roster badge

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Owned paths

`macos/Sources/HolyGhostty/Domain/HolyModels.swift` (launch spec), `Tmux/HolyTmuxCommandBuilder.swift`, `Database/HolyDatabaseMigrator.swift`, `Restore/HolyRestoreCommandBuilder.swift`, `Restore/HolyRestoreEngine.swift`, `Board/HolyMannaBoardWorker.swift`, `Workspace/HolySessionRosterView.swift`, `Workspace/HolyNewSessionSheet.swift`, and their tests. `Restore/*` is also touched by the Host Link phases: claim through coord and split by function, never by line range.

### Deliverables

1. `HolySessionLaunchSpec.claudeConfigDirectory: String?` (Codable; nil means slot 1), carried by templates, adapters and the New Session sheet.
2. `bootstrapCommand`: when the directory is set, the preamble exports `CLAUDE_CONFIG_DIR=<posix-quoted path>` before the command, and the pane gets `@holy_claude_config_dir_v1`. The Ghostty-surface environment path is not relied on, because nothing has verified it reaches a pane on a running tmux server.
3. Schema v14, label "Claude account slot per session": `ALTER TABLE sessions ADD COLUMN claude_config_dir TEXT` and `ALTER TABLE sessions ADD COLUMN account_slot_pinned INTEGER NOT NULL DEFAULT 0` (the pin is consumed by L6; adding both columns here keeps one migration per program). Persist from the launch spec; read back on relaunch and restore.
4. Restore and relaunch keep the recorded slot. When the recorded slot is missing from the registry, fall back to slot 1 and log it; L5 replaces that fallback with the router.
5. Board workers export the slot the same way as ordinary sessions.
6. Roster badge: the slot's e-mail from `usage/slots.json`, or "slot N" until the probe has reported. New Session sheet: a slot picker defaulting to slot 1 until L5 lands.
7. Live verification on a Holy-launched slot 2 session: `tmux show-environment` for the pane shows `CLAUDE_CONFIG_DIR`; the guard and status-line receipts from L3 carry slot 2; `/status` in the session shows slot 2's account.

### Acceptance

1. Tests pass, including a migration test from a copy of a v13 database.
2. A Holy-launched slot 2 session shows slot 2's account; a crash restore of it comes back on slot 2; a board worker launched on slot 2 reports slot 2 in its session file.
3. Sessions launched without a slot behave exactly as before.

### Verification and return

Focused tests, install, launch by path, Erik reviews the badge and the sheet. Receipts in `.dev/`. Seal, commit with `Manna: mn-908308`, `done`. L5 is released together with L3.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-908308`.
4. Commit with `Manna: mn-908308` and run `agent-do manna done mn-908308` only after the work is verified.
