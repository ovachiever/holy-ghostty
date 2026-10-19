---
workflow: 2
manna: mn-fc9773
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 2] Migrate remote monitoring while preserving host journal truth'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:b44c5aadad01a5a0d56549732eacbc924792a15b6823f41e16cf08f91d4dcfab
---

# Handoff: [HOST LINK][PHASE 2] Migrate remote monitoring while preserving host journal truth

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-fc9773
```

## Scope

[HOST LINK][PHASE 2] Migrate remote monitoring while preserving host journal truth

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10 (I7-I8), 12, 13.3-13.5, 14, 16-17, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-26dc3e`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. Move remote register observation and attention updates onto the shared link. Preserve every existing register wire format, seen/finish/prompt/harness identity rule, and unanswered-question behavior.

2. Reuse or extract HolyHostStateMirror responsibilities into a bounded, coalesced journal worker: the same database path, busy timeout, BEGIN IMMEDIATE, newer-event comparison, and missing-only conditional restore. Keep independent producer hook/launch writes while viewers are disconnected.

3. Separate journal lag from core observation freshness. Exercise two viewers/helpers, independent hook writes, delayed/equal-stamp conflicts, SQLite locks, and clear/re-attach. Remove the old remote monitor polling only after the successor owns these duties; never run dual production journal authorities.

### Acceptance

1. T8/T10/T11 pass with two real helper/viewer instances and the producer path, including locked/unavailable journals and restore after test server loss.

2. No extra remote SSH polling channels remain for migrated monitoring; core observation stays responsive during journal contention and journal failure is visible.

3. Host-owned events survive viewer disconnect and missing-register restoration. No newer event is overwritten, unanswered attention cleared, or session killed by journal failure.

### Verification and return

Acceptance scenarios: T8, T10, T11. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-fc9773`.
4. Commit with `Manna: mn-fc9773` and run `agent-do manna done mn-fc9773` only after the work is verified.
