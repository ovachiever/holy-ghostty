---
workflow: 2
manna: mn-5eb745
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 7] Certify the installed two-host build, scale, recovery, and soak'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:c160bd053484f58be375378ed6f9dc14ff838e339fa2d73e3e105b109c1f799f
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-f2e102`, `mn-21f123`, `mn-b6f422`, `mn-ffc2a4`. Verify canonical state and do not steal a claim.

### Deliverables

1. Before the final run, publish and review the section 17 certification target card: declared source/build/helper revision, hardware/runtime, comparable baseline, reason for each additional latency/RSS/CPU target, and exact measurement/workload. Do not certify without this card or silently loosen it after a failure. In a coordinated installed-app window, confirm earlier focused safety receipts still apply to the certified revision, then execute T2-S's 100,000 cycles separately at 1/100/1,000 real sessions and T3-S's 100 recovery cycles.

2. Run real control traffic, client sleep/wake, route interruption, helper failure, and recovery using owned fault targets. Preserve the user's live session set. A missing permission/window is a pending acceptance, not permission for alternate launch paths or destructive tests.

3. Execute T12's exact real inventory fixture (1,000 sessions, 4,000 panes, 100 repositories, two viewers, concurrent 16 MiB Archive pages and Board work) separately from T13-S's 1,000 actual terminal attachments under lab MaxSessions 1/10/110. Measure the inherited freshness objective, the justified target card, resource conservation and complete membership. Never substitute generated rows, lower workload denominators, or apply the withdrawn snapshot/RSS ceilings.

4. Run T18 for seven days including idle/active load, disconnects and at least 10,000 cancellations. Preserve raw bounded evidence, distributions, accounting equations, independent server/channel measurements, and injected versus unexpected failures.

5. Link the accepted receipts for mn-b6f422 and mn-ffc2a4 without auto-closing or rewriting those existing items. Their prior-fix checks supplement, and cannot substitute for, new-link acceptance on the certified build. Publish the consolidated release acceptance report.

6. Certification covers the implemented capabilities: test deltas only if enabled; retain local semantic tests without requiring helper execution. T1 certifies replacement cleanup, never historical incident reproduction. Additional persistent transport purposes require measured need, ownership/accounting and a recorded design update before enablement.

### Acceptance

1. All T1-T18 families, including T2-S/T3-S/T13-S, have applicable source/build/runtime/ownership receipts. T12 has complete core membership, zero healthy-fixture core failures, the inherited state-to-UI p95 <= 2 s objective over >= 10,000 changes, and measured p99/snapshot latency and resources against the justified target card. T13-S achieves 1,000/1,000 actual attachments with no manual Retry or dropped row. No unexplained absolute memory or total snapshot limit is an acceptance requirement.

2. T18 shows zero unexpected user-visible channel-open failures, no stranded requests or session loss, and no retained resource-growth trend after steady state. Injected faults recover as specified and remain separately counted.

3. Both existing field checks are accepted with their own installed receipts. Any failing budget, missing executed test, short soak, or reduced denominator leaves this phase and the parent open. Only completed installed acceptance permits a production-ready claim.

### Verification and return

Applicable scenarios: T1, T2-S, T3-S, T4, T5, T6, T7, T8, T9, T10, T11, T12, T13-S, T14, T15, T16, T17, T18. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-5eb745`.
4. Commit with `Manna: mn-5eb745` and run `agent-do manna done mn-5eb745` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.
