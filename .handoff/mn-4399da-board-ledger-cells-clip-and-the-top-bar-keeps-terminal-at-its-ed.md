---
workflow: 2
manna: mn-4399da
track: mn-9a97cc
source: null
base_commit: bad9e75cee7d6515bc52f9fbee770762e597069e
scope: Board ledger cells clip and the top bar keeps '‹ terminal' at its edge
inputs: []
binding: sha256:f82b167f8e32b715fac360b2e16416764e6a754b75bf58522c3ec257d5c2fe3f
---

# Handoff: Board ledger cells clip and the top bar keeps '‹ terminal' at its edge

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-4399da
```

## Scope

Board ledger cells clip and the top bar keeps '‹ terminal' at its edge

## Inputs

- None declared.

## Work order

Erik 2026-11-02 12:41: digest text drawn through the TRACK column on a hovered, grep-filtered row; '‹ terminal' pushed off the left of the top bar. Measured: a hosting-view hierarchy dump shows every selectable Text (root .textSelection(.enabled)) backed by an AppKit SelectionTextField in a non-clipping overlay host, sized to the truncated width but holding the whole string; on hover it draws through the next column. .clipped() wraps the platform view in a clipping _NSGraphicsView. The crumb was .fixedSize() inside a centred fixed-width bar: at 1000 pt the terminal crumb sat at x=-116 (probe). Fix: every fixed-width ledger cell (board, inbox, peers, claims, drops, estate) clips and ledger rows disable text selection (inspector keeps it); the crumb's way-out and estate are fixed at priority 2, the board name and host truncate in the middle at priority 1, the bar is leading-aligned and clipped. Offscreen renders before/after under .dev/board-display/.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4399da`.
4. Commit with `Manna: mn-4399da` and run `agent-do manna done mn-4399da` only after the work is verified.
