---
workflow: 2
manna: mn-21f123
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 6] Cut local control consumers over and remove superseded paths'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:55c223d46a852c217783a58ef4f980acff7da7f96acb0b13fef8c35f69c64928
---

# Handoff: [HOST LINK][PHASE 6] Cut local control consumers over and remove superseded paths

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-21f123
```

## Scope

[HOST LINK][PHASE 6] Cut local control consumers over and remove superseded paths

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 11-14, 16.1-16.3, 17.3, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-4cc6d8`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. Move local consumers to the shared helper/transport contract and run every consumer's existing semantics through both local and SSH adapters. Inventory direct process execution, injected managers, nested mirror calls, and raw SSH construction across the current production tree.

2. Remove only superseded control wrappers, slots, diagnostics, inspectors, and admission logic whose last consumer has migrated and whose successor safety behavior is tested. Preserve destination/trust validation, safe argv, private filesystem ownership, journal producer paths, identity checks, fair scheduling, and component diagnostics.

3. This control-cleanup branch depends on P4 and may proceed independently of P5. Pane wrappers/admission stay until P5 is accepted; their removal belongs to P5, so P6 must not wait on or silently implement the pool.

4. Enforce a source check forbidding new consumer-built control SSH outside the owning transport adapter. Document explicit phase rollback preserving existing database readability, tmux registers, journals, and live attachments.

### Acceptance

1. T16 and all relevant transport, admission, monitor/mirror, discovery/convergence, metadata/lifecycle/restore, Board, bridge and Archive suites pass on the pinned build with actual executed counts.

2. The complete source ownership scan accounts for every baseline caller plus later additions. No consumer can fall back to the old per-request control transport; no load-bearing journal or identity responsibility is deleted.

3. Current canonical build-contract, formatting/lint and applicable compilation checks pass. Report executed tests separately from build-for-testing; keep live app-hosted runs within a coordinated window.

### Verification and return

Acceptance scenarios: T16. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-21f123`.
4. Commit with `Manna: mn-21f123` and run `agent-do manna done mn-21f123` only after the work is verified.
