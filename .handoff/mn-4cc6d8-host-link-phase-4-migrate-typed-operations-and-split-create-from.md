---
workflow: 2
manna: mn-4cc6d8
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 4] Migrate typed operations and split create from terminal attach'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:02566650e44bd532872c5bf607f02dff0993571c2ff654906b984e5ce1eeff1d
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

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 10-14, 15.2, 16-17, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-72ffc6`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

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

Acceptance scenarios: T7, T8, T9, T10, T11, T16. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4cc6d8`.
4. Commit with `Manna: mn-4cc6d8` and run `agent-do manna done mn-4cc6d8` only after the work is verified.
