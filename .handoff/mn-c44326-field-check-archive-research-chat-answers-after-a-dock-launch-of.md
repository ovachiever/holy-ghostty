---
workflow: 2
manna: mn-c44326
track: mn-eb7a80
source: null
base_commit: c05087dbc7cb6449c25fce114fc0572b54dc4119
scope: 'field check: archive research chat answers after a Dock launch of Holy'
inputs: []
binding: sha256:46aed50609dbb55bb5d819bbed10e5b04ebb9655b0b4df9cb5f09fc754d0006c
---

# Handoff: field check: archive research chat answers after a Dock launch of Holy

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-c44326
```

## Scope

field check: archive research chat answers after a Dock launch of Holy

## Inputs

- None declared.

## Work order

Only Erik can click this. After mn-c886d7 is installed and Holy is launched from the Dock (or with a sparse environment), open Archive > research and ask any question. Pass: the assistant answers instead of 'OPENAI_API_KEY is not set'. Receipt: a row in archive_research_messages with role assistant, or the chat visible on screen. Fail: file a new item quoting the exact error text.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-c44326`.
4. Commit with `Manna: mn-c44326` and run `agent-do manna done mn-c44326` only after the work is verified.
