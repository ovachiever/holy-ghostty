---
workflow: 2
manna: mn-79f8ce
track: null
source: null
base_commit: beaa3dd7ab241932f4d0be0555d0b2df10a1999d
scope: 'Usage guard: percent-only tiers, no time-to-cap projection'
inputs: []
binding: sha256:da2734ea64a6e8451414dc6579dcd05a7755828cd9ba5d9e5b4b357816ef422d
---

# Handoff: Usage guard: percent-only tiers, no time-to-cap projection

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-79f8ce
```

## Scope

Usage guard: percent-only tiers, no time-to-cap projection

## Inputs

- None declared.

## Work order

The guard hook escalated a session at 2% of its 5h window to 'wrap up NOW' because a six-hour-old burn-rate ETA had passed (transcript 2026-10-08 17:45:46 CDT, the-point-revision 43fe35ff). Remove the burn-rate projection everywhere (probe, guard, Swift evaluator, meter sheet, docs); ignore machine-wide windows whose reset time has passed; 95% stays the only pause trigger.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-79f8ce`.
4. Commit with `Manna: mn-79f8ce` and run `agent-do manna done mn-79f8ce` only after the work is verified.
