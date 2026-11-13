---
workflow: 2
manna: mn-2bd929
track: null
source: null
base_commit: 984900563213c275062c54b22588b16ca97ed5b5
scope: 'field check: fast scrolling in Session Restore no longer freezes Holy (984900563)'
inputs: []
binding: sha256:c1625df19feb0bdf78bd27a7d7583620f47fb4f36228ba6dc57ee6b725ee31f7
---

# Handoff: field check: fast scrolling in Session Restore no longer freezes Holy (984900563)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-2bd929
```

## Scope

field check: fast scrolling in Session Restore no longer freezes Holy (984900563)

## Inputs

- None declared.

## Work order

Erik only. Open Session Restore on the build installed 2026-11-12 22:52 and scroll the full list fast, including the older section expanded. Pass: no beachball. The freeze was captured once (hang report holy-ghostty_2026-11-12-224019, 41 s in SwiftUI layout) and fixed by giving the sheet a stated ideal size in mn-27b00f; the fix is proven by a sizing measurement, not by reproducing the hang. A failure is a new item with a fresh sample of the hung process.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-2bd929`.
4. Commit with `Manna: mn-2bd929` and run `agent-do manna done mn-2bd929` only after the work is verified.
