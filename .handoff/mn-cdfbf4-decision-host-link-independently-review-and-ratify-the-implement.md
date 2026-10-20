---
workflow: 2
manna: mn-cdfbf4
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[DECISION][HOST LINK] Record implementation go and propagate R3'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:439ed09970e6984e4ea7642f224c36f48ec3a0e54c8bbcf6d667aa72a27c4b20
---

# Handoff: [DECISION][HOST LINK] Record implementation go and propagate R3

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-cdfbf4
```

## Scope

[DECISION][HOST LINK] Record implementation go and propagate R3

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: none; record the explicit go and propagation. Verify canonical state and do not steal a claim.

### Deliverables

1. Record the supplied independent R2 review and subsequent pruning review without inventing an external signature for R3. Section 18.2 records the explicit user instruction: "I do not need to investigate the leak; I'd like to wrap this up, can we update the build orders as needed and begin building". This supersedes the old pending-review and historical-reproduction gates.

2. Commit the narrowed R3 specification, repin the parent and all nine actionable work orders, preserve the dependency graph, and seal every handoff. No additional review or human confirmation is a dispatch prerequisite.

3. Close this decision after propagation is verified and begin P0. Implementation and isolated tests are authorized. Protect live sessions; no app install, push, sshd/Tailscale change or uncoordinated app-hosted test is implied.

### Acceptance

1. The exact R3 spec commit/digest and user instruction are durable; historical reviews are attributed accurately. No old-leak investigation remains a build prerequisite.

2. All ten implementation records share the R3 source pin, nine handoffs have valid bindings, and the eleven blocker edges are preserved.

3. P0 is executable implementation work; P1/P2 have one shared end-to-end acceptance milestone. Pane feasibility gates only P5; local-helper migration is optional.

### Verification and return

Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-cdfbf4`.
4. Commit with `Manna: mn-cdfbf4` and run `agent-do manna done mn-cdfbf4` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.
