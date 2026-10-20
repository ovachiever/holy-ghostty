---
workflow: 2
manna: mn-72ffc6
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
binding: sha256:e7dc6675aeb49bd2214da44d278acf75347291ab508121f25457e40673e2563c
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only

## Work order

### Authority

Do not implement or execute application tests until approval item mn-cdfbf4 closes with the focused independent delta receipt and Erik's explicit ratification/implementation go, and all blockers below are satisfied. This documentation revision is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the spec's coordinated window.

### Inputs and dependencies

Canonical R2 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10 (I3-I4, I6-I7), 13, 16-17, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit/authorship record: `mn-8bb8f7`. Supplied independent review and R2 dispositions: spec section 18.1. Parent: `mn-c9746b`.

Prerequisites: `mn-fc9773`. Verify current canonical state and the accepted spec pin before claiming; do not steal a claim.

### Deliverables

1. Adapt Sync/convergence and supervisor liveness to shared per-socket coverage, exact identity, generation, and server incarnation. Keep provenance, session recovery, and metadata completeness semantics intact.

2. Preserve the current-code false-empty correction tracked independently as mn-92f3fc and carry its regressions into the new authority boundary. Inaccessible/missing sockets, exit 1, partial enrichment, stale epochs, invalid output or a stopped server retain unknown/stale rows rather than authorize archive, kill or duplicate creation. That standalone repair does not wait for this migration. Each incomplete result names its actual cause; only verified current absence of the intended namespace can authorize removal.

3. Preserve the existing complete-discovery meaning of remote_hosts.last_discovered_at. Exercise complete and partial Sync, duplicate names across sockets, name reuse, rename during census, and lost/late results. This phase does not introduce new mutation support.

### Acceptance

1. T4/T5 and applicable T7 identity/lost-result cases pass, with complete and partial Sync receipts and no false removal or wrong-target reconciliation.

2. Supervisor and Sync consume the same current evidence without independent SSH probes. Complete and stale states remain visibly distinct.

3. The inventory field item mn-b6f422 remains separately pending until its installed-host evidence is accepted; a fixture or partial snapshot cannot close it.

### Verification and return

Acceptance scenarios: T4, T5, T7. Section 17's explicit -E/-S split controls test placement: focused safety cases are early; sustained/full-scale certification is P7. The full scenario definitions and section 12.3 policy authority remain binding. Save receipts under `.dev/`; record exact source/build/helper digests, commands, actual executed test counts, denominators, failures and uncertainty. Update and seal this canonical handoff; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-72ffc6`.
4. Commit with `Manna: mn-72ffc6` and run `agent-do manna done mn-72ffc6` only after the work is verified.

## R2 review propagation

- Refreshed to specification commit `e04fee411ba48e9764b04a3fb5083dd75492c149` and digest `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1` after the supplied independent review.
- Scope and acceptance above replace the earlier unmeasured-budget and early-certification wording. Current blockers, ownership and lifecycle status were preserved.
- This is a documentation update. No application test, implementation result, independent delta approval or human ratification is claimed.
