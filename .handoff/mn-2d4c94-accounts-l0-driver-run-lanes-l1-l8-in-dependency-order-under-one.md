---
workflow: 2
manna: mn-2d4c94
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 85aacd13c5ab2026179aa2ad66d7b24058443b3e
scope: '[ACCOUNTS][L0][DRIVER] Run lanes L1-L8 in dependency order under one claim'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:2aef626c9aacb01bb794038667a474e287c95cd5bb69616199412e31fc2969b5
---

# Handoff: [ACCOUNTS][L0][DRIVER] Run lanes L1-L8 in dependency order under one claim

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-2d4c94
```

## Scope

[ACCOUNTS][L0][DRIVER] Run lanes L1-L8 in dependency order under one claim

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1) and asked on 2026-10-28 for one item that carries all eight lanes, so a single agent can take the whole program. Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Standing rules apply in full: nothing is guessed, every quantity names its authority, no push, stage by exact path, never `git add -A`, never commit a secret, never write a keychain item, never touch `~/.claude-1m`. The one schema change in the program (v14, in L4) was ratified with the plan (section 4, row L4), so the ask-first rule for schema changes is satisfied for that migration and for no other.

### What this item is

A driver. It owns no code path. While a lane is claimed, the driver holds that lane's owned paths and nothing else; between lanes it holds only this file. Each lane keeps its own handoff, acceptance and trailer; this file adds the order, the ritual, and the stops. The lane handoff path is on the board: `agent-do manna show <id>` prints it as `prompt:`. Never rely on the filename, which `agent-do manna sync` may renumber.

### Order

The board blockers are the dependency graph. Work it in this sequence:

1. **L1 `mn-297036`** (slot folders script). Keystone; claimable now. Its `done` releases L2, L3, L4 and L7.
2. **Hand L2 `mn-3c29e6` to Erik at once.** It is his field check (sign slots 2-4 in from the MacBook). In the reply that closes L1, give him the exact commands `scripts/holy-claude-account-slot.sh login 2`, `login 3` and `login 4` print, the `status` command, and the four steps from the L2 handoff, between `---` lines. Do not wait for him; continue.
3. **L3 `mn-e98cb8`** (probe, guard, meter) and **L4 `mn-908308`** (sessions carry a slot). Either order; serial by default. They may run concurrently through two workers that each hold their own lane claim, because their owned paths are disjoint. Before claiming L4, run `agent-do coord peers --writers` and `agent-do coord status`: `Restore/*` is also touched by the Host Link phases, and a path under a live foreign claim is never edited. Build and unit-verify both before L2 lands if L2 is still open. Each lane's acceptance names checks that need a signed-in slot 2 (L3 acceptance 2, L4 acceptance 2); those run after L2 is `done`, and neither lane closes until they pass.
4. **L5 `mn-771d20`** (router) after L2, L3 and L4 are `done`. The L2 blocker was added on 2026-10-28 because L5's live acceptance needs two signed-in slots.
5. **L6 `mn-1e5ad7`** (mover) after L5.
6. **L7 `mn-b0a08f`** (archive) any time after L1, once `macos/Sources/HolyGhostty/Archive/HolyArchiveProviders.swift` and `Archive/HolyArchiveFederation.swift` carry no uncommitted edits (`git status --short macos/Sources/HolyGhostty/Archive`) and no live foreign claim. On 2026-10-28 08:55 those two files were clean while three other Archive files held the codex session's uncommitted work. Default position: after L6. Take it earlier whenever the driver is waiting on Erik for L2 with L3 and L4 built.
7. **L8 `mn-981fe7`** is Erik's week-long field check, released when L5 and L6 are `done`. The driver never claims it. In the reply that closes L6, give Erik the four points to watch and the record path from the L8 handoff, between `---` lines.

### The ritual for every lane the driver works

1. `agent-do manna claim <id>`, then `agent-do manna show <id>`, then read the lane handoff in full.
2. `agent-do coord focus set "<lane title>" --path <each owned path>`; `agent-do coord claim <path> --reason "<id>"` for every path another program also touches (`Restore/*`, `Archive/*`).
3. Build the numbered deliverables. Run the lane's tests. Write the receipts the lane names under `.dev/`.
4. Swift lanes (L3, L4, L5, L6, L7) end with `scripts/install-holy-ghostty.sh` and `open /Applications/Holy\ Ghostty.app` by path. Close on receipts: the lane is `done` when its acceptance passes and the trailer commit exists; Erik's review of the installed app comes after, never as a hold.
5. If the lane handoff changed, `agent-do manna handoff seal <id>`. Stage the lane's owned paths by exact path; commit with the `Manna: <id>` trailer; `agent-do manna done <id>` and note what it reports as `released`.
6. Append one row to Progress below, `agent-do manna handoff seal mn-2d4c94`, stage this file and `.manna/issues.jsonl` by path, commit with `Manna: mn-2d4c94`.
7. Return coord focus to this item (`--path .handoff`) until the next claim.

### After a context reset

The board is canonical. Run `agent-do manna show` on the nine ids above, read Progress, and continue from the first lane that is not `done`. Never redo a lane the board shows `done`; never trust memory over the board.

### Stops

Stop and report instead of proceeding when:

- L2 is still open, L3 and L4 are built and unit-verified, and L7 is `done` or unavailable. Say exactly which live checks wait on L2.
- `agent-do coord interrupts` shows contention on a lane path. Split ownership or isolate; never edit through it.
- A lane needs a number with no authority in plan section 5. Name the number and what would supply it.
- A lane's acceptance cannot pass without a change outside its owned paths or outside the plan. Describe the change; do not make it.
- Anything would write a keychain item, copy a token, or touch `~/.claude-1m`.

A field check Erik fails becomes a new item on track `mn-0819fa`; nothing reopens.

### Done means

L1, L3, L4, L5, L6 and L7 are `done` on the board; L2 is `done` or open to Erik with its steps delivered; L8 is open with its watch list delivered; Progress below has a row per lane; this file is sealed and committed; `agent-do manna done mn-2d4c94`. Nothing is pushed.

### Progress

| Lane | Item | Status | Trailer commit | Date | Released |
|------|------|--------|----------------|------|----------|
| L1 | mn-297036 | | | | |
| L2 | mn-3c29e6 | handed to Erik on: | | | |
| L3 | mn-e98cb8 | | | | |
| L4 | mn-908308 | | | | |
| L5 | mn-771d20 | | | | |
| L6 | mn-1e5ad7 | | | | |
| L7 | mn-b0a08f | | | | |
| L8 | mn-981fe7 | watch list delivered on: | | | |

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-2d4c94`.
4. Commit with `Manna: mn-2d4c94` and run `agent-do manna done mn-2d4c94` only after the work is verified.
