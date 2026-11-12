---
workflow: 2
manna: mn-14cace
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'Spike and build: the test host launches without activating'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:fc435129a1ac1a6478e156e547d41dbcf880512ae7e5dbb9f95ca978fde0f6c8
---

# Handoff: Spike and build: the test host launches without activating

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-14cace
```

## Scope

Spike and build: the test host launches without activating

## Inputs

- agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation

## Work order

Under XCTest (AppDelegate already checks XCTestConfigurationFilePath at two sites) the debug app should start as a background-style app and never call NSApp.activate. Unknown and to be settled by the spike: whether setting the activation policy at startup is early enough to stop the launch-time activation, or whether it must be declared in the debug test host's Info.plist. Verification: run a suite that opens no windows (HolyClaudeUsageGuardTests) while sampling lsappinfo front every 0.2 s; the frontmost app never changes. Then the same over the full default plan minus the interactive suites. Record the samples as the receipt.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-14cace`.
4. Commit with `Manna: mn-14cace` and run `agent-do manna done mn-14cace` only after the work is verified.
