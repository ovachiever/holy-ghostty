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
| P6 | `mn-21f123` | Remove superseded paths and verify local contracts | `mn-4cc6d8` |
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
7. Standalone false-empty repair `mn-92f3fc` remains open outside this chain with no blockers. It is not implemented merely by changing these orders.

## Build progress, 2026-10-22

G0, P0 and P1 are done. P0's boundary increment is `d6afbd369`. P1 is committed as `c2366ecfe`: owned foreground SSH, verified read-only helper, exact inventory identity, partial/stale presentation and remote Hosts cutover. Its canonical `mn-26dc3e` handoff records 31 passing Swift test functions (54 parameterized invocations), 31 passing Python tests on each of 3.9.6 and 3.15.0, real isolated SSH recovery, a 1,000-session/4,000-pane synthetic inventory over 64 MiB, and the resolved Python shutdown crash.

ReleaseLocal app build and strict signature verification passed. The app test bundle compiled in Debug; zero app-hosted tests executed. No app was launched or installed on either Mac, no MacBook rebuild occurred, and no live SSH/tmux session was interrupted. Build products and detailed receipts are under `.dev/host-link-p1/`.

Manna marked `mn-26dc3e` done using commit evidence and unblocked P2. Erik then explicitly requested P2 `mn-fc9773`; it is claimed and its shared monitor/journal implementation passes 34 Swift test functions (57 invocations), 41 Python tests per runtime, strict lint, the ReleaseLocal build and signature verification. The Debug app test bundle also compiles successfully; zero app-hosted tests executed. Its handoff records real two-viewer SSH/producer/reconnect evidence and the exact source hashes. Disposition of one backed-up synthetic journal row remains in the P2 closeout. The fixture error that inserted that row is corrected; removal awaits Erik's answer. No installed app changed.

P2 remains `in_progress` until its closeout is recorded; P3 `mn-72ffc6` is next. The separate false-empty fix and P7's installed/fleet/soak acceptance remain pending. The dependency table records design prerequisites; eight active blocker edges remain after normal completion of G0, P0 and P1.

## Propagation receipt

All ten implementation records point to R3 `7039113e1ffc8449a1fad392be0b6756c8869e5f` / `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. The nine actionable handoffs were re-sealed; the eleven blocker edges are unchanged. Foreign board rows were preserved. See `.dev/holy-host-link-r3/propagation.json`.

The prior R2 review and document history remain in git and spec section 18.1. R3 does not claim an independent reviewer signed the new bytes; it records the supplied reviews and Erik's explicit instruction to update the orders and begin. Canonical handoff paths may change under board presentation sync, so use IDs to retrieve them.

**TL;DR (12th grade):** P1 is done. P2 is built and passes its isolated monitoring/journal tests, with final closeout recorded in its handoff. No installed app changed. P3 follows P2; final two-machine and large-fleet certification remains P7 work.
