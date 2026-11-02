---
workflow: 2
manna: mn-f2e102
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 5] Implement safe pane pooling and attachment accounting'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:a5b199934bfdb7ffb80625801dec8b3e3b6665966b8eee80a471758d3ca906d5
---

# Handoff: [HOST LINK][PHASE 5] Implement safe pane pooling and attachment accounting

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-f2e102
```

## Scope

[HOST LINK][PHASE 5] Implement safe pane pooling and attachment accounting

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-4cc6d8`. Verify canonical state and do not steal a claim.

### Deliverables

1. Entry gate owned by P5: prove the installed-client pane launch-status seam on supported clients. Distinguish process spawn, channel acceptance, attach preparation, exact attached client identity and termination. A failed seam blocks pane pooling only, never earlier control-link work.

2. After the P5 entry gate proves the installed-client feedback seam and P4 separates creation from attachment, implement pane-only master ownership, reservation/lease accounting, explicit launch stages, fair paced opens, adaptive allocation, and per-route circuit breaking.

3. Treat generic channel rejection as evidence, not a measured capacity. Fence a suspect master, preserve existing attachments, and permit one controlled fresh-master attempt for a proven not-started attachment. A fresh rejection stops expansion.

4. Drain without rebalancing active panes. Retire only exact owned masters with proven zero active, pending, uncertain leases and attached channels. Never adopt, unlink, kill, or close unknown/busy masters during migration or rollback.

5. Remove the fixed total surface cap only with bounded scheduling in place. Preserve renderer input, resize, signals, PTY and exit behavior, and pane keepalive policy. The control link and the pool remain separate rollback units.

### Acceptance

1. The pane launch-status seam is proven before enabling the pool. T13-E/T14 and relevant T15 accounting pass on supported clients with isolated MaxSessions 1 and 10, using enough real lightweight attachments to cross allocation, rejection, retry and drain boundaries. Existing panes remain usable, lease/channel accounting balances, and the opening policy has its section 12.3 rationale and test receipt.

2. No fixed total-pane admission ceiling, lost batch row, blind create retry or uncontrolled handshake burst remains. Preserve renderer input/resize/signals/exit, exact client identity and idle cleanup. Record timing and FD/PTY/renderer-memory baselines for the certification target card; do not use the withdrawn 3/8/180-second targets as gates.

3. P5 proves pool behavior, not the requested real-fleet capacity. The 1,000 actual attachments at MaxSessions 1/10/110 are T13-S work in P7. Keep that product requirement unaccepted until P7 passes; named resource exhaustion is a failed certification, never a partial pass or substituted model-row result.

### Verification and return

Applicable scenarios: T13-E, T14, T15. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-f2e102`.
4. Commit with `Manna: mn-f2e102` and run `agent-do manna done mn-f2e102` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.

## P5 implementation return, 2026-11-02

Implementation base: `8d505f5ee3d1e00a8af67f03f5020ad94722890b`.
Implementation commit: `704454589f3d972b8983042716257856c294c60b`.
Canonical board state: **done**, closed by the claimant after the successful
Manna closure assessment on 2026-11-02. P5's blocker was removed from P7.
Erik requested P5 through completion. This return covers source, isolated execution
and local builds. Installed two-machine and full-fleet acceptance remain P7.
The obsolete P0 reference in deliverable 2 is corrected to this phase's entry
gate, consistent with deliverable 1 and R3; no new investigation gate was added.

### Delivered behavior

1. The app retains queued rows before creating their renderer process/PTY. At
   most four opens are unresolved globally and one per route. User reattach and
   batch work alternate fairly; no fixed total-pane limit remains on this path.
2. One private local owner per application generation owns pane-only foreground
   OpenSSH masters and leases. It records spawn, channel acceptance, exact remote
   preparation/client identity, exit/reap and channel-close evidence. Terminal
   I/O stays directly between OpenSSH and the renderer PTY.
3. A proven pre-execution refusal permits one fresh-master attempt after reap.
   A second failure stops that route's queued wave. Existing attachments keep
   their masters. Unknown feedback/channels retain uncertain ownership; they
   never authorize closing a busy master. Only proven idle owned masters retire.
4. Viewer proof uses the shared control connection and its own read worker, so
   stalled enrichment cannot occupy the proof worker. No per-question SSH path
   or silent legacy pane fallback remains. The unused legacy files stay for P6.
5. All server identity producers now share `holy_host_identity.py`. The real
   attachment tests exposed tmux's mutable socket ctime; the corrected epoch uses
   stable boot/process/socket coordinates. Old bindings are not silently adopted.

### Executed verification and target card

- Entry seam: real loopback SSH with MaxSessions 1 and 10, exact channel/client
  proof, non-executed rejection marker and zero remaining session channels after
  close. Measured before pool enablement: `.dev/host-link-p5/seam.json`.
- Swift: **57 test functions / 80 invocations, six suites**, all passed. Includes
  real Swift owner + shared registry + PTY, exactly one control and one pane SSH
  session despite repeated checks, plus 1,001 synthetic queued rows.
- Python: **87 tests on each of 3.9.6 and 3.15.2**, all passed. Nine focused pool
  tests per runtime also passed after improving measurement labels/counts.
- T13-E/T14/T15: MaxSessions 1 uses three simultaneous real attachments plus one
  after drain; MaxSessions 10 uses twelve plus one. Spawn/reap/release totals are
  6/6/6 and 14/14/14; masters start/reap 4/4 and 3/3. Input, Ctrl-C, resize, exit
  status and the remote pane PID survive allocation/drain. No unknown lease in
  the successful runs. Separate injected unknown cases preserve their masters.
- Five real routes reach the global opening width of four. A fresh rejection
  stops six queued requests after one expansion while the prior terminal works.
  Unsupported diagnostic versions and unaccounted channels fail closed.
- Final ReleaseLocal arm64 build and strict deep signature verification pass.
  Debug `build-for-testing` also passes with 15 selected app suites; these are
  compilation results, with zero app-hosted test executions.
  Nine new/modified boundary Swift files pass strict lint. The other six edited
  Swift files retain two existing warnings (nine-parameter helper and large
  tuple); no new violation. The repository build-contract test passes.
- Exact runtimes: macOS 26.6.1 (25G76), Xcode 26.4.1, Swift 6.3.1,
  OpenSSH_10.3p1, tmux 3.8. Detailed commands, hashes and build/test receipts:
  `.dev/host-link-p5/verification.json`.

`.dev/host-link-p5/CERTIFICATION-TARGET.md` distinguishes real attachments from
synthetic queued rows and records timing, numeric descriptors, PTY pairs and
process RSS. The read-only installed app RSS baseline is not renderer-only
allocation. Renderer/GPU/full-fleet cost remains P7's coordinated measurement.
The withdrawn latency figures are not acceptance gates.

### Compatibility and remaining acceptance

The feedback adapter currently supports OpenSSH_10.3p1 with C-locale diagnostics
and tmux 3.8+ exact client identity. Other versions report a concrete unsupported
error; they do not fall back. MacBook runtime compatibility is not yet certified.
Each live pane has a local Python driver, measured at roughly 20-21 MiB on Apple
3.9 in this fixture; that is not the total per-pane memory cost. Opening permits
bound waiting process creation, not the lifetime number of panes.

No app-hosted tests were executed. Neither installed app was changed or launched;
no MacBook rebuild, user-session signal, production sshd/Tailscale change or push
occurred. Tests use only UUID-owned fixture resources. P6 `mn-21f123`, P7
`mn-5eb745`, its two field checks and parent `mn-c9746b` remain open. The separate
false-empty item `mn-92f3fc` is not closed by this phase.

Prior failed attempts remain in `.dev/host-link-p5/`: fixture quoting/draining,
short pipe reads, source-literal encoding, mutable socket identity, compile/lint
and a test's incorrect assumption that process termination proved channel close.
Successful receipts are labeled separately; no failure was converted into a pass.

**TL;DR (12th grade):** P5 replaces the old pane limit with an owned connection
pool that expands safely and keeps existing terminals intact. Its real isolated
SSH tests and local build pass. It is not installed, and 1,000 live terminal
windows remain an explicit P7 test.
