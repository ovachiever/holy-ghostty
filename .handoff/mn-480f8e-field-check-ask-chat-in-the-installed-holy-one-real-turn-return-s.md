---
workflow: 2
manna: mn-480f8e
track: mn-9a97cc
source: null
base_commit: 26f270b895f0050a509a4a6de30cd93e8343a94c
scope: 'field check: Ask chat in the installed Holy — one real turn, Return sends, model menu'
inputs: []
binding: sha256:9d84e1bcd05fcc6fffdd45a74dd916b0836c14db186de0aa9ee7235231b651c6
---

# Handoff: field check: Ask chat in the installed Holy — one real turn, Return sends, model menu

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-480f8e
```

## Scope

field check: Ask chat in the installed Holy — one real turn, Return sends, model menu

## Inputs

- None declared.

## Work order

Open Archive → ask in /Applications/Holy Ghostty.app (installed 2026-10-28 09:36 from 1508aba69). Expect: head reads '$ new chat'; the model line under the field reads 'model <id> ▾ · intelligence <level> ▾' with no native pickers. Type a question, press Return: the message block appears at once (amber edge), a spinner line names the activity (thinking… / searching “…” / reading messages of …), steps fold into one line, the answer lands, and the head retitles within seconds. Shift-Return inserts a line break; the field grows then scrolls. Model menu: Anthropic and OpenAI sections with a checkmark on the current model, 'all models ▸', 'other model id…', 'refresh catalogs'. If Return inserts a newline instead of sending, the onKeyPress hook is not reaching the field and the fallback is onSubmit. Why Erik: agent-do macos click needs a live local-control approval for scope desktop; the builder could only snapshot.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-480f8e`.
4. Commit with `Manna: mn-480f8e` and run `agent-do manna done mn-480f8e` only after the work is verified.
