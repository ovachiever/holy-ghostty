---
workflow: 2
manna: mn-771d20
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L5][ROUTER] Least-used slot for every new session'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:c9e0955e6915cc23f286a5ffd1f26c30d7a2cb0a442b469209eccccc384fc5f6
---

# Handoff: [ACCOUNTS][L5][ROUTER] Least-used slot for every new session

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-771d20
```

## Scope

[ACCOUNTS][L5][ROUTER] Least-used slot for every new session

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Owned paths

New `macos/Sources/HolyGhostty/Claude/HolyClaudeAccountRouter.swift`, `Workspace/HolyWorkspaceStore+ClaudeUsage.swift`, the session-create path in `Workspace/HolyWorkspaceStore.swift`, the spawn gate in `Board/HolyMannaBoardStore.swift`, and tests.

### Deliverables

1. `HolyClaudeAccountRouter`: a pure function from the live slot view (`usage/slots.json`) to a slot. Eligible: signed in, present in the registry, below the critical tier. Order: lowest `weekly_all` percent, then lowest 5h percent, then lowest index (plan section 3). When no slot is eligible the router returns slot 1 together with a reason, and every caller shows that reason; a silent default is a defect.
2. New Session sheet preselects the router's pick and lets Erik override it.
3. Board spawns and restore-of-a-missing-slot use the router.
4. Tests: table-driven over fixtures covering ties at each level, a signed-out slot, a critical slot, a slot missing from the registry, and a stale or missing live view.

### Acceptance

1. With two signed-in slots at different weekly percents, a new Holy session lands on the lower one, confirmed by `/status` in the launched session.
2. When the lower slot is at the critical tier, the other wins; when both are, slot 1 is chosen with the reason visible in the sheet.
3. Tiers come from `holy.claudeUsage.*`; the router introduces no number.

### Verification and return

Focused tests, install, launch by path, Erik reviews the sheet. Receipts in `.dev/`. Seal, commit with `Manna: mn-771d20`, `done`. L6 and L8 depend on this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-771d20`.
4. Commit with `Manna: mn-771d20` and run `agent-do manna done mn-771d20` only after the work is verified.
