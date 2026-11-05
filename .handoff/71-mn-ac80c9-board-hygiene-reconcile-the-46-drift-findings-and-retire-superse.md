---
workflow: 2
manna: mn-ac80c9
track: mn-5db142
source: Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
base_commit: f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
scope: '[RELEASE][BOARD] Repair current work-order integrity and release dependencies'
inputs:
- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
binding: sha256:52d8732c24b1b7e9ff8d97793620ec80cf5a12b074ae0fb9d223041e907abb3c
---

# Handoff: [RELEASE][BOARD] Repair current work-order integrity and release dependencies

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-ac80c9
```

## Scope

[RELEASE][BOARD] Repair current work-order integrity and release dependencies

## Inputs

- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
- Earlier instructions and receipts remain in Git history; this work order supersedes their stale execution wording.

## Work order

Repair current board defects that prevent valid work orders, canonical sync, or truthful release readiness. Review before sealing; preserve peer work and historical evidence. Replace the obsolete 46-finding September checklist with a current baseline and scoped repairs. Historical reference cleanup and superseded-panel archaeology are optional backlog, not release criteria. Do not close implementation or acceptance items from commit messages alone.

### Outcome and scope

The release board must dispatch the right work and accurately show what still blocks Holy 1.0. Repair current invalid bindings, broken canonical pointers, presentation ordering that prevents supported synchronization, and incorrect release dependency/status records. The September count of 46 drift findings and its fixed list of superseded panel items are historical context, not today's task list.

### Work

1. Record the current revision, board state, `agent-do manna lint --json`, and relevant handoff integrity failures before editing. A drift report is a lead, not proof of an application defect or completed work. The audit found an unsealed `mn-330752` handoff blocking sync and stale presentation ordering; recheck these against the live board and owner before changing them.
2. Compare each affected document with its bound board row and actual implementation/acceptance receipts. Resolve unintended changes with the owner; only seal reviewed, intended content. Preserve concurrent rows and claims. Do not silently reseal every document or mark a task done because a commit mentions its ID.
3. Use Manna's supported metadata, seal, dependency, order, and sync commands. Repair only the blockers needed for valid dispatch and canonical presentation. Where sync necessarily updates filenames/index/pointers, review the complete paired transaction and preserve document bodies. Do not manually simulate a successful sync.
4. Confirm the release graph in the refresh report: the two Connections repairs are independent; their MacBook acceptance feeds P7; P7, retention acceptance, and this scoped board-integrity item precede final release certification. Tracks do not nest, so the Host Link track is connected through its P7 item rather than an invented parent edge.
5. Leave unrelated historical doc references, completed-panel archaeology, and stale ideas outside the shipping criteria. Retain their evidence for optional backlog review. Archive evidence that needs moving; do not delete `.manna/drift.yaml` merely to clear a warning. Never reopen or close unrelated items as housekeeping.

### Acceptance

- The current release work orders have correct canonical pointers, reviewed content seals, titles/scopes, ownership, and an acyclic dependency graph. `manna show`/`state` expose the intended readiness.
- Supported sync succeeds after its actual integrity blockers are repaired. Capture before/after lint and sync results. Explain any remaining out-of-scope findings individually by category; do not claim a globally clean board when warnings remain.
- No implementation or field check is declared complete without its required evidence. No foreign row/content is swept into the repair commit. Commit exact owned paths and necessary paired presentation changes only.

### Boundaries

Planning records only. No app launch/install, runtime tests, live database writes, session manipulation, pushes, or release tags. The 2026-11-05 refresh itself updates the seven work orders and dependencies; it does not complete this item's remaining board-wide sync repair.

## Completion

1. Produce the scoped deliverables and verification receipts. Missing required acceptance keeps the item open or blocked.
2. Update this handoff only when continuation context changes; preserve historical evidence.
3. Seal changes with `agent-do manna handoff seal mn-ac80c9`.
4. Commit exact owned paths with `Manna: mn-ac80c9`. Run `agent-do manna done mn-ac80c9` only after the scoped work and required checks are verified.
