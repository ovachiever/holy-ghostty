---
workflow: 2
manna: mn-4cc6d8
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 4] Migrate typed operations and split create from terminal attach'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:e1d0f12e2f35c9522d32f08b19716cd3d7d8363db2c4b8331aca5e395097eef8
---

# Handoff: [HOST LINK][PHASE 4] Migrate typed operations and split create from terminal attach

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-4cc6d8
```

## Scope

[HOST LINK][PHASE 4] Migrate typed operations and split create from terminal attach

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-72ffc6`. Verify canonical state and do not steal a claim.

### Deliverables

1. Deliver each consumer as a small independently tested increment. Add typed mutation or general bulk-transfer machinery only with its first real consumer; do not build a universal framework before migrating operations. Classify the operations being migrated, then complete the inventory by phase exit.

2. Migrate metadata/model/title writers, create/restore, verified lifecycle operations, exact viewer detach, git/repository origin, Board state/estate/actions and worker preflight, bridge transactions, and read-only Archive through typed adapters. Preserve existing confirmations and business semantics; no generic shell verb.

3. Persist original mutation intent and operation identity in the existing recovery model before dispatch. Use exact account/socket/server epoch/session identity, conditional tmux ordering, payload checks, and reconciliation for lost replies. Never automatically replay ambiguous mutations or kill a same-name replacement.

4. Prove safe transient-worker cleanup for each mutation before admitting it. Any necessary persistence/schema change requires its own approved migration before implementation. An unsupported cleanup proof blocks that operation and phase completion.

5. Use canonical agent-do manna state --json and estate --json; isolate claimant credentials per child request. Preserve Archive read-only/query_only, paging and 16 MiB page bound; preserve bridge transaction rollback and foreign configuration.

6. Split detached create/restore and exact-identity attach. Automatic pane retry must never rerun an embedded create/bootstrap command. Account for every P0 operation and every current source caller before removing its old control path.

### Acceptance

1. T7-T11 and T16 pass for migrated operations with same/different operation payloads, lost replies at dispatch boundaries, two helpers plus an external tmux writer, and token-isolation assertions.

2. No duplicate hosted session, wrong-target mutation, cross-request credential leak, lost journal event, or silently successful unknown outcome. Interrupted intent remains recoverable after app/helper restart.

3. Every classified operation has a migrated adapter, confirmation/failure fixtures, and cleanup ownership receipt. Create is separate from attach; no old per-call SSH fallback remains for these consumers.

### Verification and return

Applicable scenarios: T7, T8, T9, T10, T11, T16. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4cc6d8`.
4. Commit with `Manna: mn-4cc6d8` and run `agent-do manna done mn-4cc6d8` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.

## P4 continuation, 2026-10-30: typed read increment

P4 is claimed by `codex-01a1551127cc74a2` and remains in progress. Baseline
`5466aa6843abaa8d8445fea85949013b445a225a`; spec hash still matches R3.
Foreign dirt is recorded in `.dev/host-link-p4/baseline.json` and is preserved.
The concurrent Board path concern is resolved by canonical `mn-9eb053` being
already done and committed; its live working-directory behavior is retained.

Implemented first consumers: git snapshot, repository origin and worker
preflight use typed requests on the shared Host Link, with bounded wire parts,
strict completed-result validation, owned cancellation and independent inventory.
Local execution remains local. No writes or create/attach cutover are claimed.

Executed receipts under `.dev/host-link-p4/`: `swift-reads-all.log` reports 43
Swift test functions (66 parameterized invocations), `python-reads-all.log`
reports 47 tests on Apple Python 3.9.6, and `python-operations-315.log` reports the
4 new operation cases on Python 3.15.2. `swift-operations-2.log` repeats the real
SSH coalescing/inventory case after the final strict-result/queue-budget change.
`build-reads.log` is a successful arm64 ReleaseLocal build. No app-hosted tests,
app launches, installs, production mutations, MacBook rebuilds or pushes ran.
The first operation test failure assumed a globally installed tool was absent;
the isolated missing-executable fixture corrected that assumption and passed.

Next required work: durable mutation intent in the existing recovery model,
exact identity/conditional metadata and lifecycle actions, create/attach split,
Board/Archive/bridge adapters, remaining rich discovery, complete operation
inventory, T7-T11/T16 and final build/source gates. Do not close P4 early.

## P4 continuation, 2026-10-30: metadata mutation increment

P4 remains **in progress**. Added durable original intent in existing `app_state`,
stable mutation UUID/order, one owned mutation lane, exact-target queue guards,
metadata/model-label adapters and lost-reply reconciliation. Local paths remain
local. The journal is still the existing producer-owned journal. No schema,
installation, app launch, live session interruption or SSH configuration change.

Executed evidence under `.dev/host-link-p4/`:
- `swift-metadata-final.log`: 47 Swift functions, 70 parameter invocations, pass.
  Includes a real isolated SSH metadata mutation and durable intent fixture.
- `python-metadata-all.log`: 50 tests on Apple Python 3.9.6, pass.
- `python-metadata-315.log`: seven operation tests on Python 3.15.2, pass.
- `lint-metadata-final.log`: strict lint on core/adapters/new tests, pass.
- `build-metadata-final.log`: final ReleaseLocal build receipt, checked before commit.

The earlier failing logs are retained. Full tests exposed an SSH bootstrap
EPIPE/diagnostic race and a registry actor reentry race that lost its operation
lane; both are fixed and the full test run passes. Existing app-wide lint warnings
remain outside this increment. App-hosted tests have not run. Board, Archive,
bridge, rich discovery, lifecycle, exact detach and create/attach separation still
remain; this increment is not P4 completion.

## P4 continuation, 2026-10-30: Board and Archive increment

P4 remains **in progress**. Remote Board state/estate/actions and read-only Archive
now use typed Host Link operations. Worker preflight was already migrated. Removed
their control SSH construction. Preserved local Board execution and canonical CLI
semantics, private child credentials, Archive SQL/paging/read-only/schema behavior.
Added checked chunked request upload with Archive as its first consumer.

Evidence under `.dev/host-link-p4/`:
- `swift-board-archive-final.log`: 48 Swift functions / 71 parameter invocations,
  pass, including a real SSH request and reply spanning multiple frames.
- `python-board-archive-all.log`: 54 Apple Python tests, pass.
- `python-board-archive-315.log`: three consumer tests on Python 3.15.2, pass.
- `python-board-boot-fence.log` and `python-board-archive-errors.log`: focused
  reruns after host-identity and error-reporting refinements, checked before commit.
- `lint-board-archive.log`: strict lint on changed core, Board/Archive adapters
  and their tests, pass.
- `build-board-archive-errors.log`: final ReleaseLocal build, checked before commit.

The first fixture runs exposed incorrect fixture assumptions about canonical
estate shape and recursive CLI environment probes; failing logs remain. The tests
now check canonical fields and count actual top-level dispatches, while the real
CLI still executes. Board lost-reply recovery is proved after the fixture helper
exits, and wrong-root/changed-payload actions fail before another CLI dispatch.
No app-hosted tests, installs, live session changes or pushes. Bridge transactions,
rich discovery, verified lifecycle, exact viewer detach and create/attach separation
remain. This is not P4 completion.

## P4 continuation, 2026-10-30: bridge transaction increment

P4 remains **in progress**. Bridge operations use typed requests and the fixed
bundled transaction program. Original body persistence and private durable
before/after recovery protect interrupted installs/removals across helper restart.
Foreign edits block rollback rather than being overwritten. Successful recovery
retires backup contents. No SQL schema or live configuration changes.

Evidence under `.dev/host-link-p4/`: `python-bridge-all.log` has 59 passing Apple
Python tests; `python-bridge-315.log` has five passing Python 3.15 bridge tests;
`swift-bridge-all.log` has 50 passing Swift functions (73 parameter invocations),
including the real production bridge manifest over isolated SSH; strict lint is
in `lint-bridge.log`; final ReleaseLocal build in `build-bridge-final.log`.
Earlier failed Swift fixture compilation is retained in `swift-bridge-1.log`.
No app-hosted tests, installs, live session interruption or pushes. Rich discovery,
verified lifecycle, exact viewer detach and detached-create/exact-attach remain.

## P4 continuation, 2026-10-30: discovery and session action increment

P4 remains **in progress**. Typed rich discovery now completes the Hosts detail
pass; remote lifecycle retains immutable observed identity; viewer repair detaches
only its own terminal UUID. Removed their per-call SSH paths and unused broad
session detach/title shell builders. Local discovery/classification shares the
fixed inspector resource. Local lifecycle remains local. tmux versions before 3.8
explicitly refuse viewer detach because they cannot prove per-client token
ownership with I/e; no upgrades or live changes occurred.

Evidence under `.dev/host-link-p4/`: `python-session-all.log` has 65 passing Apple
Python tests; `python-session-315.log` has six passing Python 3.15 session tests;
`swift-session-all.log` has 51 passing Swift functions / 74 parameter invocations;
`python-session-source.log` has six passing ownership gates; `lint-session-final.log`
is strict lint for new/changed boundaries and tests; `lint-session-existing.log`
records existing warnings in the large session/store files. `build-session-2.log`
is the successful ReleaseLocal build, including the bundled zsh resource.

Retained failures include the fixture's unsupported ping command, a real tmux
L: outer-context race caught by the external-viewer-move test, and an app compile
error referencing a locally scoped error callback. All were corrected and checked.
No app-hosted tests or installs. Detached creation, exact attach-only retry,
complete operation inventory and final P4 acceptance still remain.
