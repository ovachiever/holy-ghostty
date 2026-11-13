---
workflow: 2
manna: mn-413a90
track: null
source: mn-eb80f7 handoff, live acceptance section
base_commit: 984900563213c275062c54b22588b16ca97ed5b5
scope: 'field check: title conflicts clear on both Macs after installing current main (owner: Erik; mn-eb80f7)'
inputs:
- mn-eb80f7 handoff, live acceptance section
binding: sha256:7691b6a8a54060e281aae38b5994c1af9d7b041c4017e74437fe5d4e25ea251e
---

# Handoff: field check: title conflicts clear on both Macs after installing current main (owner: Erik; mn-eb80f7)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-413a90
```

## Scope

field check: title conflicts clear on both Macs after installing current main (owner: Erik; mn-eb80f7)

## Inputs

- mn-eb80f7 handoff, live acceptance section

## Work order

Acceptance only Erik can perform for mn-eb80f7 (fix 7a92710c7, receipts afadeaca3). Steps: install a build of current main on the Studio and the MacBook. Pass conditions: (1) rows that showed 'Conflicting title edits. Local values kept.' clear without a manual rename once both Macs run the new build; (2) a newly launched session shows no such warning on either Mac; (3) a deliberate rename on one Mac appears on the other; (4) discovered titles such as 'Holy Ghostty' are not replaced by 'Shell N'. A failed step is a new item citing mn-eb80f7; nothing reopens.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-413a90`.
4. Commit with `Manna: mn-413a90` and run `agent-do manna done mn-413a90` only after the work is verified.
