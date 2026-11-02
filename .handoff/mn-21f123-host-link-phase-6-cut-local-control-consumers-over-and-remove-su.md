---
workflow: 2
manna: mn-21f123
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 6] Remove superseded paths and verify local contracts'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:64ee2437acf746225b55f200fbe50c26493126f223a04ea51524f70cd23e8c32
---

# Handoff: [HOST LINK][PHASE 6] Remove superseded paths and verify local contracts

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-21f123
```

## Scope

[HOST LINK][PHASE 6] Remove superseded paths and verify local contracts

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik authorized implementation on 2026-10-19 and added an explicit gate on 2026-11-02: focused repair first, cleanup only after re-auditing that repair. P6 must not start until repair `mn-8136c6` and independent re-audit `mn-1e3562` are complete and the review is accepted. Historical-leak investigation remains excluded. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: completed P4 `mn-4cc6d8`, plus accepted repair re-audit `mn-1e3562` (which depends on `mn-8136c6`). Verify canonical state and do not steal a claim.

### Deliverables

1. Verify retained local consumers and migrated remote consumers against their shared identity, coverage, journal, failure and confirmation contracts. Keep local execution in place unless measured simplification justifies a separately recorded implementation choice; helper symmetry alone is not a requirement.

2. Remove superseded remote-control command builders and wrappers only after their last caller migrates. Preserve local behavior, independent producer journal writes, route validation, diagnostics and process ownership. Pane wrapper/admission deletion belongs to P5.

3. Scan production process execution, SSH strings, injected managers and nested helper calls for remaining owners. Fail a source check when a migrated remote consumer constructs legacy per-request control SSH. Retained local execution is legitimate, not a fallback.

### Acceptance

1. Applicable T16 semantic contracts and relevant regression suites execute for retained local and migrated remote implementations. No mandatory local-helper rewrite or extra IPC is introduced without its justification.

2. Every removed path has no remaining production caller and its responsibilities have tested owners. No independent host journal writer or pane transport is accidentally removed.

3. Ownership scan and source checks pass. The original P4 branch dependency remains, but the 2026-11-02 repair re-audit gate now applies before any cleanup. Preserve existing confirmation, identity and recovery semantics.

### Verification and return

Applicable scenarios: T16. Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-21f123`.
4. Commit with `Manna: mn-21f123` and run `agent-do manna done mn-21f123` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.

## Current gate, 2026-11-02

The user's later instruction, "cleanup will only occur after we reaudit the repair work," supersedes the earlier no-further-review language for P6. This handoff update records the gate only. P6 is unclaimed and no legacy cleanup has begun.
