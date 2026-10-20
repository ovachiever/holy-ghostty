---
workflow: 2
manna: mn-fd3980
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 0] Prove contracts, cleanup evidence, and runtime feasibility'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
binding: sha256:433319125c32ebf6be4d772d60e8cfe305c28e895d1afa770176ad85f5c63dd8
---

# Handoff: [HOST LINK][PHASE 0] Prove contracts, cleanup evidence, and runtime feasibility

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-fd3980
```

## Scope

[HOST LINK][PHASE 0] Prove contracts, cleanup evidence, and runtime feasibility

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only

## Work order

### Authority

Do not implement or execute application tests until approval item mn-cdfbf4 closes with the focused independent delta receipt and Erik's explicit ratification/implementation go, and all blockers below are satisfied. This documentation revision is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the spec's coordinated window.

### Inputs and dependencies

Canonical R2 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-15, 16.1-16.2, 17.1-17.4, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit/authorship record: `mn-8bb8f7`. Supplied independent review and R2 dispositions: spec section 18.1. Parent: `mn-c9746b`.

Prerequisites: `mn-cdfbf4`. Verify current canonical state and the accepted spec pin before claiming; do not steal a claim.

### Deliverables

1. After G0 closes, pin both hosts' actual OS/OpenSSH/tmux/Python paths and versions, helper inputs, and effective isolated-test policies. Inventory all current and indirect callers and classify authority, identity, retry, cancellation and persistence duties. Reconcile the audited 17-call-site baseline against current source. Produce the section 12.3 policy register: classify every numeric value, identify its source or derivation and named reason, units/scope, overflow behavior and validation receipt. No unexplained default or total snapshot-byte cap is allowed.

2. Build an isolated SSH/tmux fixture with owned account/service, keys, known-hosts, sockets, journal, app databases, and PID manifest under .dev/. Reproduce the old cancellation boundaries with client channel evidence, server DEBUG3 allocation/release logs, process trees, and FD baselines. Preserve an unproven result if the original defect cannot be reproduced.

3. Prove the lossless tmux field codec with real tmux bytes, bootstrap/source-boundary buffering, Python 3.9 compatibility, and the installed-client pane launch-status seam. Distinguish process spawn, channel acceptance, attach preparation, exact attached client identity, and termination without changing renderer behavior.

4. Freeze executable T1/T6/T9 fixtures and the ownership/cleanup contract. Control bounds and defaults must be concrete and validated before P1 enables remote Hosts; select pane-specific values before P5. Prove control cleanup cannot reach user terminals or hosted processes. Record baseline timing/memory for later target selection without inventing release ceilings. No T2-S marathon or full installed-fleet certification belongs to this gate. A failed required feasibility prerequisite returns to the spec; no custom mux client, daemon, auto-install or legacy fallback is allowed.

### Acceptance

1. Version and namespace manifests, complete operation inventory, codec/bootstrap and minimum-runtime results, pane-status seam evidence, and the justified control-policy register are linked from this handoff. Every required bound/default has a reason and boundary or measurement receipt; missing safety bounds cannot be replaced by unbounded operation.

2. T1/T6/T9 fixtures execute on isolated resources and distinguish measured cleanup behavior from incident hypotheses. Zero user tmux objects or live pane masters are changed.

3. Review the feasibility report before P1 starts. If a required seam or safety invariant fails, leave the phase open; do not waive it by lowering denominators or changing architecture without reviewed specification changes.

### Verification and return

Acceptance scenarios: T1, T6, T9. Section 17's explicit -E/-S split controls test placement: focused safety cases are early; sustained/full-scale certification is P7. The full scenario definitions and section 12.3 policy authority remain binding. Save receipts under `.dev/`; record exact source/build/helper digests, commands, actual executed test counts, denominators, failures and uncertainty. Update and seal this canonical handoff; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-fd3980`.
4. Commit with `Manna: mn-fd3980` and run `agent-do manna done mn-fd3980` only after the work is verified.

## R2 review propagation

- Refreshed to specification commit `e04fee411ba48e9764b04a3fb5083dd75492c149` and digest `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1` after the supplied independent review.
- Scope and acceptance above replace the earlier unmeasured-budget and early-certification wording. Current blockers, ownership and lifecycle status were preserved.
- This is a documentation update. No application test, implementation result, independent delta approval or human ratification is claimed.
