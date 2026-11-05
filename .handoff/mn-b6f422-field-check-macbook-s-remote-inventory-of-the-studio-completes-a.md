---
workflow: 2
manna: mn-b6f422
track: mn-5db142
source: Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
base_commit: f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
scope: '[FIELD CHECK][CONNECTIONS] Accept MacBook-to-Studio discovery, status, and responsiveness'
inputs:
- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
binding: sha256:2790960301889d67af053fef891ef68dc44be7dea78124d4393411904736a446
---

# Handoff: [FIELD CHECK][CONNECTIONS] Accept MacBook-to-Studio discovery, status, and responsiveness

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-b6f422
```

## Scope

[FIELD CHECK][CONNECTIONS] Accept MacBook-to-Studio discovery, status, and responsiveness

## Inputs

- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
- Earlier instructions and receipts remain in Git history; this work order supersedes their stale execution wording.

## Work order

After mn-78b91f and mn-bad108, verify the current installed MacBook client against the Studio through Host Link: correct source/session membership and attachment targets, truthful missing/failed-source status, completed refresh and useful metadata, and responsive scrolling/selection during updates. A last_discovered_at timestamp is supporting evidence, not complete-source authority. Reuse this installed receipt in P7 and final release acceptance; never alter live tmux/SSH sessions for the check.

### Entry and scope

Depends on `mn-78b91f` (source discovery/status) and `mn-bad108` (scrolling/update performance). These repairs are independent implementation lanes; this shared installed check runs after both are integrated. Use a current candidate containing both changes, not the retired per-session inspection build referenced by the October work order.

Run on Erik's MacBook against the configured Studio route through the production Host Link. Record client source/build identity, deployed helper identity, server/runtime versions, requested source configuration, and actual fleet size. This planning update does not install, relaunch, alter hostnames/routes, or run the test.

### Checks

1. Establish a read-only expected session/source identity set from the available configured/known sources. Compare the screen's unique rows and targets against it, accounting for real concurrent changes. Preserve same-named sessions on different servers and deduplicate aliases of the same server. Do not attach/detach live sessions just to test targeting; use the implementation fixtures for action execution.
2. Refresh Connections through its normal UI. Sessions remain usable as they arrive; core inventory, metadata completion, stale data and observation failures are distinguished. The refresh finishes and clears busy state. Verify applicable titles, agent state and other metadata against the read-only source evidence.
3. An unused automatically probed default location produces no primary error when healthy sources contain sessions. A genuine configured/known-source failure remains visible and cannot authorize archiving or replacement. Confirm one concise status with technical details available on demand. Reuse safe owned-fixture receipts for failure cases that do not occur naturally; do not stop a user's server to force them.
4. Scroll, select, switch hosts, and refresh while updates arrive. Confirm stable selection/scroll position and a responsive production view at the actual fleet size. Link the repeatable before/after profiling from `mn-bad108`; do not substitute a static screenshot for the performance evidence.
5. Check freshness and continuing updates through the existing owned link. `remote_hosts.last_discovered_at` is supporting evidence only: current code advances it after a completed rich pass for the scopes it could inspect, while unavailable sibling scopes remain unknown. A timestamp cannot certify full requested coverage or lifecycle absence.

### Acceptance and return

Publish source/build/helper identity, expected/observed counts and membership differences, source outcomes, refresh completion, screenshots/diagnostics and performance observations. Classify naturally observed versus fixture-only cases. Fail on unexplained missing/duplicate rows, wrong source identity, misleading status, indefinite loading, lost metadata/freshness, or the reported scrolling stall.

Share the receipt with P7 `mn-5eb745` and final certification `mn-3bb820`. P7 retains interruption/reconnect/scale/soak acceptance; this field check does not certify those by refreshing the screen. Reuse applicable evidence rather than repeating an installed action for each item. No user tmux/SSH session may be killed, restarted, attached/detached, or changed for validation; no live database edits, network changes, or pushes.

## Completion

1. Produce the scoped deliverables and verification receipts. Missing required acceptance keeps the item open or blocked.
2. Update this handoff only when continuation context changes; preserve historical evidence.
3. Seal changes with `agent-do manna handoff seal mn-b6f422`.
4. Commit exact owned paths with `Manna: mn-b6f422`. Run `agent-do manna done mn-b6f422` only after the scoped work and required checks are verified.
