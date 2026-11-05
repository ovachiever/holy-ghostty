---
workflow: 2
manna: mn-78b91f
track: mn-5db142
source: 'Erik conversation 2026-11-05: public Connections discovery and confusing 1-of-2 tmux servers warning'
base_commit: f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
scope: '[P1][CONNECTIONS] Discover available tmux sources and show clear session status'
inputs:
- 'Erik conversation 2026-11-05: public Connections discovery and confusing 1-of-2 tmux servers warning'
binding: sha256:2b941a5990d40ec823b45926f6b9c079e7f830c4f05aeeff9da1fa3ff10f28c3
---

# Handoff: [P1][CONNECTIONS] Discover available tmux sources and show clear session status

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-78b91f
```

## Scope

[P1][CONNECTIONS] Discover available tmux sources and show clear session status

## Inputs

- Erik conversation 2026-11-05: public Connections discovery and confusing 1-of-2 tmux servers warning

## Work order

For the public release, Connections should discover available user tmux sources on each configured host, show sessions immediately, quietly handle unused optional locations, preserve stale rows on real failures, and show one concise actionable status with technical details on demand. Replace the hardcoded default-plus-holy assumption without changing lifecycle safety. Cover local and remote hosts, configured/custom sources, deduplication, completed refreshes, and truthful empty versus failed states. No live tmux server or session may be stopped or changed for validation.

### Product contract

- Discover available named sockets in the user's standard tmux locations on each configured host, including Holy's socket, plus explicitly configured and previously known locations. Support an advanced configuration for unusual socket paths; do not claim to discover arbitrary paths anywhere on the filesystem. Honor explicit source choices rather than silently broadening them. Preserve source identity through discovery and attachment.
- Deduplicate aliases of the same source using the existing endpoint/server identity contracts. Sessions with the same name on different servers remain distinct. Remote enumeration uses the existing owned Host Link, not a new SSH invocation per candidate.
- Publish sessions as they are found and keep the list usable during refresh. A completed refresh stops its busy indicator even when some sources failed. Do not label the number of candidate locations as running servers or count only successful reads as attempted checks.
- A verified unused, automatically probed location is normal and creates no primary warning. A timeout, denied access, malformed reply, inaccessible host, or loss of a previously known/configured source is not an empty result. Keep last-known rows visibly stale where appropriate and expose an actionable warning.
- Show one concise status. The reported case should show the session count without duplicated inventory paragraphs, raw socket paths, or an absent-default warning. Use a single refresh indicator; put per-source outcomes and technical errors behind Details with copyable diagnostics.
- Use consistent behavior for local and remote Connections. Preserve Refresh, Retry, source configuration, selection, and attachment behavior. Empty-state copy must not assume only default and holy exist.

### Safety and scope

Presentation does not grant lifecycle authority: a failed, absent, stale, unobserved, or partial source must never become proof that saved sessions can be archived, killed, or replaced. Preserve the existing incarnation and membership checks. Do not fix this by starting an unused server, deleting a socket, modifying tmux/sshd/Tailscale settings, hiding all errors, or slowing discovery until the symptom disappears. No production tmux server/session or SSH connection may be killed, restarted, or altered for validation. Use isolated, owned fixtures and existing production contracts.

This is a discovery and presentation repair within the existing connectivity design. Scrolling performance is tracked separately as `mn-bad108`; neither item is artificially blocked by the other. Coordinate shared view/model edits.

### Acceptance checks

1. Named sources beyond default and holy, configured custom paths, duplicate aliases, and equal session names on distinct sources produce the correct unique rows and correct attachment targets in local and remote fixtures.
2. Healthy holy plus an unused default location shows the discovered count without a primary error. No sources with sessions and no unresolved observation failures gives a normal empty state.
3. One good source plus timeout/permission/protocol failure elsewhere retains usable results, finishes refreshing, and shows one accurate partial-results message with Details. A lost known source retains its last-known rows as stale; a failed host never becomes a successful empty inventory.
4. Both successful and failed refresh completion clear busy state. Refreshing retains rows and selection as appropriate. No repeated count/status paragraphs or raw transport diagnostics dominate the normal screen.
5. Focused executed tests cover the production discovery adapter, shared status model, and lifecycle safety boundary. Report actual executed counts. Compile-only checks do not count as executed tests. Use a UI-only production-view fixture or safe visual check for the normal, loading, empty, stale, and partial states.
6. Record validation commands, exact revision, evidence paths, and any unperformed installed acceptance. Follow the repository's lint/build commands; no broad restore/kill tests against the user's fleet.

### Source starting points

- `macos/Sources/HolyGhostty/Remote/HolyRemoteTmuxDiscoveryService.swift`: `probeTargets`, local census/detail publication, and partial-scope results.
- `macos/Sources/HolyGhostty/Remote/HolyHostLinkHostsAdapter.swift` and `Remote/HostLink/`: remote requested scopes, coverage, endpoint identity, and persistent transport.
- `macos/Sources/HolyGhostty/Remote/HolyRemoteModels.swift`: `HolyHostsDiscoveryProgress` currently mixes successful probe counts, busy state, and low-level diagnostics.
- `macos/Sources/HolyGhostty/Workspace/HolyRemoteHostsSheet.swift`: duplicated summary display, source settings, empty-state copy, and session actions.
- `macos/Tests/HolyGhostty/HolyHostsDiscoveryTests.swift` and `macos/Tests/HostLink/`: extend the relevant production-path tests.

Origin: Erik's 2026-11-04 12:56 screenshot showed 53 sessions alongside "checked 1 of 2 tmux servers" and no server at the unused default socket. On 2026-11-05 he requested public-facing discovery that checks available sources and simply shows what is found. Filing only is authorized in this turn; no implementation or runtime operation has been performed.

### Integration and evidence reuse, 2026-11-05

This remains an independent implementation lane. Coordinate shared view/model/store files with the other Connections lane rather than serializing unrelated work. Installed MacBook acceptance `mn-b6f422` now waits for both repairs and supplies a shared receipt to P7 `mn-5eb745`; final release certification is `mn-3bb820`. Keep focused tests and safe production-view profiling with this implementation. Do not repeat full-fleet restoration or a soak inside this item.

Planning baseline: `f28d0bbefb8ca501efeb404e811e9f6f2fa252e4`. Use current source and relevant earlier receipts when claiming; the baseline is an audit reference, not an instruction to roll back or freeze implementation. This refresh changes work orders only and does not certify or install a build. Release index: `.handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md`.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-78b91f`.
4. Commit with `Manna: mn-78b91f` and run `agent-do manna done mn-78b91f` only after the work is verified.
