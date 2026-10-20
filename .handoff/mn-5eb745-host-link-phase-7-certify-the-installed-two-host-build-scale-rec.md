---
workflow: 2
manna: mn-5eb745
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 7] Certify the installed two-host build, scale, recovery, and soak'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
binding: sha256:bfb8d719994d3344381177c58d8d8a2815854a26b880c35e5b4ff76a967b9981
---

# Handoff: [HOST LINK][PHASE 7] Certify the installed two-host build, scale, recovery, and soak

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-5eb745
```

## Scope

[HOST LINK][PHASE 7] Certify the installed two-host build, scale, recovery, and soak

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only

## Work order

### Authority

Do not implement or execute application tests until approval item mn-cdfbf4 closes with the focused independent delta receipt and Erik's explicit ratification/implementation go, and all blockers below are satisfied. This documentation revision is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the spec's coordinated window.

### Inputs and dependencies

Canonical R2 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10, 12.3, 15, 16.2, 17, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit/authorship record: `mn-8bb8f7`. Supplied independent review and R2 dispositions: spec section 18.1. Parent: `mn-c9746b`.

Prerequisites: `mn-f2e102`, `mn-21f123`, `mn-b6f422`, `mn-ffc2a4`. Verify current canonical state and the accepted spec pin before claiming; do not steal a claim.

### Deliverables

1. Before the final run, publish and review the section 17 certification target card: declared source/build/helper revision, hardware/runtime, comparable baseline, reason for each additional latency/RSS/CPU target, and exact measurement/workload. Do not certify without this card or silently loosen it after a failure. In a coordinated installed-app window, confirm earlier focused safety receipts still apply to the certified revision, then execute T2-S's 100,000 cycles separately at 1/100/1,000 real sessions and T3-S's 100 recovery cycles.

2. Run real control traffic, client sleep/wake, route interruption, helper failure, and recovery using owned fault targets. Preserve the user's live session set. A missing permission/window is a pending acceptance, not permission for alternate launch paths or destructive tests.

3. Execute T12's exact real inventory fixture (1,000 sessions, 4,000 panes, 100 repositories, two viewers, concurrent 16 MiB Archive pages and Board work) separately from T13-S's 1,000 actual terminal attachments under lab MaxSessions 1/10/110. Measure the inherited freshness objective, the justified target card, resource conservation and complete membership. Never substitute generated rows, lower workload denominators, or apply the withdrawn snapshot/RSS ceilings.

4. Run T18 for seven days including idle/active load, disconnects and at least 10,000 cancellations. Preserve raw bounded evidence, distributions, accounting equations, independent server/channel measurements, and injected versus unexpected failures.

5. Link the accepted receipts for mn-b6f422 and mn-ffc2a4 without auto-closing or rewriting those existing items. Their prior-fix checks supplement, and cannot substitute for, new-link acceptance on the certified build. Publish the consolidated release acceptance report.

### Acceptance

1. All T1-T18 families, including T2-S/T3-S/T13-S, have applicable source/build/runtime/ownership receipts. T12 has complete core membership, zero healthy-fixture core failures, the inherited state-to-UI p95 <= 2 s objective over >= 10,000 changes, and measured p99/snapshot latency and resources against the justified target card. T13-S achieves 1,000/1,000 actual attachments with no manual Retry or dropped row. No unexplained absolute memory or total snapshot limit is an acceptance requirement.

2. T18 shows zero unexpected user-visible channel-open failures, no stranded requests or session loss, and no retained resource-growth trend after steady state. Injected faults recover as specified and remain separately counted.

3. Both existing field checks are accepted with their own installed receipts. Any failing budget, missing executed test, short soak, or reduced denominator leaves this phase and the parent open. Only completed installed acceptance permits a production-ready claim.

### Verification and return

Acceptance scenarios: T1, T2-S, T3-S, T4, T5, T6, T7, T8, T9, T10, T11, T12, T13-S, T14, T15, T16, T17, T18. Section 17's explicit -E/-S split controls test placement: focused safety cases are early; sustained/full-scale certification is P7. The full scenario definitions and section 12.3 policy authority remain binding. Save receipts under `.dev/`; record exact source/build/helper digests, commands, actual executed test counts, denominators, failures and uncertainty. Update and seal this canonical handoff; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-5eb745`.
4. Commit with `Manna: mn-5eb745` and run `agent-do manna done mn-5eb745` only after the work is verified.

## R2 review propagation

- Refreshed to specification commit `e04fee411ba48e9764b04a3fb5083dd75492c149` and digest `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1` after the supplied independent review.
- Scope and acceptance above replace the earlier unmeasured-budget and early-certification wording. Current blockers, ownership and lifecycle status were preserved.
- This is a documentation update. No application test, implementation result, independent delta approval or human ratification is claimed.
