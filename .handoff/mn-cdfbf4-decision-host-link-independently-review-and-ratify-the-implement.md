---
workflow: 2
manna: mn-cdfbf4
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[DECISION][HOST LINK] Independently review and ratify the implementation specification'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:6758b8fc2fe9fb47cff017294538a0e29472290a11fe00f43f19a811a6a5ecab
---

# Handoff: [DECISION][HOST LINK] Independently review and ratify the implementation specification

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-cdfbf4
```

## Scope

[DECISION][HOST LINK] Independently review and ratify the implementation specification

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Decision and documentation only. Independent review and Erik's explicit ratification/implementation go are outstanding. No code or live-system action is authorized by this work-order filing.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, especially 9.5 and 18, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: independent review and human decision; this is the first open gate. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. Obtain an independent review of the normative design, resolve blocking findings in the canonical spec, and record reviewer identity, source/build pins, findings, dispositions, and the final spec digest.

2. Ask Erik to ratify the Python runtime choice, protocol and ownership contracts, mutation accounting, pane-pool feedback seam, and quantitative acceptance budgets. Record an explicit implementation go with its exact scope and source. This item's creation and the completed design-audit item are not approval.

3. Keep the current request limited to work tracking. This decision item authorizes no implementation, fault injection, install, app launch, network change, or termination of live SSH/tmux sessions. Do not close it by agent inference.

### Acceptance

1. Independent review is attached to the canonical spec and every blocking finding has a documented disposition.

2. A durable receipt identifies Erik's explicit ratification and implementation authorization, the exact accepted spec revision/digest, and any conditions. If absent, keep this item open and P0 blocked.

3. Any revision affecting a phase is reflected in that phase's sealed handoff before dispatch. Live coordinated execution and separately reviewed schema changes remain subject to their own stated requirements.

### Verification and return

The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-cdfbf4`.
4. Commit with `Manna: mn-cdfbf4` and run `agent-do manna done mn-cdfbf4` only after the work is verified.
