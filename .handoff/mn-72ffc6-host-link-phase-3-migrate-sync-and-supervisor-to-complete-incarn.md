---
workflow: 2
manna: mn-72ffc6
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:b10ccb66e99c6b728fd7fec338ebb15d482fff714aa2e3919a759de6a5263c24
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10 (I3-I4, I6-I7), 13, 16-17, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-fc9773`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. Adapt Sync/convergence and supervisor liveness to shared per-socket coverage, exact identity, generation, and server incarnation. Keep provenance, session recovery, and metadata completeness semantics intact.

2. Remove broad error-to-empty conversion at the new authority boundary. Inaccessible/missing sockets, exit 1, partial enrichment, stale epochs, or a stopped server retain unknown/stale rows rather than authorize archive, kill, or automatic duplicate creation.

3. Preserve the existing complete-discovery meaning of remote_hosts.last_discovered_at. Exercise complete and partial Sync, duplicate names across sockets, name reuse, rename during census, and lost/late results. This phase does not introduce new mutation support.

### Acceptance

1. T4/T5 and applicable T7 identity/lost-result cases pass, with complete and partial Sync receipts and no false removal or wrong-target reconciliation.

2. Supervisor and Sync consume the same current evidence without independent SSH probes. Complete and stale states remain visibly distinct.

3. The inventory field item mn-b6f422 remains separately pending until its installed-host evidence is accepted; a fixture or partial snapshot cannot close it.

### Verification and return

Acceptance scenarios: T4, T5, T7. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-72ffc6`.
4. Commit with `Manna: mn-72ffc6` and run `agent-do manna done mn-72ffc6` only after the work is verified.
