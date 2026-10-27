---
workflow: 2
manna: mn-3c29e6
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L2] field check: sign slots 2-4 in from the MacBook and prove isolation'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:684dcd4910a8d771b8f2c152d1b8fc92d528e52f2201a6c9da15cf474987bd61
---

# Handoff: [ACCOUNTS][L2] field check: sign slots 2-4 in from the MacBook and prove isolation

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-3c29e6
```

## Scope

[ACCOUNTS][L2] field check: sign slots 2-4 in from the MacBook and prove isolation

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Who

Erik only. Nothing here is automated; the point is that the browser authorization happens once per account, from wherever Erik is.

### Steps

1. For each of slots 2, 3 and 4, from an SSH terminal on the MacBook: run the command `scripts/holy-claude-account-slot.sh login <index>` prints, which is `CLAUDE_CONFIG_DIR=$HOME/.claude-<index> claude auth login`. Open the printed URL in the MacBook browser, authorize the account meant for that slot, paste the code back when prompted. One account per slot, never the same account twice.
2. Run `scripts/holy-claude-account-slot.sh status`. Expected: four slots, four different e-mails.
3. Start a plain session under slot 2 (`CLAUDE_CONFIG_DIR=$HOME/.claude-2 claude` in any project), send one message, run `/status`. In a plain `claude` session (slot 1) run `/status`. Expected: different accounts, and the slot 1 session unchanged by the slot 2 login.
4. After the slot 2 session has answered, `ls -l ~/.claude-2/settings.json`. Expected: still a symlink.

### Record

Write `.dev/claude-account-slots-2026-10.md` with the slot-to-e-mail table, the `/status` outputs with tokens absent (they are not shown by `/status`), and the symlink listing. No token, code, or URL goes in the record.

### What a failure means

Two slots showing the same e-mail after separate logins means `CLAUDE_CONFIG_DIR` did not select the keychain item; stop and file an item against L1. A `settings.json` that became a plain file means plan section 7 risk 1 is live; file an item before L3 or L4 proceed.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-3c29e6`.
4. Commit with `Manna: mn-3c29e6` and run `agent-do manna done mn-3c29e6` only after the work is verified.
