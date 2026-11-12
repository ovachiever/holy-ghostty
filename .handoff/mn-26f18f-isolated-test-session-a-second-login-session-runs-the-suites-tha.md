---
workflow: 2
manna: mn-26f18f
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'Isolated test session: a second login session runs the suites that need a real desktop'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:9dbb1aaacd75b5ab8a478d483448e49c9f74a09be9131feef6acd3f4e530e560
---

# Handoff: Isolated test session: a second login session runs the suites that need a real desktop

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-26f18f
```

## Scope

Isolated test session: a second login session runs the suites that need a real desktop

## Inputs

- agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation

## Work order

A dedicated macOS account kept logged in through fast user switching, with a launch agent in that session that runs handed-over test jobs and returns the result bundle, gives the tests their own window server, pasteboard, defaults, crash folder and ~/.holy-host-link. Evaluate against a macOS VM (stronger isolation, needs Xcode inside it) and record the choice. Verification: the interactive acceptance plan and the full serial suite run to completion from the operator's session with no frontmost-app change there; a cleanup-blocked marker in the operator's ~/.holy-host-link does not affect any result; results are readable from the operator's checkout.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-26f18f`.
4. Commit with `Manna: mn-26f18f` and run `agent-do manna done mn-26f18f` only after the work is verified.
