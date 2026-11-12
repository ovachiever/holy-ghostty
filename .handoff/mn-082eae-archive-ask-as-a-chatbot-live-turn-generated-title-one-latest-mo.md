---
workflow: 2
manna: mn-082eae
track: mn-9a97cc
source: null
base_commit: f4ae59890a7ecb2ce3d76f3a92e4bc301bd836c8
scope: 'Archive Ask as a chatbot: live turn, generated title, one latest-models menu'
inputs: []
binding: sha256:25f3012d0fd4894a99ec944252aeb1bf73758ffaf64925739ea5521ce16efd3e
---

# Handoff: Archive Ask as a chatbot: live turn, generated title, one latest-models menu

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-082eae
```

## Scope

Archive Ask as a chatbot: live turn, generated title, one latest-models menu

## Inputs

- None declared.

## Work order

Erik 2026-10-28: the Ask surface after the model-picker commit (5410e34aa) was clunky: a sent message did not appear until the answer landed, no title was generated, thinking was a tiny header spinner, the composer carried native provider/model/intelligence pickers with the intelligence menu stranded far right and anchored on the label. Rework: user message appears on send with a live thinking/status row; tool activity folded; title written by the chat's own model after the first exchange; one model menu listing the newest member of every top-tier family per lab, computed from both live catalogs (never a frozen list; haiku/mini/codex/audio tiers out); intelligence menu beside the model, anchored on the value; multi-line composer; fenced resume commands get a copy. Verify: Debug tests for HolyArchiveResearchModelTests + HolyArchiveModeTests pass; strict swiftlint on changed files; install + relaunch; screenshot of a real turn.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-082eae`.
4. Commit with `Manna: mn-082eae` and run `agent-do manna done mn-082eae` only after the work is verified.
