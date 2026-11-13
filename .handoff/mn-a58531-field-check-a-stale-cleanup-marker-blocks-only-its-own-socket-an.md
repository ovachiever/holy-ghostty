---
workflow: 2
manna: mn-a58531
track: null
source: mn-4bce42 handoff, coordinated acceptance section
base_commit: 984900563213c275062c54b22588b16ca97ed5b5
scope: 'field check: a stale cleanup marker blocks only its own socket and unlocks from Hosts (owner: Erik; mn-4bce42)'
inputs:
- mn-4bce42 handoff, coordinated acceptance section
binding: sha256:5f796c39c5c37096e68e3133e5f1b3ee2431a69b920acc985c233888aee379c7
---

# Handoff: field check: a stale cleanup marker blocks only its own socket and unlocks from Hosts (owner: Erik; mn-4bce42)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-a58531
```

## Scope

field check: a stale cleanup marker blocks only its own socket and unlocks from Hosts (owner: Erik; mn-4bce42)

## Inputs

- mn-4bce42 handoff, coordinated acceptance section

## Work order

Acceptance only Erik can perform for mn-4bce42 (76bbf1d21, correction 8ff28eb27). Steps, after installing current main on the MacBook: launch on the MacBook against the Studio with a stale cleanup marker present for one socket. Pass conditions: (1) only that socket's launches are refused, other launches proceed; (2) the refusal text says the helper runs from memory and names Hosts > Cleanup Blocks > Unlock, with no placeholder command; (3) Unlock clears the block and writes a record to ~/.holy-host-link/cleanup-journal.jsonl. A failed step is a new item citing mn-4bce42.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-a58531`.
4. Commit with `Manna: mn-a58531` and run `agent-do manna done mn-a58531` only after the work is verified.
