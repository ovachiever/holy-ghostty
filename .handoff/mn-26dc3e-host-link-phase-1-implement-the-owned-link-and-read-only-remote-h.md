---
workflow: 2
manna: mn-26dc3e
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 1] Implement the owned link and read-only remote Hosts'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:9a0773ed326b4b6ffa5f37a7dd53e03f648d9a969775bf2e97cdff893d8ed116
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10-13, 16.2, 17, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-fd3980`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. Implement the registry, owned foreground SSH/local process transport, bundled helper bootstrap, negotiated framing, policy values, generation fencing, health state machine, scheduler, and request/child accounting. Control transport must have no ownership API for pane masters.

2. Implement fast per-socket census, exact server/session identity, bounded snapshot assembly and ordered state differences, per-component freshness, and retained stale rows. Migrate only remote Hosts authority. Keep local consumers and all mutation/create capabilities on their current paths until their assigned phases.

3. Test production parser fragmentation, malformed frames, queue and output limits, inherited pipes, owned cleanup/reap, worker isolation, reconnect and resnapshot. No per-request SSH fallback or additional steady-state control channel opens.

4. Add independent transport/process counters and a source ownership check that can be extended during later migrations. Explicit rollback restores the prior version; it does not run two authorities or touch pane attachments.

### Acceptance

1. T2-T6 and T10 pass, plus the replacement-path T1 cleanup and relevant T9 framing/codec cases; receipts state executed counts and exact builds.

2. At 1, 100, and 1,000 sessions, the 100,000-cycle T2 exercise proves one control connection/session per helper lifetime, zero per-RPC SSH opens, balanced accounting, stable idle descriptors, and bounded retained memory.

3. Remote Hosts shows truthful complete/partial/unavailable state and recovers authority only after a valid full snapshot. All write/create operations remain unavailable through the new link; live terminal identities are preserved.

### Verification and return

Acceptance scenarios: T1, T2, T3, T4, T5, T6, T9, T10. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-26dc3e`.
4. Commit with `Manna: mn-26dc3e` and run `agent-do manna done mn-26dc3e` only after the work is verified.
