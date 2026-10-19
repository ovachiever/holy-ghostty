---
workflow: 2
manna: mn-5eb745
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 7] Certify the installed two-host build, scale, recovery, and soak'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:2a0cf4d72e258f2aad4fdceb701600480c993f18b5fe07b1ec5696b5e6b0f23a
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10, 12.3, 15, 16.2, 17, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-f2e102`, `mn-21f123`, `mn-b6f422`, `mn-ffc2a4`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. In a coordinated installed-app execution window, certify one declared source/build/helper revision on the Studio and MacBook. Confirm all deterministic T1-T17 receipts still apply to that revision and execute missing integration cases before the soak.

2. Run real control traffic, client sleep/wake, route interruption, helper failure, and recovery using owned fault targets. Preserve the user's live session set. A missing permission/window is a pending acceptance, not permission for alternate launch paths or destructive tests.

3. Execute the exact T12 inventory fixture (1,000 sessions, 4,000 panes, 100 repositories, two viewers, concurrent 16 MiB Archive pages and Board work) separately from T13's 1,000 real terminal attachments. Measure all specified latency, resource, coverage and denominator budgets.

4. Run T18 for seven days including idle/active load, disconnects and at least 10,000 cancellations. Preserve raw bounded evidence, distributions, accounting equations, independent server/channel measurements, and injected versus unexpected failures.

5. Link the accepted receipts for mn-b6f422 and mn-ffc2a4 without auto-closing or rewriting those existing items. Their prior-fix checks supplement, and cannot substitute for, new-link acceptance on the certified build. Publish the consolidated release acceptance report.

### Acceptance

1. T1-T18 are accounted for with source/build/runtime/ownership manifests. T12 has complete core snapshot <= 5 s, p95 state-to-UI <= 2 s and p99 <= 5 s over >= 10,000 changes, zero healthy-fixture core failures, and the section 12 memory budgets. T13 meets its distinct real-attachment criteria.

2. T18 shows zero unexpected user-visible channel-open failures, no stranded requests or session loss, and no retained resource-growth trend after steady state. Injected faults recover as specified and remain separately counted.

3. Both existing field checks are accepted with their own installed receipts. Any failing budget, missing executed test, short soak, or reduced denominator leaves this phase and the parent open. Only completed installed acceptance permits a production-ready claim.

### Verification and return

Acceptance scenarios: T1, T2, T3, T4, T5, T6, T7, T8, T9, T10, T11, T12, T13, T14, T15, T16, T17, T18. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-5eb745`.
4. Commit with `Manna: mn-5eb745` and run `agent-do manna done mn-5eb745` only after the work is verified.
