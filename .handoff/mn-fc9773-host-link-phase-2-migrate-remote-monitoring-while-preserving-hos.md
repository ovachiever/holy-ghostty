---
workflow: 2
manna: mn-fc9773
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 2] Migrate remote monitoring while preserving host journal truth'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:bafb8f853c5aad675711a8311150295284f73280dd85b52ac0cf659c7447f1af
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-26dc3e`. Verify canonical state and do not steal a claim.

### Deliverables

1. Move remote register observation and attention updates onto the shared link. Preserve every existing register wire format, seen/finish/prompt/harness identity rule, and unanswered-question behavior.

2. Reuse or extract HolyHostStateMirror responsibilities into a bounded, coalesced journal worker: the same database path, busy timeout, BEGIN IMMEDIATE, newer-event comparison, and missing-only conditional restore. Keep independent producer hook/launch writes while viewers are disconnected.

3. Separate journal lag from core observation freshness. Exercise two viewers/helpers, independent hook writes, delayed/equal-stamp conflicts, SQLite locks, and clear/re-attach. Remove the old remote monitor polling only after the successor owns these duties; never run dual production journal authorities.

4. Complete the shared P1/P2 milestone: Hosts plus real agent status/journal survive interruption and reconnect, retain hosted sessions, and conserve owned resources. Use complete snapshots unless measured load/responsiveness justifies deltas; any enabled delta path must satisfy section 13.3.

### Acceptance

1. T8/T10/T11 pass with two real helper/viewer instances and the producer path, including locked/unavailable journals and restore after test server loss.

2. No extra remote SSH polling channels remain for migrated monitoring; core observation stays responsive during journal contention and journal failure is visible.

3. Host-owned events survive viewer disconnect and missing-register restoration. No newer event is overwritten, unanswered attention cleared, or session killed by journal failure.

4. The P1/P2 end-to-end receipt exercises both consumers on the same owned link and verifies journal semantics under interruption. A hello-only or Hosts-only demonstration does not close this milestone.

### Verification and return

Applicable scenarios: T8, T10, T11. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-fc9773`.
4. Commit with `Manna: mn-fc9773` and run `agent-do manna done mn-fc9773` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.

## P2 execution receipt, 2026-10-22

Claimed by `codex-01a1551127cc74a2` at Erik's explicit request to claim P2 and continue. Source work and required isolated verification are complete, including ReleaseLocal and Debug test-bundle compilation. Tracker completion is pending disposition of the exact test-only journal row described below. No P3 implementation has begun.

### Delivered

- `HolyHostLinkRegistry` shares demand and serializes reads for Hosts and monitoring on one owned route connection. New scopes/capabilities join on that owner; removing a consumer releases only its demand. Wake/loss still revoke freshness, retire owned processes and require a complete new snapshot.
- The core collector carries all existing attention registers, pane liveness and output evidence. `HolyAgentStateParser` is the extracted production parser shared by legacy local reads and framed remote fields. Remote monitoring uses the existing cadence and no longer constructs SSH polling commands. Register formats and attention decisions are unchanged.
- `holy_host_journal.py` is shared by the helper and independent producer/launch/local-monitor commands. Database paths, schema, busy-timeout authority, `BEGIN IMMEDIATE`, timestamp ordering and missing-only restore are preserved. Equal-stamp envelope disagreements report a conflict; seen-state ties retain canonical-wire ordering. Hook generation 7 embeds the shared program without changing wire v1.
- One journal worker coalesces by exact identity and independent register. Failed unsaved values carry into the next attempt; departed unsaved identities remain an explicit error. Identity/absence checks fence restore targets. SQLite lag/errors and resource counts are independent of core freshness and visible through Hosts progress.
- User-issued metadata and seen-state delivery remain in the P4 consumer queue. P2 moves incoming attention observations and journal duties. Local execution retains its existing command path; no symmetry-driven local rewrite or deltas were added.

### Executed proof

| Check | Result |
|---|---|
| `swift test --package-path macos --scratch-path .dev/host-link-swift` | 34 test functions, 57 actual parameterized invocations, all passed in 24.605 s |
| `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v` | 41 tests, Python 3.9.6, all passed in 16.206 s |
| Same Python command using `python3` | 41 tests, Python 3.15.0, all passed in 16.418 s |
| Strict SwiftLint on owned source/test paths | Passed; six pre-existing redundant optional initializers in touched files normalized |
| ReleaseLocal application build and deep/strict signature verification | Passed; bundled helper/journal/bootstrap bytes match checked source |
| Debug app test-bundle compilation | `build-for-testing` passed for the monitor, mirror, bridge and Hosts test targets; tests were compiled only |
| App-hosted tests, installed app, MacBook build | Zero app-hosted tests executed; no install, app launch or MacBook rebuild |

T8/T10/T11 execute two real helpers, real SQLite, isolated tmux and the independent producer path. The real SSH case uses two viewer registries, Hosts plus monitoring on one connection per viewer, ten paired reads, one owned-client interruption and fresh-generation recovery, then detached producer writes and reattachment. Four SSH sessions total are independently logged across those lifetimes under fixture `MaxSessions 1`; the hosted session identity survives. Owned process/reap/descriptor counts balance.

The SQLite lock case holds the writer past the canonical five-second timeout while both helpers continue complete core reads. The 3.9 run made 104 reads (maximum 26 ms); the 3.15 run made 100 reads (maximum 143 ms). These are isolated measurements, not installed-fleet performance claims. Additional cases cover equal-stamp conflicts, stale snapshots, unread ties, title literals, unavailable/read-only journals, failed-value retention, malformed/oversize registers, malformed journal counters (including overflow), shutdown during lock contention, missing-only restore races, and restoration of all five registers after loss of the owned test server. No Python crash report newer than `Python-2026-10-22-112524.ips` appeared during P2 checks.

### Failures retained and corrected

1. Initial producer fixtures inherited ambient `TMUX_PANE`; the fixture now scrubs ambient tmux state.
2. Separate test-sshd `SetEnv` directives gave producer and helper different private journals. One directive now carries both values, and the end-to-end case asserts that the unintended alternate private database was not created.
3. Concurrent Swift process suites contaminated a process-wide descriptor baseline. Both cases now run under the same serialized suite; the assertion remains intact.
4. A failed journal batch could lose a newer unsaved value before a delayed successor. The worker now retains and merges failed values; a real locked-database regression test proves this.
5. **Test isolation incident:** the new in-process retention test omitted its private database option and wrote exactly one synthetic row to the actual host journal. Read-only verification found socket `/private/tmp/tmux-501/holy-p1-test-9b783202fe98`, session `test`, pane key `0:0`, option `@holy_agent_state_v1`, value `v1|codex|needs-user|200|question|thread|permission`. No pre-existing row or user session was changed. Every journal fixture now stamps `@holy_host_state_db_v1` with its private path and asserts it before returning rows for in-process work. Re-executed suites passed, and a later read-only scan still found exactly the one original test row. Its exact backup is `.dev/host-link-p2/test-row-backup.json`, also copied to iCloud Transfer. Removal is awaiting Erik's explicit approval, requested because the supplied AGENTS instructions require approval for destructive data operations. Do not delete it without that approval.

### Source and continuation

The composed helper SHA-256 is `75f8c80c3ee115c33cb7c08cb002432edc511b0aa0be498c60421ed9c9c8b085`. Per-resource and owned-source hashes, commands/logs, exact runtime versions, unchanged foreign-work hashes and delivery receipts are under `.dev/host-link-p2/`. Failed logs remain there. Test SSH private keys are excluded from exports.

The implementation commit is recorded in `.dev/host-link-p2/receipt.json` after staging only owned paths with this Manna trailer. Needed next: resolve the one backed-up test row when Erik answers, then mark P2 done using commit evidence. P3 (`mn-72ffc6`) is the subsequent implementation phase; the parent and P7 installed/fleet/soak certification remain open. The separate false-empty item `mn-92f3fc` is unchanged.

**TL;DR (12th grade):** P2's shared monitoring and host journal are built and pass the isolated tests. Database trouble no longer stops live status, and producer history survives viewer disconnects. The apps are not installed. One test left a single synthetic database row; its cause is fixed, its contents are backed up, and removal awaits approval.
