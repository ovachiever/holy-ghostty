---
workflow: 2
manna: mn-fd3980
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 0] Implement wire and bootstrap boundaries'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:1926c57970eacaa72dbe5fdaf25c9f10fa8e2b264245c256898c052ccf5097ab
---

# Handoff: [HOST LINK][PHASE 0] Implement wire and bootstrap boundaries

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-fd3980
```

## Scope

[HOST LINK][PHASE 0] Implement wire and bootstrap boundaries

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation

## Work order

### Authority

Erik explicitly authorized these build-order updates and implementation on 2026-10-19; see spec section 18.2. Historical-leak investigation and another approval/review cycle are not prerequisites. Respect the item dependencies and claim ownership before coding. Isolated implementation tests are authorized; live app-hosted tests, installs, route changes and large-surface runs retain the coordinated-window requirements. No live SSH/tmux session interruption, push or sshd/Tailscale change.

### Inputs and dependencies

Canonical R3 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-18, committed at `7039113e1ffc8449a1fad392be0b6756c8869e5f`. Specification SHA-256: `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Parent: `mn-c9746b`. Review history and current authorization: sections 18.1/18.2.

Prerequisites: `mn-cdfbf4`. Verify canonical state and do not steal a claim.

### Deliverables

1. Implement the first production wire/bootstrap primitives used by the host helper and client: bounded incremental JSON frames, strict envelope/version/generation validation, exact source length/digest bootstrap, and preservation of protocol bytes following the source. Keep functions/modules limited to the first consumer.

2. Implement the atomic streamed-inventory contract: begin, ordered bounded chunks, end count/digest/coverage validation. Large fleets span frames; no total healthy-inventory byte ceiling. Truncation or malformed input never commits empty authoritative state.

3. Run focused executable fixtures on the production primitives, including fragmented input, malformed/oversized/deep/duplicate-key data, wrong version/generation, bootstrap truncation/digest failure and complete large-inventory assembly. Record the actual fixture runtime and supported Python 3.9 compatibility.

4. Document the operational policies introduced by this code beside their implementation/tests. Replacement process cleanup, real tmux text codec and SSH lifecycle belong to P1 before consumer activation. Do not investigate the historical leak, require both production hosts, inventory all future operations, or prove the pane seam here.

### Acceptance

1. Production wire/bootstrap code and focused T4/T6/T9 fixtures execute with honest counts. Exact length/digest boundaries preserve subsequent input and reject invalid sources before execution.

2. Streamed snapshots preserve all identities in a generated 1,000-session/4,000-pane fixture. Truncated, malformed, wrong-generation or mismatched count/digest/coverage cannot publish authoritative absence. Synthetic rows are not claimed as physical fleet acceptance.

3. Introduced bounds have a named failure rationale and boundary tests; no live user SSH/tmux objects are touched. P0 completion proves these boundaries only, not remote Hosts or the P1/P2 end-to-end milestone.

### Verification and return

Applicable scenarios: T4 (wire/snapshot), T6 (bootstrap/version), T9 (input bounds). Run focused safety cases for the capability being introduced; sustained/full-scale certification remains P7. Record exact source/runtime, commands, executed counts and failures in `.dev/`; distinguish synthetic, compiled, executed and installed evidence. Update/seal this handoff and commit owned paths with its Manna trailer. Do not mark done with required checks missing. Preserve foreign changes and live sessions.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-fd3980`.
4. Commit with `Manna: mn-fd3980` and run `agent-do manna done mn-fd3980` only after the work is verified.

## R3 authority and propagation

Pinned to `7039113e1ffc8449a1fad392be0b6756c8869e5f`, sha256 `a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef`. Erik authorized implementation and excluded historical-leak investigation. Dependencies are preserved; P1/P2 share the first useful milestone. Supersedes the R2 work-order wording, without claiming independent signature or installed acceptance.
