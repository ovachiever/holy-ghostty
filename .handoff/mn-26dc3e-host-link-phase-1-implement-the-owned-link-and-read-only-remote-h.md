---
workflow: 2
manna: mn-26dc3e
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 1] Implement the owned link and read-only remote Hosts'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:c82e161cc922c1b4b569616903283a29eee83669507299570a27c5f001e1f368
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
