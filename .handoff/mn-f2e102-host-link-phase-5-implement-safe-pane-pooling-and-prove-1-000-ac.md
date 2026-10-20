---
workflow: 2
manna: mn-f2e102
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 5] Implement safe pane pooling and attachment accounting'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:4684d00835a7aac872d3dfdb28aa381825e2cd262e1d207756d2432e22a39b69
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-4cc6d8`. Verify canonical state and do not steal a claim.

### Deliverables

1. Entry gate owned by P5: prove the installed-client pane launch-status seam on supported clients. Distinguish process spawn, channel acceptance, attach preparation, exact attached client identity and termination. A failed seam blocks pane pooling only, never earlier control-link work.

2. After P0 proves the installed-client feedback seam and P4 separates creation from attachment, implement pane-only master ownership, reservation/lease accounting, explicit launch stages, fair paced opens, adaptive allocation, and per-route circuit breaking.

3. Treat generic channel rejection as evidence, not a measured capacity. Fence a suspect master, preserve existing attachments, and permit one controlled fresh-master attempt for a proven not-started attachment. A fresh rejection stops expansion.

4. Drain without rebalancing active panes. Retire only exact owned masters with proven zero active, pending, uncertain leases and attached channels. Never adopt, unlink, kill, or close unknown/busy masters during migration or rollback.

5. Remove the fixed total surface cap only with bounded scheduling in place. Preserve renderer input, resize, signals, PTY and exit behavior, and pane keepalive policy. The control link and the pool remain separate rollback units.

### Acceptance

1. The pane launch-status seam is proven before enabling the pool. T13-E/T14 and relevant T15 accounting pass on supported clients with isolated MaxSessions 1 and 10, using enough real lightweight attachments to cross allocation, rejection, retry and drain boundaries. Existing panes remain usable, lease/channel accounting balances, and the opening policy has its section 12.3 rationale and test receipt.

2. No fixed total-pane admission ceiling, lost batch row, blind create retry or uncontrolled handshake burst remains. Preserve renderer input/resize/signals/exit, exact client identity and idle cleanup. Record timing and FD/PTY/renderer-memory baselines for the certification target card; do not use the withdrawn 3/8/180-second targets as gates.

3. P5 proves pool behavior, not the requested real-fleet capacity. The 1,000 actual attachments at MaxSessions 1/10/110 are T13-S work in P7. Keep that product requirement unaccepted until P7 passes; named resource exhaustion is a failed certification, never a partial pass or substituted model-row result.

### Verification and return

Applicable scenarios: T13-E, T14, T15. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-f2e102`.
4. Commit with `Manna: mn-f2e102` and run `agent-do manna done mn-f2e102` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.
