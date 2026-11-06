---
workflow: 2
manna: mn-bad108
track: mn-5db142
source: 'Erik conversation 2026-11-06: Studio Hosts is unusable, Attach gives no result, refresh loses place; approved investigation and restore-screen design'
base_commit: 1426aaf3628c7979ce8b54c1717695d39c4f3b8a
scope: '[P1][HOSTS] Make session restoration clear, responsive and stable during refresh'
inputs:
- 'Erik conversation 2026-11-06: Studio Hosts is unusable, Attach gives no result, refresh loses place; approved investigation and restore-screen design'
binding: sha256:7d6bca7a2cd586bf11e2e894470d702654e98b0d4aa052ece4e3c1bf2c6cc4a8
---

# Handoff: [P1][HOSTS] Make session restoration clear, responsive and stable during refresh

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-bad108
```

## Scope

[P1][HOSTS] Make session restoration clear, responsive and stable during refresh.

## Inputs

- Erik's approved Hosts restoration discussion and instruction to prepare this ticket, 2026-11-06.
- Current production source at the audit baseline and the read-only Studio sample summarized below.
- Existing related lane `mn-78b91f` and installed field check `mn-b6f422`.

## Work order

Erik's 2026-11-06 report: on Studio, Hosts is effectively unusable, Attach gives no feedback or visible result, and constant refreshing loses his place. He approved a simple restoration workflow and requested this ticket be prepared for a build agent. This work order supersedes the narrower 2026-11-05 performance-only brief. Filing it does not start implementation or authorize live-session actions.

Build one coherent repair: Hosts lets the user find an existing session, restore or open it, see the actual outcome, and retain their place while discovery continues. Fifty-plus sessions is a normal supported workspace, not a reason to truncate the list or limit the user's workflow.

### Screen and interaction contract

- Keep host selection and search immediately accessible. Search covers the available project, agent, task and session labels. Reuse existing controls and Holy styling; no new dashboard or navigation system.
- Use a compact, stable list with the information needed to identify a session and one clear primary action. Keep runtime/group information useful without moving the user's current row during enrichment.
- Show `Restore` for a discovered session needing a viewer, `Connecting...` while work is pending, and `Open` only when Holy has a usable connection. An existing exited viewer must actually reconnect, not merely be selected. Show a concrete failure and retry on the affected row; no silent nil result or endless spinner.
- A successful single-session restore opens the connected terminal. A failure leaves Hosts open with its error. Clicking `Open` goes to the existing healthy terminal without creating another viewer or worker.
- Bulk `Restore selected` keeps Hosts open, reports progress and an outcome for each requested session, and retains failed selections for a deliberate retry. Disable or deduplicate repeated action requests while the same session is connecting. A bulk partial failure is not overall success.
- Preserve host choice, search, still-valid selection and scroll anchor through initial discovery, refresh and enrichment. Retain known display details while new details are pending. Apply genuine additions/removals and changed data without rebuilding or shuffling the list after every inspection result.
- Keep background refresh status in a compact, stable location. Loading or error text must not repeatedly insert/remove a large block above the rows. Display truthful freshness and failure state with technical details on demand.
- Move SSH editing, bridge setup, raw diagnostics and destructive session actions behind host settings/details or an explicit secondary menu. Preserve their existing safeguards; they are not primary restoration controls.

## Investigation evidence to start from

Source baseline inspected: `1426aaf3628c7979ce8b54c1717695d39c4f3b8a`. Read the current implementation before editing; this pin is an audit reference, not an instruction to roll back. Relevant functions and findings:

1. `HolyWorkspaceStore.startActiveTmuxMetadataRefresh` schedules local refresh every 15 seconds while local sessions exist. Despite the cheap-metadata comment, `refreshLocalTmuxSessions` calls the full census/detail path, which inspects sessions separately and publishes whole inventories after each result.
2. `HolyRemoteTmuxDiscoveryService.discoverHostsInventory` replaces observed rows with census rows and enriches them individually. `HolyHostsDiscoveryProgress.merging` retains failed/unobserved scopes but does not preserve enriched fields of the same observed session. If runtime or display information was obtained only through inspection, it can disappear and return, affecting group and sort order. This is a source-level mechanism for row movement, not proof that every session loses every field.
3. `HolyHostsDiscoveryProgress.merging` sorts by computed display title on each publication. `HolyDiscoveredTmuxSession.localMachineTitleCandidates` asks `Host.current().localizedName` and reads the environment inside title comparisons. The live sample caught this cost on the main thread.
4. The Hosts sheet observes the broad workspace store, renders eager nested stacks, derives groups/sorts repeatedly, and inserts its progress banner above rows. These amplify publication and layout pressure; measure the contribution before choosing the smallest repair.
5. `HolyWorkspaceStore.attachDiscoveredTmuxSession`'s existing-roster branch updates metadata, selects the existing object and persists. It does not test connection health or invoke the existing `repairAttachment` path. The Hosts caller passes `keepHostsOpen: true` and discards the returned session. `HolyDiscoveredTmuxSessionRow` has only a fire-and-forget Attach closure and no pending/result state. This explains a real silent/no-repair path; the investigator did not execute Erik's particular failing click.

### Live sample receipt and its limits

Read-only sample of the installed Studio process: `/Applications/Holy Ghostty.app/Contents/MacOS/holy-ghostty`, PID 29939, app version 0.50 (1), app launch 2026-11-05 13:07:09 -0600. Sample taken 2026-11-06 09:57:15 -0600 with `/usr/bin/sample 29939 2 10 -file .dev/hosts-investigation-20261106/studio.sample.txt`.

Of 69 main-thread sample observations, 41 were in local discovery progress -> inventory merge -> sort -> title normalization. Stack frames include `NSHost.localizedName`, `SCDynamicStoreCopyComputerName` and environment copying. Thirteen observations were in SwiftUI update/layout transactions. The raw sample is local ignored evidence at `.dev/hosts-investigation-20261106/studio.sample.txt`; the facts needed to proceed are included here for agents on another checkout or machine.

This is a short diagnosis sample, not a complete frame-time benchmark, a controlled scrolling test or an Attach acceptance receipt. The installed binary's source pin was not established from its version string. Its sampled functions remain present in the inspected source. No app installation, session action, tmux modification or production-path test was performed by this investigation.

## Implementation responsibilities

1. Repair the production restoration path and return observable action results. Reuse the existing viewer/session supervisor and identity-aware reconnection mechanisms. Distinguish a healthy existing viewer, an exited existing viewer, an archived session and a discovered session not yet represented in Holy. Success means the connection is established according to the existing attachment contract, not simply that a record was created or selected.
2. Preserve exact host, socket and session/incarnation targeting. A stale or replaced identity must be refused with an actionable result. Do not bypass identity fences, auto-create missing server sessions or attach another client to an unintended target to make Restore appear successful. Preserve notes, task context and roster identity on readoption/reconnection.
3. Fix the measured refresh work. Separate cheap membership/metadata needs from expensive enrichment where the evidence warrants it; avoid repeated system lookups within sort comparators, reuse derived data, and publish changed results in bounded/coalesced updates. Keep the final update and error/freshness semantics correct. Consider narrower observation and lazy row rendering based on the measured production path.
4. Preserve list continuity independently of data freshness. Do not treat observation timestamps alone as display changes. A new census must not erase last-known details for the same verified identity while inspection is pending. Old details must never be inherited by a different session incarnation. Failed scopes retain clearly marked observations, never fabricated absence or success.
5. Implement the approved simpler screen and action feedback together. Slower polling alone, disabled updates, a frozen list, row truncation or a spinner wrapped around the existing selection-only Attach branch do not satisfy this ticket.
6. Keep the change within Hosts, its data publication and restoration integration. Reuse the SSH/Host Link architecture. This is not authorization for another connectivity rewrite, a new state store or parallel transport/controller.

## Required acceptance evidence

Run focused regression checks through the actual store/action/view code with isolated dependencies. Demonstrate failures on the pre-fix behavior where feasible, then execute on the fix. Do not replace production decision logic with a parallel test implementation.

| Case | Required result |
| --- | --- |
| Existing healthy session | Open selects/focuses that terminal; no duplicate viewer, roster record or worker. |
| Existing session with an exited viewer | Restore invokes the real reconnection decision path; Connecting and terminal success/failure are visible. Selection alone cannot pass. |
| Archived and newly discovered sessions | Correct identity is readopted/attached through the existing path, preserving saved metadata where present. |
| Identity changes while an action is pending | Refuse the obsolete target, keep an actionable row result, and never open a replacement session by name alone. |
| Slow, failed or refused attachment | Immediate pending feedback, bounded completion, specific failure and retry; no premature success or silently discarded result. |
| Repeated clicks and bulk partial failures | At most one in-flight request per identity; one outcome per selected session; healthy successes open correctly and failures remain discoverable. |
| Unchanged refresh and census/enrichment transitions | No unnecessary full-list reconstruction or known-metadata downgrade; stable row identity, selection and scroll anchor. |
| Real updates, additions/removals and failed scopes | New facts arrive, genuine absence follows authoritative evidence, retained observations remain labeled, final coalesced update is delivered. |
| Open/close, search and host switching during refresh | No accumulated sheet-owned tasks/observers, no completion applied to the wrong host/identity, and required background monitoring remains functional. |

Profile the same production view before and after with at least 50 representative sessions and a larger fixture, including local and remote-shaped data. Record the actual build, hardware, row/host counts, refresh conditions, frame/hitch behavior, main-thread work and publication rates. Exercise scrolling, selection, search and actions during idle display, refresh bursts and unchanged updates. Use the display's real cadence to interpret hitches; do not invent a universal threshold. Capture isolated fixture visuals showing the normal list, pending/failure/success states and bulk outcomes. A compile alone is not performance or visual acceptance.

Existing tests to extend include `macos/Tests/HolyGhostty/HolyHostsDiscoveryTests.swift`, the relevant restore/supervisor and model tests, and safe Host Link boundary tests if those paths change. `macos/Package.swift` provides the non-app-hosted Host Link test target. UI/store tests use the Xcode `Ghostty` scheme, `GhosttyTests` target, serial execution and `-skip-testing:GhosttyUITests` with explicit `-only-testing:GhosttyTests/<relevant suite>` selections. Inspect test startup and dependencies before running; the ordinary Host Link Python discovery command includes tmux-starting/teardown suites and is not an authorized blanket validation command here. Report executed tests, compilation, isolated profiling and installed acceptance separately.

## Safety and concurrent ownership

- Never kill a tmux server, including an isolated test server. Do not run tests whose setup/teardown starts or stops tmux servers under this assignment. Do not stop, restart, attach/detach, send input to, or otherwise alter the user's sessions or SSH connections for tests or profiling.
- Use isolated fixture state and owned dependencies with the real production code. Before any app-hosted test or fixture UI, ensure it cannot start discovery/convergence/wake consumers against live boards, sessions or the user's database. If that isolation is not established, report the exact blocked check instead of running it against the live workspace.
- Builds and safe isolated tests are in scope for the builder. Installation, relaunching the user's Holy app, live restoration, screenshots of private session contents, worker launches, pushes and PRs are not. No sshd/Tailscale/database changes or manual metadata patches as a substitute for repairing the production path.
- Claim this item and verify the current handoff seal before editing. Inspect Coord and split shared file ownership before building; preserve other workers' changes and stage exact owned paths only.

## Related work and release boundary

`mn-78b91f` remains the independent discovery-source enumeration and public-facing status lane. This item owns responsiveness, stable presentation and restoration actions/feedback. Coordinate `HolyRemoteHostsSheet`, discovery progress and workspace publication changes with that lane; do not duplicate its source enumeration work or create an artificial blocker. Reuse its status model when available and keep truthful states in the meantime.

Both repairs still feed installed MacBook-to-Studio acceptance `mn-b6f422`, Host Link P7 `mn-5eb745` and final release certification `mn-3bb820`. Installed checks must cover the Studio local workflow reported here as well as the MacBook remote workflow, including actual restoration and feedback once Erik authorizes that operation. Record any remaining installed checks explicitly for the reviewer and field-check owner. Do not run a live fleet restoration or soak inside this build lane.

Release index: `.handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md`. Its performance-only shorthand predates this approved 2026-11-06 expansion; this sealed item is authoritative for its current scope. No release gate is passed by filing the updated work order.

## Completion

1. Commit the verified implementation and focused regressions with `Manna: mn-bad108`. Preserve foreign edits. No push or PR.
2. Add a concise return with dispositions for the measured causes and restoration cases, exact executed commands/results, before/after profiling evidence, and any remaining installed gate.
3. Reseal with `agent-do manna handoff seal mn-bad108`. Save work-order/return copies to iCloud Transfer and Obsidian `+/Holy Artifacts/Manna` using the explicit folder argument.
4. Return **SUBMITTED for independent review; do not self-close**. If the item is unmanaged, record SUBMITTED in the sealed return rather than claiming the board supports that lifecycle state. The reviewer records source acceptance; installed evidence remains a distinct release requirement.
