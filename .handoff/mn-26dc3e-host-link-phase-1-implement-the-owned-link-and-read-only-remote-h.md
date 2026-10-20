---
workflow: 2
manna: mn-26dc3e
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 1] Implement the owned link and read-only remote Hosts'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
binding: sha256:621c9bbf797c002eed4349c3c4681d6e1c071884099fdd742b9cbe6ea4187fc5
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only

## Work order

### Authority

Do not implement or execute application tests until approval item mn-cdfbf4 closes with the focused independent delta receipt and Erik's explicit ratification/implementation go, and all blockers below are satisfied. This documentation revision is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the spec's coordinated window.

### Inputs and dependencies

Canonical R2 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10-13, 16.2, 17, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit/authorship record: `mn-8bb8f7`. Supplied independent review and R2 dispositions: spec section 18.1. Parent: `mn-c9746b`.

Prerequisites: `mn-fd3980`. Verify current canonical state and the accepted spec pin before claiming; do not steal a claim.

### Deliverables

1. Implement the registry, owned foreground SSH/local transport, bundled helper bootstrap, framing, generation fencing, health state machine, scheduler and request/child accounting using the validated P0 policy register. Control transport must have no ownership API for pane masters. Enforce bounded frames, queues and workers without imposing a total healthy-fleet snapshot ceiling.

2. Implement fast per-socket census, exact server/session identity, bounded snapshot assembly and ordered state differences, per-component freshness, and retained stale rows. Migrate only remote Hosts authority. Keep local consumers and all mutation/create capabilities on their current paths until their assigned phases.

3. Test production parser fragmentation, malformed frames, queue and output limits, inherited pipes, owned cleanup/reap, worker isolation, reconnect and resnapshot. No per-request SSH fallback or additional steady-state control channel opens.

4. Add independent transport/process counters and a source ownership check that can be extended during later migrations. Explicit rollback restores the prior version; it does not run two authorities or touch pane attachments.

### Acceptance

1. Focused replacement-path T1, T2-E, T3-E, T4-T6, applicable T9 and T10 execute and pass. Keep cleanup, cancellation, reconnect, malformed-input, coverage and resource-conservation tests; record exact builds and executed case counts.

2. T2-E uses a small real isolated SSH/tmux fixture for repeat lifecycle/accounting checks and a generated 1,000-session/4,000-pane inventory through the production parser, assembly and scheduler. Vary encoded bytes across the withdrawn cache threshold. Preserve every identity and complete valid coverage, prove zero per-RPC SSH opens and restored idle descriptors, and report operation/byte counts. Label generated rows as synthetic. T2-S's 100,000-cycle real-fleet exercise and T3-S repetition belong to P7 and do not block P1.

3. Remote Hosts shows truthful complete/partial/unavailable state and recovers authority only after a valid full snapshot. All write/create operations remain unavailable through the new link; live terminal identities are preserved.

### Verification and return

Acceptance scenarios: T1, T2-E, T3-E, T4, T5, T6, T9, T10. Section 17's explicit -E/-S split controls test placement: focused safety cases are early; sustained/full-scale certification is P7. The full scenario definitions and section 12.3 policy authority remain binding. Save receipts under `.dev/`; record exact source/build/helper digests, commands, actual executed test counts, denominators, failures and uncertainty. Update and seal this canonical handoff; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-26dc3e`.
4. Commit with `Manna: mn-26dc3e` and run `agent-do manna done mn-26dc3e` only after the work is verified.

## R2 review propagation

- Refreshed to specification commit `e04fee411ba48e9764b04a3fb5083dd75492c149` and digest `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1` after the supplied independent review.
- Scope and acceptance above replace the earlier unmeasured-budget and early-certification wording. Current blockers, ownership and lifecycle status were preserved.
- This is a documentation update. No application test, implementation result, independent delta approval or human ratification is claimed.
