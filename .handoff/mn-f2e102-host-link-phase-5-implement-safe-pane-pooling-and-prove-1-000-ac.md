---
workflow: 2
manna: mn-f2e102
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 5] Implement safe pane pooling and attachment accounting'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
binding: sha256:0eae0b51df4d851326299d3309789e8ad4f329ba2b0e60188f9b1a2b0755b1b2
---

# Handoff: [HOST LINK][PHASE 5] Implement safe pane pooling and attachment accounting

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-f2e102
```

## Scope

[HOST LINK][PHASE 5] Implement safe pane pooling and attachment accounting

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only

## Work order

### Authority

Do not implement or execute application tests until approval item mn-cdfbf4 closes with the focused independent delta receipt and Erik's explicit ratification/implementation go, and all blockers below are satisfied. This documentation revision is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the spec's coordinated window.

### Inputs and dependencies

Canonical R2 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10 (I1, I5, I9-I10), 15, 16.2-16.3, 17, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit/authorship record: `mn-8bb8f7`. Supplied independent review and R2 dispositions: spec section 18.1. Parent: `mn-c9746b`.

Prerequisites: `mn-4cc6d8`. Verify current canonical state and the accepted spec pin before claiming; do not steal a claim.

### Deliverables

1. After P0 proves the installed-client feedback seam and P4 separates creation from attachment, implement pane-only master ownership, reservation/lease accounting, explicit launch stages, fair paced opens, adaptive allocation, and per-route circuit breaking.

2. Treat generic channel rejection as evidence, not a measured capacity. Fence a suspect master, preserve existing attachments, and permit one controlled fresh-master attempt for a proven not-started attachment. A fresh rejection stops expansion.

3. Drain without rebalancing active panes. Retire only exact owned masters with proven zero active, pending, uncertain leases and attached channels. Never adopt, unlink, kill, or close unknown/busy masters during migration or rollback.

4. Remove the fixed total surface cap only with bounded scheduling in place. Preserve renderer input, resize, signals, PTY and exit behavior, and pane keepalive policy. The control link and the pool remain separate rollback units.

### Acceptance

1. T13-E/T14 and relevant T15 accounting pass on supported clients with isolated MaxSessions 1 and 10, using enough real lightweight attachments to cross allocation, rejection, retry and drain boundaries. Existing panes remain usable, lease/channel accounting balances, and the opening policy has its section 12.3 rationale and test receipt.

2. No fixed total-pane admission ceiling, lost batch row, blind create retry or uncontrolled handshake burst remains. Preserve renderer input/resize/signals/exit, exact client identity and idle cleanup. Record timing and FD/PTY/renderer-memory baselines for the certification target card; do not use the withdrawn 3/8/180-second targets as gates.

3. P5 proves pool behavior, not the requested real-fleet capacity. The 1,000 actual attachments at MaxSessions 1/10/110 are T13-S work in P7. Keep that product requirement unaccepted until P7 passes; named resource exhaustion is a failed certification, never a partial pass or substituted model-row result.

### Verification and return

Acceptance scenarios: T13-E, T14, T15. Section 17's explicit -E/-S split controls test placement: focused safety cases are early; sustained/full-scale certification is P7. The full scenario definitions and section 12.3 policy authority remain binding. Save receipts under `.dev/`; record exact source/build/helper digests, commands, actual executed test counts, denominators, failures and uncertainty. Update and seal this canonical handoff; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-f2e102`.
4. Commit with `Manna: mn-f2e102` and run `agent-do manna done mn-f2e102` only after the work is verified.

## R2 review propagation

- Refreshed to specification commit `e04fee411ba48e9764b04a3fb5083dd75492c149` and digest `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1` after the supplied independent review.
- Scope and acceptance above replace the earlier unmeasured-budget and early-certification wording. Current blockers, ownership and lifecycle status were preserved.
- This is a documentation update. No application test, implementation result, independent delta approval or human ratification is claimed.
