---
workflow: 2
manna: mn-1e5ad7
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L6][MOVER] Idle sessions leave a tired slot'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:d11f99cd2c88e0a2a0377592af09d0abfc399a1810d84bd87523015112abb56c
---

# Handoff: [ACCOUNTS][L6][MOVER] Idle sessions leave a tired slot

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-1e5ad7
```

## Scope

[ACCOUNTS][L6][MOVER] Idle sessions leave a tired slot

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Owned paths

New `macos/Sources/HolyGhostty/Claude/HolyClaudeAccountMover.swift`, `Events/HolySessionEvent.swift` (the event reason), the roster context menu entry for the pin, and tests. The pin column `account_slot_pinned` is added by L4.

### Deliverables

1. `HolyClaudeAccountMover` observes the live slot view through the existing usage monitor. When a slot reaches the restrain tier, candidates are that slot's Claude sessions whose hook lifecycle is `finished` or `idle`, never `working` or `needs-user`, and whose `account_slot_pinned` is 0.
2. For each candidate: ask the router for a destination; if it answers the same slot or slot 1 with a reason, do nothing and surface the reason. Otherwise respawn the pane with the resume command under the destination (`tmux respawn-pane -k` on the pane, `claude --resume <id>` built by `HolyRestoreCommandBuilder`), update `sessions.claude_config_dir`, and emit `session_relaunched` with reason `account_slot_move`, the source slot and the destination slot.
3. One move per session per activity cycle: a moved session is not moved again until a `working` lifecycle has been observed since the move. Ordinal, no timer.
4. A per-session pin in the roster context menu, persisted in `account_slot_pinned`, exempting the session from moves.

### Acceptance

1. In tests with a fixture slot view putting slot 2 at restrain: an idle slot 2 session is respawned under the router's pick with its session id preserved; a working session, a needs-user session and a pinned session are untouched; the event row exists with both slots.
2. Live: with `holy.claudeUsage.restrainPercent` temporarily lowered through `defaults write` so the current slot counts as restrained, an idle session moves and continues its conversation on the new slot; the default is restored afterwards and the restore is in the receipt.
3. Erik accepted the cold-cache re-read and the loss of out-of-transcript work (plan section 1); the handoff does not re-litigate it.

### Verification and return

Focused tests, install, launch by path, Erik watches one move. Receipts in `.dev/`. Seal, commit with `Manna: mn-1e5ad7`, `done`.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-1e5ad7`.
4. Commit with `Manna: mn-1e5ad7` and run `agent-do manna done mn-1e5ad7` only after the work is verified.
