---
workflow: 2
manna: mn-fc9773
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 2] Migrate remote monitoring while preserving host journal truth'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:a1a036d6faaec637e57da59f5d07e40e64dad801793b66c5dfd8206a77621a0d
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
