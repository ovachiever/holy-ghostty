---
workflow: 2
manna: mn-5db142
track: null
source: orchestrator 2026-09-29, 09-24 handoff section 5
base_commit: 2ca27a00a300b2bf9a37bad79409209b5785a863
scope: 'TRACK: Holy 1.0 release gates'
inputs:
- orchestrator 2026-09-29, 09-24 handoff section 5
binding: sha256:4c07ca0e7a3c9e16fb94eb908a54c21fca79adf4a6eca6a5186ea43d1144293e
---

# Handoff: TRACK: Holy 1.0 release gates

Board state is canonical in `.manna/`. This file is the work order for one track: one agent works the track's items in dependency order, one claim at a time. It is not a claim on the items, a progress ledger, or coordinator authority.

## Claim

```bash
agent-do manna claim mn-5db142
```

## Scope

TRACK: Holy 1.0 release gates

## Inputs

- orchestrator 2026-09-29, 09-24 handoff section 5

## Work order

Current release plan, 2026-11-05: two independent implementation lanes mn-78b91f (Connections discovery/status) and mn-bad108 (scrolling/update performance); installed acceptance mn-b6f422 after both, plus user-owned restore mn-ffc2a4 and read-only retention mn-285186. Host Link P7 mn-5eb745 remains in separate track mn-c9746b and consumes the two fleet field checks; final release certification mn-3bb820 waits for P7, retention and scoped board integrity mn-ac80c9. Historical board cleanup is optional backlog, not a shipping gate. Existing security closure and documented paste exclusion remain recorded; no gate is passed by this refresh. Reuse applicable receipts across items without weakening P7 scale/soak or exact-release test requirements. No publishing or live-session changes authorized. Plan: .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md

**Track dispatch protocol.** Every item in this track keeps its own claim, its own sealed work order, and its own close. The steps below are the whole assignment.

1. Read the track from the canonical board: `agent-do manna show mn-5db142 --json`. `children.next` names the one item to claim now: open, unclaimed, every blocker done, highest handoff priority first (`.manna/handoff-order.yaml`), then the oldest row, then the lowest id. `children.eligible` lists the rest in that order; `children.held`, `children.waiting`, and `children.decisions` say what is not yours to take; `children.stall` says why `next` is null.
2. Claim that item individually: `agent-do manna claim <item-id>`. A refusal (claimed elsewhere, blocked, a changed or unsealed work order) is final for that item: take the next eligible item instead. Never retry around a refusal, never claim through another identity, and never work an item you do not hold.
3. Read the item's sealed handoff named by its `prompt` field and follow it to completion exactly as a single-item worker would: its owned paths, its verification receipts, a Conventional Commit carrying `Manna: <item-id>`, and its own close. `agent-do manna done <item-id>` closes an ordinary item; a managed item takes `agent-do manna submit` instead, and a submission is not acceptance: the item stays in progress until its coordinator accepts it.
4. Refresh before every selection by running step 1 again. The board is the only record of progress. Items added to the track since your claim are listed under `children.added_since_claim`: each carries its own sealed work order, so name the change of scope in your report before claiming one; nothing is claimed silently. Items moved out of the track or deleted disappear from the list; one you already hold stays yours under its own work order.
5. Continue while `children.next` is non-null. When it is null and `children.open` is not zero, record the exact blocker (`children.stall`, the item ids, the owner of a claim held elsewhere, the external prerequisite) in your report and in this handoff's receipts, reseal, and stop. A lane that ends releases the track with `agent-do manna abandon mn-5db142`; every item claim and every commit stays where it is, and a successor claims the track and rebuilds progress from the board, never from this file.
6. Holding this track grants only the right to claim its eligible items one at a time. It reserves no item, blocks no independent worker (any session may claim this track's items at any time; the board's atomic claim decides), confers no coordinator authority, accepts nothing, and authorizes no merge, deploy, push, or pull request.

## Completion

1. `agent-do manna done mn-5db142` closes the track only when every item in it is done; the board refuses otherwise and lists what is open. Submitted-but-unaccepted items are open. An empty track cannot close; delete it or give it items.
2. Update this handoff only when continuation context changed; seal with `agent-do manna handoff seal mn-5db142`.
3. Commit board paperwork with `Manna: mn-5db142` only on a commit that advances the track itself; item work carries the item's own trailer.
