---
workflow: 2
manna: mn-4cc6d8
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 4] Migrate typed operations and split create from terminal attach'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only
binding: sha256:39cc2e2cdaf01306380f5f999fc25e39a1cc9a1f79ad8c7a309aff6a0ac6c665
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at e04fee411ba48e9764b04a3fb5083dd75492c149; sha256:36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1; R2 independent-review corrections, documentation only

## Work order

### Authority

Do not implement or execute application tests until approval item mn-cdfbf4 closes with the focused independent delta receipt and Erik's explicit ratification/implementation go, and all blockers below are satisfied. This documentation revision is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the spec's coordinated window.

### Inputs and dependencies

Canonical R2 spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10-14, 15.2, 16-17, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit/authorship record: `mn-8bb8f7`. Supplied independent review and R2 dispositions: spec section 18.1. Parent: `mn-c9746b`.

Prerequisites: `mn-72ffc6`. Verify current canonical state and the accepted spec pin before claiming; do not steal a claim.

### Deliverables

1. Migrate metadata/model/title writers, create/restore, verified lifecycle operations, exact viewer detach, git/repository origin, Board state/estate/actions and worker preflight, bridge transactions, and read-only Archive through typed adapters. Preserve existing confirmations and business semantics; no generic shell verb.

2. Persist original mutation intent and operation identity in the existing recovery model before dispatch. Use exact account/socket/server epoch/session identity, conditional tmux ordering, payload checks, and reconciliation for lost replies. Never automatically replay ambiguous mutations or kill a same-name replacement.

3. Prove safe transient-worker cleanup for each mutation before admitting it. Any necessary persistence/schema change requires its own approved migration before implementation. An unsupported cleanup proof blocks that operation and phase completion.

4. Use canonical agent-do manna state --json and estate --json; isolate claimant credentials per child request. Preserve Archive read-only/query_only, paging and 16 MiB page bound; preserve bridge transaction rollback and foreign configuration.

5. Split detached create/restore and exact-identity attach. Automatic pane retry must never rerun an embedded create/bootstrap command. Account for every P0 operation and every current source caller before removing its old control path.

### Acceptance

1. T7-T11 and T16 pass for migrated operations with same/different operation payloads, lost replies at dispatch boundaries, two helpers plus an external tmux writer, and token-isolation assertions.

2. No duplicate hosted session, wrong-target mutation, cross-request credential leak, lost journal event, or silently successful unknown outcome. Interrupted intent remains recoverable after app/helper restart.

3. Every classified operation has a migrated adapter, confirmation/failure fixtures, and cleanup ownership receipt. Create is separate from attach; no old per-call SSH fallback remains for these consumers.

### Verification and return

Acceptance scenarios: T7, T8, T9, T10, T11, T16. Section 17's explicit -E/-S split controls test placement: focused safety cases are early; sustained/full-scale certification is P7. The full scenario definitions and section 12.3 policy authority remain binding. Save receipts under `.dev/`; record exact source/build/helper digests, commands, actual executed test counts, denominators, failures and uncertainty. Update and seal this canonical handoff; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4cc6d8`.
4. Commit with `Manna: mn-4cc6d8` and run `agent-do manna done mn-4cc6d8` only after the work is verified.

## R2 review propagation

- Refreshed to specification commit `e04fee411ba48e9764b04a3fb5083dd75492c149` and digest `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1` after the supplied independent review.
- Scope and acceptance above replace the earlier unmeasured-budget and early-certification wording. Current blockers, ownership and lifecycle status were preserved.
- This is a documentation update. No application test, implementation result, independent delta approval or human ratification is claimed.
