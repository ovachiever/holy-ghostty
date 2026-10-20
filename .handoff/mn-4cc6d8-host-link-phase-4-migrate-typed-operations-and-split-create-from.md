---
workflow: 2
manna: mn-4cc6d8
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 4] Migrate typed operations and split create from terminal attach'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at 7039113e1ffc8449a1fad392be0b6756c8869e5f; sha256:a3b36401669e331c31ab8604b00906539ea3356cfdc3133121f5d78d20e678ef; R3 explicit implementation authorization, no historical leak investigation
binding: sha256:94a4c3fafe56b092419864efa8063c7507f917100fa5c278fb22f010caede863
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
