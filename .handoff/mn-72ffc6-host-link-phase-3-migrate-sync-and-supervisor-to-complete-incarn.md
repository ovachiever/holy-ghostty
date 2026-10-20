---
workflow: 2
manna: mn-72ffc6
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:25edc523c8b29c005f1dae64b451315cba448fabf7c2a68d531f3e9d10f32ed9
---

# Handoff: [HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-72ffc6
```

## Scope

[HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-fc9773`. Verify canonical state and do not steal a claim.

### Deliverables

1. Adapt Sync/convergence and supervisor liveness to shared per-socket coverage, exact identity, generation, and server incarnation. Keep provenance, session recovery, and metadata completeness semantics intact.

2. Preserve the current-code false-empty correction tracked independently as mn-92f3fc and carry its regressions into the new authority boundary. Inaccessible/missing sockets, exit 1, partial enrichment, stale epochs, invalid output or a stopped server retain unknown/stale rows rather than authorize archive, kill or duplicate creation. That standalone repair does not wait for this migration. Each incomplete result names its actual cause; only verified current absence of the intended namespace can authorize removal.

3. Preserve the existing complete-discovery meaning of remote_hosts.last_discovered_at. Exercise complete and partial Sync, duplicate names across sockets, name reuse, rename during census, and lost/late results. This phase does not introduce new mutation support.

### Acceptance

1. T4/T5 and applicable T7 identity/lost-result cases pass, with complete and partial Sync receipts and no false removal or wrong-target reconciliation.

2. Supervisor and Sync consume the same current evidence without independent SSH probes. Complete and stale states remain visibly distinct.

3. The inventory field item mn-b6f422 remains separately pending until its installed-host evidence is accepted; a fixture or partial snapshot cannot close it.

### Verification and return

Applicable scenarios: T4, T5, T7. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-72ffc6`.
4. Commit with `Manna: mn-72ffc6` and run `agent-do manna done mn-72ffc6` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.
