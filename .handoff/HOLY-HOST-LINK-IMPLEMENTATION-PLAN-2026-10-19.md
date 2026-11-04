# Holy Host Link implementation work orders

R3, authorized by Erik on 2026-10-19. Parent: **`mn-c9746b`**. This index is navigation; ownership, status and dependencies come from `agent-do manna state --json` / `agent-do manna show <id>`.

Specification: [Holy Host Link](HOLY-HOST-LINK-DESIGN-2026-10-19.md), normative sections 9-18 at `7039113e1ffc8449a1fad392be0b6756c8869e5f`, SHA-256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`.

**Implementation go:** "I do not need to investigate the leak; I'd like to wrap this up, can we update the build orders as needed and begin building". Section 18.2 records this decision and the supplied review history. No old-leak investigation or further approval/review cycle blocks coding. The original failure mechanism remains unproven.

## Delivery

| Phase | Manna | Work | Direct prerequisites |
|---|---|---|---|
| G0 | `mn-cdfbf4` | Record implementation go and propagate R3 | None |
| P0 | `mn-fd3980` | Implement wire and bootstrap boundaries | `mn-cdfbf4` |
| P1 | `mn-26dc3e` | Implement the owned link and read-only remote Hosts | `mn-fd3980` |
| P2 | `mn-fc9773` | Migrate remote monitoring while preserving host journal truth | `mn-26dc3e` |
| P3 | `mn-72ffc6` | Migrate Sync and supervisor to complete incarnation-aware evidence | `mn-fc9773` |
| P4 | `mn-4cc6d8` | Migrate typed operations and split create from terminal attach | `mn-72ffc6` |
| P5 | `mn-f2e102` | Implement safe pane pooling and attachment accounting | `mn-4cc6d8` |
| P6 | `mn-21f123` | Remove superseded paths and verify local contracts | `mn-4cc6d8`, accepted repair re-audit `mn-1e3562` |
| P7 | `mn-5eb745` | Certify the installed two-host build, scale, recovery, and soak | `mn-f2e102`, `mn-21f123`, `mn-b6f422`, `mn-ffc2a4` |

P0 implements bounded framing/bootstrap and complete streamed-snapshot boundaries. It is code and executed boundary tests, not another research gate. P1 adds owned SSH/helper lifecycle and remote Hosts; P2 adds the real agent-state/journal path. **P1/P2 together are the first useful end-to-end milestone**, delivered as small separately tested changes.

P4 proceeds consumer by consumer. Pane launch-status feasibility belongs to P5. P6 removes superseded remote paths and verifies shared local semantics; moving local execution into the helper is optional and must earn its cost. Deliberate additional persistent transport purposes need measured need, ownership/accounting and a recorded design update.

## Execution and acceptance

1. G0 records the explicit go and verifies propagation. Claim each build item through Manna when its dependencies are met. No additional design review is required before starting.
2. Build the minimum mechanism required by each consumer. Large inventory streaming is required immediately; deltas and general bulk-transfer machinery are added only when needed. Operational policy covers safety, resource use, responsiveness and recovery, not every constant.
3. Keep focused safety tests early. P1 owns replacement cleanup, codec/bootstrap integration and reconnect tests. Historical leak reproduction is excluded. The P0 boundary tests do not claim that a remote consumer or the combined milestone is complete.
4. P7 retains sustained/full-scale certification: T2-S/T3-S, T12, T13-S and T18, plus relevant earlier evidence and the existing inventory/Restore All field checks. A thousand synthetic rows cannot prove a thousand actual attachments.
5. Use isolated owned resources and `.dev/` receipts. Preserve all live user SSH/tmux sessions. No pushes, installs, production network/sshd/Tailscale changes, silent legacy fallback or uncoordinated app-hosted execution. Unknown evidence never authorizes absence.
6. Record exact source/runtime, commands and actual executed counts. Keep compilation, isolated execution and installed acceptance distinct. Do not close phases or the parent with required tests missing.
7. Standalone false-empty repair `mn-92f3fc` is outside this chain. It was completed with executed regressions on November 3; see the dated completion below. Updating work orders alone never counts as implementation.

## Build progress, 2026-11-02

G0, P0 and P1 are done. P0's boundary increment is `d6afbd369`. P1 is committed as `c2366ecfe`: owned foreground SSH, verified read-only helper, exact inventory identity, partial/stale presentation and remote Hosts cutover. Its canonical `mn-26dc3e` handoff records 31 passing Swift test functions (54 parameterized invocations), 31 passing Python tests on each of 3.9.6 and 3.15.0, real isolated SSH recovery, a 1,000-session/4,000-pane synthetic inventory over 64 MiB, and the resolved Python shutdown crash.

ReleaseLocal app build and strict signature verification passed. The app test bundle compiled in Debug; zero app-hosted tests executed. No app was launched or installed on either Mac, no MacBook rebuild occurred, and no live SSH/tmux session was interrupted. Build products and detailed receipts are under `.dev/host-link-p1/`.

P2 is committed as `e1e16f04f` and is done on the canonical board (transition recorded 2026-10-27). Its original receipt records 34 Swift functions / 57 invocations, 41 Python tests per runtime, real two-viewer SSH/producer/reconnect evidence, a ReleaseLocal build and Debug test-bundle compilation. Its older handoff still describes the backed-up synthetic journal row; P3 did not delete or resolve that historical row.

P3 `mn-72ffc6` is done on the canonical board, with implementation commit `fc1e02255`. Sync and remote startup recovery share current per-socket evidence and persistent exact session identities. Failed observations, reused names and changed server incarnations preserve saved rows. Restored remote rows wait without starting terminal I/O until verified. Core inventory cannot impersonate complete rich metadata or advance `remote_hosts.last_discovered_at`.

P3 evidence: 42 standalone Swift test functions / 65 invocations; 43 Python tests on each of 3.9.6 and 3.15.2; real isolated SSH/tmux complete/partial reconciliation, rename/reuse/restart and reconnect; two owned SSH processes reaped with zero retained descriptors. Final arm64 ReleaseLocal build, strict signature verification and Debug app-test compilation pass. No new lint violations; two existing style warnings are explicitly retained. No app-hosted tests were executed, and neither machine's installed app changed. Receipts: `.dev/host-link-p3/`; return: the `mn-72ffc6` handoff. Manna accepted commit evidence and released the P4 blocker on 2026-10-28.

P4 `mn-4cc6d8` is **done** on the canonical board (2026-10-30). Six local implementation commits culminate in `f88b90e9ea149dd147778a8fe48cc100188c6697`: typed git/worker reads, durable metadata, Board/Archive, bridge recovery, rich discovery/exact session actions, and detached creation with attach-only foreground commands. All 16 original control call sites now use the shared owner. Local consumers remain local; the pane transport is P5's remaining SSH site.

P4 evidence: 54 standalone Swift test functions / 77 invocations; 76 Python tests on each of 3.9.6 and 3.15.2; real isolated SSH and PTY fixtures; two-helper/external-writer races; stable intent recovery, lost replies, journal failure, exact target rejection, claimant-token isolation and balanced owned process/descriptor accounting. ReleaseLocal build, strict signature check, Debug app-test compilation, strict lint of new boundaries and build-contract tests pass. Two existing style warnings are retained. Zero app-hosted tests executed, installs, app launches, MacBook rebuilds or live user session changes. Receipts: `.dev/host-link-p4/verification.json` and the `mn-4cc6d8` handoff; operation/cleanup inventory: `Remote/HostLink/POLICY.md`.

P5 `mn-f2e102` is **done** on the canonical board (2026-11-02), with implementation commit `704454589f3d972b8983042716257856c294c60b`. Queued remote rows wait before renderer process/PTY creation. Owned pane masters expand after proven pre-execution refusal, preserve existing and uncertain attachments, and retire only after lease/channel accounting proves them idle. The fixed total-pane gate has no production caller. Repeated exact viewer checks share the control link and cannot be blocked by enrichment. The stable server-epoch calculation is now shared across census, creation, operations and attachment.

P5 evidence: 57 standalone Swift functions / 80 invocations; 87 Python tests on each of 3.9.6 and 3.15.2; nine focused pool tests per runtime after measurement refinement; real MaxSessions 1/10 allocation, refusal, retry, circuit, input/resize/signals/exit and balanced drain; five-route pacing; 1,001 synthetic queued rows, explicitly not 1,001 attachments. ReleaseLocal build/signature, Debug app-test compilation, strict boundary lint and the build contract pass. Receipt: `.dev/host-link-p5/verification.json`; target card: `.dev/host-link-p5/CERTIFICATION-TARGET.md`; canonical return: the `mn-f2e102` handoff. Unsupported OpenSSH feedback versions fail closed; the tested client is 10.3p1 and exact viewer identity requires tmux 3.8+. Neither machine's installed app changed, and no user SSH/tmux session was touched.

The entries above record the original P0-P5 delivery receipts. The subsequent independent review, repairs and P6 completion are recorded below; they supersede the earlier P5 stopping point.

## Current progress, 2026-11-03

Focused repair `mn-8136c6` and independent re-audit `mn-1e3562` are complete. The reviewer accepted source `1c0251f4d30cbe6bdf38530a8826f469056c0eb2` for cleanup, independently executing 70 Swift functions / 98 invocations and 91 Python tests. See [the re-audit](HOLY-HOST-LINK-REPAIR-REAUDIT-2026-11-03.md). This satisfied Erik's later explicit requirement to re-audit before removing code.

**P6 `mn-21f123` is complete** at `ccb0e75fd13a0398fb83373eda92824dac5d06ef`. Obsolete SSH transport/admission/diagnosis paths and their test seams were archived and removed. Local contracts, independent journal producers and the current pane pool remain. Executed evidence: 71 standalone Swift functions / 101 invocations, 9 source-ownership tests, 226 app-hosted functions / 575 invocations, changed-file lint, build-contract checks, ReleaseLocal build, signature and core provenance. No installed app startup or install occurred in this continuation.

**Standalone false-empty repair `mn-92f3fc` is complete** at `ebfbc55c122141da2d7180b5e1d015e2c3205f69`. The remaining local lifecycle classifier treated an unreachable socket as absence. A real owned live-session fixture reproduced seven issues before repair; afterward 83 app-hosted functions / 96 invocations passed, along with lint and ReleaseLocal/signature/core checks. The independent follow-up review found no blocker. Failed scopes preserve saved rows, while a reachable server's exact missing target and an acknowledged kill retain their correct behavior.

Current source and receipts: [P6 completion](HOLY-HOST-LINK-P6-COMPLETION-2026-11-03.md) and [verification manifest](HOLY-HOST-LINK-P6-COMPLETION-2026-11-03.verification.json). These commits are local on main. Foreign edits are preserved; no push, MacBook operation or user-session interruption occurred in this continuation.

**Needed next for the full rework:** P7 `mn-5eb745`, including normal installed startup/full restore, real network recovery, real 1,000-terminal capacity, the declared inventory workload and seven-day two-host soak. Both existing field checks (`mn-b6f422`, `mn-ffc2a4`) remain open. Erik deferred installed testing while away; no test result or workload denominator has been waived. Parent `mn-c9746b` stays open. P0-P6 source delivery is complete; production certification is not.

## Propagation receipt

All ten implementation records point to R3 `7039113e1ffc8449a1fad392be0b6756c8869e5f` / `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. The nine actionable handoffs were re-sealed; the eleven blocker edges are unchanged. Foreign board rows were preserved. See `.dev/holy-host-link-r3/propagation.json`.

The prior R2 review and document history remain in git and spec section 18.1. R3 does not claim an independent reviewer signed the new bytes; it records the supplied reviews and Erik's explicit instruction to update the orders and begin. Canonical handoff paths may change under board presentation sync, so use IDs to retrieve them.

**TL;DR (12th grade):** P0 through P6 are built, reviewed and tested in isolated fixtures. The old connection code is removed, and failed lookups no longer count as missing sessions. P7's installed startup, restore, recovery, scale and long-running tests remain before the rewrite is finished.
