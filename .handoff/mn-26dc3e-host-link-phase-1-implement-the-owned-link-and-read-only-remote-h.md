---
workflow: 2
manna: mn-26dc3e
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 1] Implement the owned link and read-only remote Hosts'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:c3933509e4b26ecb6a412e95ebfe33a512ce6dac1e107c4308c8daf4cbb13070
---

# Handoff: [HOST LINK][PHASE 1] Implement the owned link and read-only remote Hosts

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-26dc3e
```

## Scope

[HOST LINK][PHASE 1] Implement the owned link and read-only remote Hosts

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-fd3980`. Verify canonical state and do not steal a claim.

### Deliverables

1. Build the owned foreground SSH transport, helper lifecycle, handshake, state machine and request/child accounting on P0 primitives. Use only abstractions the remote Hosts consumer needs. Keep local production execution unchanged and the control owner unable to terminate pane masters. Validate connect/collection policies with this implementation.

2. Implement fast per-socket census, lossless real-tmux field encoding, exact server/session identity, streamed snapshot assembly, component freshness and retained stale rows. Migrate only remote Hosts authority. Complete snapshots suffice initially; deltas require demonstrated need. Prove codec/bootstrap and cleanup before activation.

3. Test production parser fragmentation, malformed frames, queue and output limits, inherited pipes, owned cleanup/reap, worker isolation, reconnect and resnapshot. No per-request SSH fallback or additional steady-state control channel opens.

4. Add independent transport/process counters and a source ownership check that can be extended during later migrations. Explicit rollback restores the prior version; it does not run two authorities or touch pane attachments. Together with P2 this forms the first useful end-to-end milestone; keep separate small verified commits. Record actual runtime identities in fixtures/handshake instead of blocking coding on production-host probes.

### Acceptance

1. Focused replacement-path T1, T2-E, T3-E, T4-T6, applicable T9 and T10 execute and pass. Keep cleanup, cancellation, reconnect, malformed-input, coverage and resource-conservation tests; record exact builds and executed case counts.

2. T2-E uses a small real isolated SSH/tmux fixture for repeat lifecycle/accounting checks and a generated 1,000-session/4,000-pane inventory through the production parser, assembly and scheduler. Vary encoded bytes across the withdrawn cache threshold. Preserve every identity and complete valid coverage, prove zero per-RPC SSH opens and restored idle descriptors, and report operation/byte counts. Label generated rows as synthetic. T2-S's 100,000-cycle real-fleet exercise and T3-S repetition belong to P7 and do not block P1.

3. Remote Hosts shows truthful complete/partial/unavailable state and recovers authority only after a valid full snapshot. All write/create operations remain unavailable through the new link; live terminal identities are preserved. This focused Hosts step may land independently; the combined milestone remains open until P2 proves the real agent-state/journal path through reconnect.

### Verification and return

Applicable scenarios: T1, T2-E, T3-E, T4, T5, T6, T9, T10. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-26dc3e`.
4. Commit with `Manna: mn-26dc3e` and run `agent-do manna done mn-26dc3e` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.

## Implementation receipt, 2026-10-22

P1 implementation and focused validation are complete. Remote Hosts now uses
`HolyHostLinkHostsAdapter` and the owned foreground transport. The helper is
bundled, digest verified and executed in memory; it has no write operations.
The registry/actor fence generations and hold retirement slots through reap.
Core inventory uses three fixed local tmux calls per socket, exact server/session
identities, lossless quoting, streamed rows/parts, scoped coverage and retained
stale presentation. No per-RPC SSH opens or legacy fallback are present in this
consumer. Policies and protocol are in `Remote/HostLink/POLICY.md`.

Local Hosts and interactive panes retain their existing paths. Monitoring,
Sync, rich metadata and the journal remain later phases. P1 does not stamp the
legacy rich-discovery completion timestamp or feed core-only rows into its
metadata merge. The separate false-empty fix `mn-92f3fc` is still independent.

### Exact evidence

- Runtime: Studio macOS 26.6.1; Apple Swift 6.3.1; Apple Python 3.9.6 and Homebrew
  Python 3.15.0; tmux 3.8; OpenSSH 10.3p1. All live integration resources were
  private test sockets/processes. No MacBook connection or installed app change.
- `swift test --package-path macos --scratch-path .dev/host-link-swift`:
  **31 test functions passed**, including 54 invocations when parameterized cases
  are counted, in 19.482 s. Final cases include direct helper death and a refresh
  arriving during a suspended wake-notification callback.
- `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v`:
  **31 tests passed** on 3.9.6, 5.694 s. The same command with `python3`:
  **31 tests passed** on 3.15.0, 5.618 s. These include real rename-during-census,
  tmux restart with reused IDs/new epoch, byte-level codec, source ownership,
  slow output, cancellation and inherited-pipe cleanup cases.
- Real local collection: 20 sweeps, 3 panes, exactly 60 inventory CLI children,
  one helper, balanced spawn/reap counters; about 0.46 s on each runtime.
- Real SSH: 10 refreshes on one accepted server session, then intentional death
  of only the owned client and fresh resnapshot on a second session. Independent
  sshd log counted exactly 2 accepted command sessions under `MaxSessions 1`.
  Separate real wrong-host-key and wrong-user attempts were blocked before
  opening a command session. The surviving tmux session identity was unchanged.
- Synthetic scale, explicitly not a real fleet: 1,000 sessions / 4,000 panes,
  75,099,570 retained bytes, 75,822,314 wire bytes, including a 200,000-byte field,
  all complete through the production collector scheduler/framing/assembler.
  Small real rows and this generated workload span the withdrawn 64 MiB limit.
- FD checks: direct `/dev/fd` baseline restored after the repeated lifecycle,
  owner descriptor count 0 after retirement, normal shutdown exits 0. Deliberate
  SIGKILL cases are counted separately from clean exits. Request terminal counts
  conserve dispatched requests across cancellation/reuse.
- Strict SwiftLint for every changed Swift file passed; `git diff --check`
  passed. ReleaseLocal app build passed, including the existing core verification
  build phase. Debug app test bundle compilation passed. **Zero app-hosted tests
  executed.** The app was not launched, installed, or pushed.

Build commands (repository root):

```sh
xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty \
  -configuration ReleaseLocal -derivedDataPath .dev/host-link-p1/xcode \
  SYMROOT=/Users/erik/Custom-Coding/holy-ghostty/.dev/host-link-p1/release-products build
xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty \
  -configuration Debug -derivedDataPath .dev/host-link-p1/xcode \
  SYMROOT=/Users/erik/Custom-Coding/holy-ghostty/.dev/host-link-p1/products \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:GhosttyTests/HolyHostsDiscoveryTests build-for-testing
```

Helper SHA-256:
`73c5a91c21fbdab244c7b9e927fb2d945c95a8f6eeff6d08642566f4b1dad2c6`.
Bootstrap SHA-256:
`d023024d5abf0cb1b13100fda8f7cfb24b5330da40d18c6612f72c8b126c1217`.
Both exactly match the built ReleaseLocal bundle. Source hashes, raw logs and a
machine-readable receipt are under `.dev/host-link-p1/`; checked-in source and
this handoff are the durable gate record. Fixture private keys are not exported.
The build used the shared checkout; unrelated Archive/Claude edits were
preserved and excluded from the P1 commit.

### Failures found and resolved

1. Erik's Python crash reports at 11:25 came from our Swift tests. The initial
   daemon stdin reader held a buffered-I/O lock during Python finalization,
   causing SIGABRT. The protocol loop now owns nonblocking reads of the same
   bootstrap buffer. Shutdown while stdin stays open must exit 0, and Swift
   metrics distinguish clean exits from signals. Both runtimes pass; the latest
   Python diagnostic remained the pre-fix 11:25:24 report when checked.
2. Fast cancellation exposed Darwin EPERM for zombie-only process groups.
   Cleanup now proves owned-child reap and group disappearance with signal 0;
   any remaining group fails closed. It never sends a destructive signal after
   reap. Ten direct cancellation cycles and Swift cancel/reuse pass.
3. The initial real-SSH fixture cleanup blocked in Foundation `waitUntilExit`.
   Its owned endpoints now close explicitly and asynchronous bounded exit
   observation completes. No live user session was involved.
4. Final review found a generation race across an awaited observer callback.
   Retirement is now reserved before publishing stale state and tied to the
   captured process identity. A refresh during that callback cannot reuse the
   retiring process or cause old cleanup to close its replacement. The focused
   reentrant wake test and full final suite pass.
5. An initial ReleaseLocal test-bundle compilation failed because that release
   module lacks `-enable-testing`. The scheme's canonical Debug test
   configuration compiled successfully. Both receipts are retained; this is not
   an app-hosted execution pass. That failed ReleaseLocal test attempt also left
   an unsigned test plug-in in its build product, so final release builds use a
   separate `release-products` output tree. The contaminated test artifact is
   retained; no signing gate is bypassed. Initial Swift compile/lint and fixture assertion
   errors were corrected before the final passing checks.

### Remaining program work

P2 `mn-fc9773` adds the actual agent-state/journal path. P1/P2's combined milestone
is not complete until P2 passes. P3-P7 retain their existing dependencies and
installed two-host/fleet/soak gates. No claim is made of 1,000 real attachments,
production UI acceptance, historical leak proof, or final installed reliability.
