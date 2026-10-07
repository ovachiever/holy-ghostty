---
workflow: 2
manna: mn-7ec08d
track: mn-eb7a80
source: mn-0c02d9 acceptance; only a live Holy launch can produce it
base_commit: 3baeafb584e0a373c46cda4d485003d95a6230eb
scope: 'field check: next Holy-launched codex worker runs in-process (own codex-code-mode-host child, no connection to the app-server daemon socket)'
inputs:
- mn-0c02d9 acceptance; only a live Holy launch can produce it
binding: sha256:7951fcddb8de1fb9ab9b0fdd2411c299b356fc1466c3564c54b41eb6b4f91ee6
---

# Handoff: field check: next Holy-launched codex worker runs in-process (own codex-code-mode-host child, no connection to the app-server daemon socket)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-7ec08d
```

## Scope

field check: next Holy-launched codex worker runs in-process (own codex-code-mode-host child, no connection to the app-server daemon socket)

## Inputs

- mn-0c02d9 acceptance; only a live Holy launch can produce it

## Work order

After mn-0c02d9 installs, dispatch or restore one codex session from Holy and verify on the Studio: the pane's codex process has its own codex-code-mode-host child (pgrep -P <codex pid>), 'lsof -U -a -p <codex pid>' shows no /private/tmp/codex-daemon-501/ socket, and the pane's @holy_harness_identity_v1 register populates after the first turn. A daemon-attached session shows none of these (receipt 2026-10-07: pane %89 holy-shell-49).

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-7ec08d`.
4. Commit with `Manna: mn-7ec08d` and run `agent-do manna done mn-7ec08d` only after the work is verified.
