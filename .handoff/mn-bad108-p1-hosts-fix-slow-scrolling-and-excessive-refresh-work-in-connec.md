---
workflow: 2
manna: mn-bad108
track: mn-5db142
source: 'Erik conversation 2026-11-05: Hosts is very slow to scroll; suspected polling inefficiency'
base_commit: f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
scope: '[P1][HOSTS] Fix slow scrolling and excessive refresh work in Connections'
inputs:
- 'Erik conversation 2026-11-05: Hosts is very slow to scroll; suspected polling inefficiency'
binding: sha256:8c0df3262e7f8baeb04b278444a48523359e1a845a6d4f97730ddf9fd4c00010
---

# Handoff: [P1][HOSTS] Fix slow scrolling and excessive refresh work in Connections

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-bad108
```

## Scope

[P1][HOSTS] Fix slow scrolling and excessive refresh work in Connections

## Inputs

- Erik conversation 2026-11-05: Hosts is very slow to scroll; suspected polling inefficiency

## Work order

Erik reports very slow scrolling in Hosts/Connections at the current fleet size. Profile the production view and update pipeline, distinguish polling/publication pressure from sorting, layout, row identity, and main-thread work, then fix the measured causes. Preserve fresh session information, selection, scroll position, and existing actions. Polling is an unproven hypothesis, not authorization for another connectivity rewrite. Require repeatable before/after UI evidence, focused executed tests, and safe fixtures that never manipulate live tmux sessions.

### User-visible outcome

Hosts must scroll and accept selection/actions responsively while discovery and metadata updates arrive. A refresh must not repeatedly rebuild/reorder the visible list, jump the scroll position, or discard still-valid selection. Closing the sheet must release work owned only by that presentation while retaining monitoring required elsewhere in Holy.

### Investigation and implementation

1. Reproduce the slow interaction using the actual production view and update path, preferably in an isolated UI fixture. Record the build, hardware, row/host counts, and refresh conditions. Compare idle scrolling, scrolling during a refresh, unchanged publications, and actual changed rows. Profile main-thread time and rendering hitches; count publications/body/layout work where useful. Do not assume polling is the cause.
2. Trace the measured hot path end to end. Current source has a sheet observing the broad `HolyWorkspaceStore`, eager nested session stacks, repeated grouping/sorting, a local metadata timer, and incremental whole-inventory publication. These are investigation leads, not proven defects or a required rewrite checklist.
3. Fix the measured sources of repeated computation, unnecessary invalidation, synchronous work, or excessive rendering using existing architecture. Consider stable derived data, narrower observation, change-driven/coalesced publications, and lazy row rendering only where the evidence supports them. Preserve freshness and final update delivery; do not mask the problem by disabling refresh, freezing the list, lowering update cadence without justification, or truncating the fleet.
4. Keep the work proportional. A broader redesign needs evidence that the current boundary cannot be repaired cleanly. Do not reopen the SSH/Host Link architecture simply because scrolling is slow.

### Acceptance checks

- Repeat the same before/after scroll workload against the production view at the reported fleet size and a larger representative fixture. Record actual counts and traces, including hitch/frame-time behavior, main-thread work, and update/publication rates where they establish the cause. Use the display's real frame cadence for interpretation rather than inventing a universal benchmark cutoff. Profiling must show the reported stall is removed, not merely that a build succeeds.
- Scrolling, selection, host switching, and controls remain responsive during initial discovery, manual refresh, a burst of row updates, and unchanged updates. Scroll position and still-valid selections survive; genuine additions/removals update correctly. Exercise action routing against safe test dependencies, never real live-session kill controls.
- Identical data does not trigger unnecessary full-list reconstruction. A real changed row reaches the UI with freshness preserved. If batching/coalescing is introduced, the last update is delivered and refresh completion is correct.
- Repeated opening and closing does not accumulate sheet-only observers, timers, tasks, or subscriptions. Necessary background session monitoring remains functional.
- Add focused regression tests for the causes actually fixed, run them, and report executed counts. Keep compile, fixture, profile, and installed evidence distinct. Do not label an unperformed live visual check as passed.

### Safety and coordination

Do not stop, restart, attach/detach, kill, or otherwise alter the user's tmux servers, sessions, or SSH connections for profiling or tests. Use fixture data with the real production view and owned test dependencies. Do not change sshd, Tailscale, or the user's database as a performance workaround. No app build/install/relaunch is part of filing this item.

Related work: `mn-78b91f` covers discovery source enumeration and clear public-facing status. The items can be implemented independently, but coordinate shared changes in `HolyRemoteHostsSheet`, discovery progress, and store publication. Do not add an artificial dependency or weaken either item's safety semantics.

### Source starting points

- `macos/Sources/HolyGhostty/Workspace/HolyRemoteHostsSheet.swift`: broad observed store, `sessionsSection`, nested `VStack`/`ForEach` rows, `HolyHostsSessionList`, and repeated derived counts.
- `macos/Sources/HolyGhostty/Workspace/HolyWorkspaceStore.swift`: `refreshLocalTmuxSessions`, local/remote discovery publications, metadata refresh scheduling, and sheet lifetime.
- `macos/Sources/HolyGhostty/Remote/HolyRemoteTmuxDiscoveryService.swift`: local per-session inspection results and sorted whole-inventory progress callbacks.
- `macos/Sources/HolyGhostty/Remote/HolyRemoteModels.swift` and `Remote/HostLink/`: sorting/grouping, equality, snapshot revisions, and remote observer ownership.

Origin: Erik reports very slow Hosts scrolling on 2026-11-05 and suspects frequent inefficient polling. No runtime profile has yet established the cause. This item records the report and the required repair; no implementation has started.

### Integration and evidence reuse, 2026-11-05

This remains an independent implementation lane. Coordinate shared view/model/store files with the other Connections lane rather than serializing unrelated work. Installed MacBook acceptance `mn-b6f422` now waits for both repairs and supplies a shared receipt to P7 `mn-5eb745`; final release certification is `mn-3bb820`. Keep focused tests and safe production-view profiling with this implementation. Do not repeat full-fleet restoration or a soak inside this item.

Planning baseline: `f28d0bbefb8ca501efeb404e811e9f6f2fa252e4`. Use current source and relevant earlier receipts when claiming; the baseline is an audit reference, not an instruction to roll back or freeze implementation. This refresh changes work orders only and does not certify or install a build. Release index: `.handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md`.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-bad108`.
4. Commit with `Manna: mn-bad108` and run `agent-do manna done mn-bad108` only after the work is verified.
