---
workflow: 2
manna: mn-66c8d5
track: null
source: Erik 2026-11-02 substack-writings session
base_commit: 10bad91267eb0a3c6d8e124b523825c4f87e74db
scope: '[P1][SUMMARY] Right pane: plain-English summary after every AI reply, stored per turn'
inputs:
- Erik 2026-11-02 substack-writings session
binding: sha256:10cc1c3bcb022a33da06e33cce92ccdd03f8891d4dd1c3cfc6ec56f804dae1d5
---

# Handoff: [P1][SUMMARY] Right pane: plain-English summary after every AI reply, stored per turn

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-66c8d5
```

## Scope

[P1][SUMMARY] Right pane: plain-English summary after every AI reply, stored per turn

## Inputs

- Erik 2026-11-02 substack-writings session

## Work order

Goal: Erik reads what he needs to know from each session without reading agent output. After every completed AI reply in a session, the right pane (for the selected session) shows a plain-English summary: what happened, what Erik needs to know, what waits on him. Raw output stays in the terminal; the summary links back to the turn. Trigger: turn end from the existing agent lifecycle hooks (Claude Code, Codex, OpenCode); poll for harnesses without hooks (Droid, Cursor). Text: the turn's final reply read from the provider transcript the archive already indexes; confirm the archive can isolate one turn. Remote SSH sessions summarize from the remote archive; lag is acceptable, say so in the UI. Storage: every summary saved in the archive database keyed to host, session, and turn, so a future governor (one AI over all sessions) reads this feed instead of re-reading transcripts. Models: provider-pluggable from day one. Hosted (the current top model per provider docs, looked up at build time) and local (an OpenAI-compatible local endpoint such as LM Studio or MLX on the 256 GB Mac Studio) behind one interface, selectable in settings, same prompt and output contract, so a locally trained voice model can replace the hosted one later with no other change. Summaries run in parallel and never block or slow the agent session. Corrections: a one-key 'wrong' on a summary, with optional fix text, stores the before/after pair for later training (feeds the DEAI pairs plan in agent-do mn-ad9fc2). First check: what the right side of the workspace shows today, and whether this replaces it or sits beside it; read the Second Chair track mn-495322 for overlap before building.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-66c8d5`.
4. Commit with `Manna: mn-66c8d5` and run `agent-do manna done mn-66c8d5` only after the work is verified.
