---
workflow: 2
manna: mn-fc9773
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 2] Migrate remote monitoring while preserving host journal truth'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
binding: sha256:ee519855686f6acf3ef0c12dd98c1e6055d8958a33f0d135f304464f2cc1610e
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only

## Work order

### Authority

Do not implement or execute application tests until approval item mn-cdfbf4 closes with the focused independent delta receipt and Erik's explicit ratification/implementation go, and all blockers below are satisfied. This documentation revision is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the spec's coordinated window.

### Inputs and dependencies

Canonical R2 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10 (I7-I8), 12, 13.3-13.5, 14, 16-17, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit/authorship record: `mn-8bb8f7`. Supplied independent review and R2 dispositions: spec section 18.1. Parent: `mn-c9746b`.

Prerequisites: `mn-26dc3e`. Verify current canonical state and the accepted spec pin before claiming; do not steal a claim.

### Deliverables

1. Move remote register observation and attention updates onto the shared link. Preserve every existing register wire format, seen/finish/prompt/harness identity rule, and unanswered-question behavior.

2. Reuse or extract HolyHostStateMirror responsibilities into a bounded, coalesced journal worker: the same database path, busy timeout, BEGIN IMMEDIATE, newer-event comparison, and missing-only conditional restore. Keep independent producer hook/launch writes while viewers are disconnected.

3. Separate journal lag from core observation freshness. Exercise two viewers/helpers, independent hook writes, delayed/equal-stamp conflicts, SQLite locks, and clear/re-attach. Remove the old remote monitor polling only after the successor owns these duties; never run dual production journal authorities.

### Acceptance

1. T8/T10/T11 pass with two real helper/viewer instances and the producer path, including locked/unavailable journals and restore after test server loss.

2. No extra remote SSH polling channels remain for migrated monitoring; core observation stays responsive during journal contention and journal failure is visible.

3. Host-owned events survive viewer disconnect and missing-register restoration. No newer event is overwritten, unanswered attention cleared, or session killed by journal failure.

### Verification and return

Acceptance scenarios: T8, T10, T11. Section 17's explicit -E/-S split controls test placement: focused safety cases are early; sustained/full-scale certification is P7. The full scenario definitions and section 12.3 policy authority remain binding. Save receipts under `.dev/`; record exact source/build/helper digests, commands, actual executed test counts, denominators, failures and uncertainty. Update and seal this canonical handoff; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-fc9773`.
4. Commit with `Manna: mn-fc9773` and run `agent-do manna done mn-fc9773` only after the work is verified.

## R2 review propagation

- Refreshed to specification commit `e04fee411ba48e9764b04a3fb5083dd75492c149` and digest `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1` after the supplied independent review.
- Scope and acceptance above replace the earlier unmeasured-budget and early-certification wording. Current blockers, ownership and lifecycle status were preserved.
- This is a documentation update. No application test, implementation result, independent delta approval or human ratification is claimed.
