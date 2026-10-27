---
workflow: 2
manna: mn-981fe7
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L8] field check: a week with no browser prompt'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:8e7b94a6152bcbf5ad343df0c7bf0538b8a742dcc635f58c1642c723dcc98ca7
---

# Handoff: [ACCOUNTS][L8] field check: a week with no browser prompt

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-981fe7
```

## Scope

[ACCOUNTS][L8] field check: a week with no browser prompt

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Who

Erik only, after L5 and L6 are installed.

### Over one week

1. No `/login` anywhere, on the Studio or over SSH.
2. The meter shows all four slots signed in and in use.
3. No "Not logged in" footer in any session.
4. Every move the mover made is listed in the roster's events; for each, whether the conversation continued and whether any out-of-transcript work was lost.

### Record

`.dev/claude-account-slots-week-<date>.md` with the four points above and the list of moves. A lost piece of work or a browser prompt during the week becomes its own item; nothing reopens.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-981fe7`.
4. Commit with `Manna: mn-981fe7` and run `agent-do manna done mn-981fe7` only after the work is verified.
