---
workflow: 2
manna: mn-56c24a
track: mn-9a97cc
source: null
base_commit: 867cf1c298945b072cefd9c9625df111aa017106
scope: Ask composer hugs its draft; transcript sits on the leading edge; Shift-Return breaks a line
inputs: []
binding: sha256:900f50c9da24909099dd815e7cbfd2cc8ab7737e7d54383c7c8445cb15e40883
---

# Handoff: Ask composer hugs its draft; transcript sits on the leading edge; Shift-Return breaks a line

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-56c24a
```

## Scope

Ask composer hugs its draft; transcript sits on the leading edge; Shift-Return breaks a line

## Inputs

- None declared.

## Work order

Erik 2026-10-28 12:29 on the installed Ask tab: the composer box filled 40% of the sheet with two lines centred in it, the empty-state copy floated centred in the sheet. Hosting-view probe proved both: frame(maxHeight:) applied after fixedSize fills the cap (300 for every draft; fixed order hugs 24/40/300); a ScrollView centres content narrower than itself (measure frame at x=250, fixed at 0). Synthesized-key probe proved Return sends via onKeyPress but Shift-Return never reaches a handler keyed on .return and submits instead; the general handler plus insertNewlineIgnoringFieldEditor: inserts the break at the caret. Delivered: cap-then-fixedSize composer with the search field's min height, footer row with model line and [send], full-width leading transcript, empty state beside the composer, Shift/Option-Return newline, ask legend in the status bar. Receipts in .dev/archive-ask-rework (composer-layout-probe.swift, return-key-probe.swift, debug-tests-2.log, lint-2.log).

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-56c24a`.
4. Commit with `Manna: mn-56c24a` and run `agent-do manna done mn-56c24a` only after the work is verified.
