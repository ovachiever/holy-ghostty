---
workflow: 2
manna: mn-72ffc6
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:d39d7d8b8656ef17f6d8c903c9a8c82fd397ac4321cec2765652bc3ef5431f2c
---

# Handoff: [HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-72ffc6
```

## Scope

[HOST LINK][PHASE 3] Migrate Sync and supervisor to complete incarnation-aware evidence

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-fc9773`. Verify canonical state and do not steal a claim.

### Deliverables

1. Adapt Sync/convergence and supervisor liveness to shared per-socket coverage, exact identity, generation, and server incarnation. Keep provenance, session recovery, and metadata completeness semantics intact.

2. Preserve the current-code false-empty correction tracked independently as mn-92f3fc and carry its regressions into the new authority boundary. Inaccessible/missing sockets, exit 1, partial enrichment, stale epochs, invalid output or a stopped server retain unknown/stale rows rather than authorize archive, kill or duplicate creation. That standalone repair does not wait for this migration. Each incomplete result names its actual cause; only verified current absence of the intended namespace can authorize removal.

3. Preserve the existing complete-discovery meaning of remote_hosts.last_discovered_at. Exercise complete and partial Sync, duplicate names across sockets, name reuse, rename during census, and lost/late results. This phase does not introduce new mutation support.

### Acceptance

1. T4/T5 and applicable T7 identity/lost-result cases pass, with complete and partial Sync receipts and no false removal or wrong-target reconciliation.

2. Supervisor and Sync consume the same current evidence without independent SSH probes. Complete and stale states remain visibly distinct.

3. The inventory field item mn-b6f422 remains separately pending until its installed-host evidence is accepted; a fixture or partial snapshot cannot close it.

### Verification and return

Applicable scenarios: T4, T5, T7. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-72ffc6`.
4. Commit with `Manna: mn-72ffc6` and run `agent-do manna done mn-72ffc6` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.


## P3 verified return, 2026-10-28

Implemented under Erik's instruction to continue until P3 is complete. The canonical board already marked P2 done on 2026-10-27 before this P3 claim. The earlier P2 handoff's journal-row closeout text is historical; this work did not delete that row or claim its cleanup.

### Result

- Remote Sync and startup recovery now use the shared Host Link evidence boundary. Complete coverage is per socket. An optional exact identity persists in the existing launch-spec JSON, with no database migration. Old unbound records require positive evidence and cannot authorize absence.
- Renaming the same session retains its identity. A reused name, changed server incarnation, inaccessible/stopped socket, malformed identity, lost link or obsolete generation preserves the row. Decisions are checked again against current evidence and current user state before application and after awaits.
- Saved remote rows remain visible without a terminal process or implicit creation until shared evidence confirms them. Manual reconnect cannot bypass that wait. The synchronous supervisor SSH probe is removed. Verified attachments use the existing attach-only path.
- Sync no longer runs per-session remote discovery commands. Reconciliation demand is stable per route/scope and is released when no saved, active or archived host needs it. Other consumers retain their registry ownership.
- Core inventory remains distinct from rich metadata and never stamps `remote_hosts.last_discovered_at`. The remaining rich reader attaches identities only after agreeing complete observations before/after its detail pass. Healthy local scopes continue independently; failed census scripts retain their nonzero error instead of returning a successful empty result.
- The separate `mn-92f3fc` issue remains open because its lifecycle probe/kill predicates are wider than this phase. P4 owns typed mutations and the remaining legacy metadata transport; P5 owns pane pooling. No new mutation protocol was added here.

### Executed and compiled evidence

Canonical detailed receipt: `.dev/host-link-p3/receipt.json`; final owned source hashes: `.dev/host-link-p3/owned-source-hashes.json`.

| Check | Result |
|---|---|
| Standalone production Swift wire, process, registry, identity, coverage and planner suites | 42 test functions, 65 actual parameterized invocations, zero failures |
| Python helper/bootstrap/journal/source-ownership suites | 43 tests on Apple Python 3.9.6 and 43 on Python 3.15.2, zero failures |
| New P3 real SSH/tmux case | Complete/partial Sync, rename, verified absence, same-name replacement, missing/stopped socket, server restart with reused ID, and lost-link recovery passed through production evidence/planner code |
| P3 scaling check | 1,000 current-evidence checks plus indexed identity lookups over 4,000 panes completed in 0.00223 s in the isolated fixture; this excludes initial collection/decoding and is a measurement, not an SLO |
| P3 resource receipt | `MaxSessions 1`; two SSH sessions total, two owned processes reaped, zero retained descriptors |
| ReleaseLocal application, final arm64 source | Build passed; deep/strict signature verification passed |
| Debug app tests | `build-for-testing` passed for convergence, lifecycle identity and Hosts targets; zero app-hosted tests executed |
| Lint | Zero new violations against branch HEAD. Unqualified strict lint still reports two unchanged pre-existing warnings in `HolySession.inferredRuntime` and a supervisor testing tuple. Exact comparison is in `lint-comparison.json`. |
| Whitespace and staged secret scan | Required before the local completion commit; results are recorded in the receipt |

Commands are preserved in `receipt.json`. The new isolated test is `syncEvidenceSurvivesPartialScopesRenameReuseAndReconnect`; pure evidence tests include complete absence, partial protection, legacy binding, duplicate names, malformed identities and stale-generation rejection. Existing T4 framing/count/digest/truncation cases remain green. Repeated checks reuse locally identified validated observations and indexed identities; scope comparisons are cached only for the current publication pair. The real SSH test exercises 1,000 repeated registry checks before invalidating that result with a rename. The initial missing-`try` fixture compile error and immutable socket-assignment build error are retained in their logs; both were corrected before final validation.

### Delivery boundary

No installed app changed, no app was launched, no MacBook rebuild occurred, and no user SSH/tmux session was interrupted. The isolated fixture's own server and client were the only fault-injection targets. No production SSH/Tailscale configuration or journal data changed. `mn-b6f422` and the P7 installed/two-host/scale/soak acceptance remain pending. P3 completion does not claim the entire rework is finished.

The local completion commit carries `Manna: mn-72ffc6`; Manna records the final done transition after verifying that commit. P4 may begin after that transition, but was not started in this return.
