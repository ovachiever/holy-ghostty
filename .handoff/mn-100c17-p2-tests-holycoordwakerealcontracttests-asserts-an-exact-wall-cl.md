---
workflow: 2
manna: mn-100c17
track: null
source: mn-6a7ad2 acceptance run 2026-11-12, closure.json out_of_lane_failures
base_commit: 0e8cc5a2d67424f78608b64c3a40a765fe27f0a6
scope: '[P2][TESTS] HolyCoordWakeRealContractTests asserts an exact wall-clock age and fails when a second ticks over'
inputs:
- mn-6a7ad2 acceptance run 2026-11-12, closure.json out_of_lane_failures
binding: sha256:b03ec9ab4c966ee04e29ddf6713bb1d15bd71ef3a97d5d70c4b1154f25d93827
---

# Handoff: [P2][TESTS] HolyCoordWakeRealContractTests asserts an exact wall-clock age and fails when a second ticks over

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-100c17
```

## Scope

[P2][TESTS] HolyCoordWakeRealContractTests asserts an exact wall-clock age and fails when a second ticks over

## Inputs

- mn-6a7ad2 acceptance run 2026-11-12, closure.json out_of_lane_failures

## Work order

Observed 2026-11-12 20:3x in the full HolyQuiet run at 15e02daf5 (.dev/mn-94da98/mn-6a7ad2-acceptance-attributed/xcodebuild.log): twoInstallsAreTwoConsumersAndABusyWorkersReservationContinuesWhenItGoesIdle recorded one issue at macos/Tests/HolyGhostty/Coord/HolyCoordWakeRealContractTests.swift:238, expected waiting reason 'busy: working for 30 s', got 'busy: working for 31 s'. The same test passed in two earlier full runs the same evening (mn-14cace-acceptance-pbpaste, mn-6a7ad2-acceptance-once). The test builds facts with age 30 and asserts the rendered string exactly; the cause of the extra second is not yet established (candidate: age measured against the real clock between fixture creation and the coord read; unverified). It was the only failure in that run and keeps the default plan red. Find the cause with a discriminating test, then make the assertion independent of elapsed wall time (inject the clock, or assert the parsed age within the bound the contract allows) without weakening what the test proves about the reason text. Verification: the test passes 50 consecutive runs through the quiet-host runner, and the full HolyQuiet plan passes.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-100c17`.
4. Commit with `Manna: mn-100c17` and run `agent-do manna done mn-100c17` only after the work is verified.
