---
workflow: 2
manna: mn-d8daed
track: mn-9a97cc
source: mn-72a933 installed/live acceptance; review accepted by Erik 2026-11-04
base_commit: 12f57971464ca7305bbfd64981218d551950a0c2
scope: 'field check: Claim & build on a ready sealed track in the installed Holy — one track worker opens, no child workers (mn-72a933 acceptance)'
inputs:
- mn-72a933 installed/live acceptance; review accepted by Erik 2026-11-04
binding: sha256:cd0994757c0e9b2551c8d7630b6437d0934b679e6842370434202b226a483bd1
---

# Handoff: field check: Claim & build on a ready sealed track in the installed Holy — one track worker opens, no child workers (mn-72a933 acceptance)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-d8daed
```

## Scope

field check: Claim & build on a ready sealed track in the installed Holy — one track worker opens, no child workers (mn-72a933 acceptance)

## Inputs

- mn-72a933 installed/live acceptance; review accepted by Erik 2026-11-04

## Work order

Installed/live acceptance for mn-72a933 (code 553e20f8c; Erik accepted the review 2026-11-04). The builder lane was barred from install, launch, screenshots, and live worker spawns, so this check needs the real launcher and a live worker.

Preconditions: agent-do at or after 8e78689 (mn-9b4359 track dispatch). Holy built and installed from a commit at or after 553e20f8c with scripts/install-holy-ghostty.sh and launched by path: open /Applications/Holy\ Ghostty.app.

Stage a paired ready track in a scratch git repo: agent-do manna init; agent-do manna create "Alpha program" --type track; agent-do manna create "First item" "scratch" --track <track-id>; if agent-do manna show <track-id> --json reports no handoff_digest, run agent-do manna handoff attach <track-id>. agent-do manna state --json must list the track in next with kind track and effective ready, and children.next must name the item. Open a Holy shell in that repo so the Board shows that board.

Expect, positive: the ledger lists the track row in next; the inspector shows its kind as track and offers Claim & build; the confirmation reads "for track <track-id>" and says the worker claims the track first, then claims and builds its items one at a time in dependency order, with no item workers opened automatically; after confirm exactly one worker opens, its first command is agent-do manna claim <track-id>, the track reads active, the item stays open until that worker claims it, and no second worker appears. Command-click on the track id in a pane selects the row and dispatches nothing. Stop the scratch worker after its claim lands if the scratch item should not be built.

Expect, negative: on the holy-ghostty board, Command-click mn-9a97cc (an unpaired track: prompt null, effective track) and Claim & build refuses with "This track has no dispatch work order. Attach one with agent-do manna handoff attach mn-9a97cc before building it." A dream, a claimed row, and a non-ready item refuse as before.

Receipts: the confirmation text, the worker pane's first command, agent-do manna show <track-id> --json before and after (claimed_by set, children unchanged), and a note of any wording or behavior that differs from the above. A failed check is a new item; nothing reopens mn-72a933.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-d8daed`.
4. Commit with `Manna: mn-d8daed` and run `agent-do manna done mn-d8daed` only after the work is verified.
