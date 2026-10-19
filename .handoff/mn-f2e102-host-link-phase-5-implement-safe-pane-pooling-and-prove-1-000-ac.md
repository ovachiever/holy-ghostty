---
workflow: 2
manna: mn-f2e102
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 5] Implement safe pane pooling and prove 1,000 actual attachments'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:90204b4bc093be4d0a514744f430c55091c081bfb3cd493a0ab5a16f8a8e624a
---

# Handoff: [HOST LINK][PHASE 5] Implement safe pane pooling and prove 1,000 actual attachments

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-f2e102
```

## Scope

[HOST LINK][PHASE 5] Implement safe pane pooling and prove 1,000 actual attachments

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10 (I1, I5, I9-I10), 15, 16.2-16.3, 17, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-4cc6d8`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. After P0 proves the installed-client feedback seam and P4 separates creation from attachment, implement pane-only master ownership, reservation/lease accounting, explicit launch stages, fair paced opens, adaptive allocation, and per-route circuit breaking.

2. Treat generic channel rejection as evidence, not a measured capacity. Fence a suspect master, preserve existing attachments, and permit one controlled fresh-master attempt for a proven not-started attachment. A fresh rejection stops expansion.

3. Drain without rebalancing active panes. Retire only exact owned masters with proven zero active, pending, uncertain leases and attached channels. Never adopt, unlink, kill, or close unknown/busy masters during migration or rollback.

4. Remove the fixed total surface cap only with bounded scheduling in place. Preserve renderer input, resize, signals, PTY and exit behavior, and pane keepalive policy. The control link and the pool remain separate rollback units.

### Acceptance

1. T13/T14 pass on supported client versions with isolated MaxSessions values 1, 10, and 110; T15 verifies independent channel/lease accounting. Existing panes remain usable throughout rejection and drain faults.

2. T13 opens 1,000/1,000 actual lightweight remote terminal attachments from one batch with no manual Retry or lost row. Record exact surfaces, masters, FD/PTY and renderer resource use; meet warm first-attach p95 <= 3 s, cold <= 8 s, batch <= 180 s on the declared certified pair.

3. Resource exhaustion is a failed acceptance with the exact limiting resource, never a partial pass or substituted model-row test. If P5 remains unaccepted, control-link phases may land but the 1,000-attachment product requirement stays open.

### Verification and return

Acceptance scenarios: T13, T14, T15. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-f2e102`.
4. Commit with `Manna: mn-f2e102` and run `agent-do manna done mn-f2e102` only after the work is verified.
