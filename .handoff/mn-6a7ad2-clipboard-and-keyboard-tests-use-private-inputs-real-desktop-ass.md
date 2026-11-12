---
workflow: 2
manna: mn-6a7ad2
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: Clipboard and keyboard tests use private inputs; real-desktop assertions move to an interactive acceptance plan
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:f4746a9288547be4ff706bf3b8a8f90ef6d9029208f52c98d6a5c5ed3a3423e3
---

# Handoff: Clipboard and keyboard tests use private inputs; real-desktop assertions move to an interactive acceptance plan

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-6a7ad2
```

## Scope

Clipboard and keyboard tests use private inputs; real-desktop assertions move to an interactive acceptance plan

## Inputs

- agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation

## Work order

HolyModeClipboardTests reads and writes NSPasteboard.general and requireKeyboardHost demands NSApp.isActive with the key and main window. Give the tests a private named pasteboard and deliver key events straight to the test window where the assertion allows it. Assertions that exist to check the real active-app path move to a separate interactive acceptance test plan that is run on purpose, never by default validation. Apply the same audit to HolyAutomationURLEntryPointTests, HolyHostsSheetTests and HolyHostsProfileTests (showAndActivate and window ordering). Verification: default plan passes with another app frontmost for the whole run; the general pasteboard holds the same string before and after; the interactive plan is listed in docs/holy-ghostty/engineering-spec.md with when to run it.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-6a7ad2`.
4. Commit with `Manna: mn-6a7ad2` and run `agent-do manna done mn-6a7ad2` only after the work is verified.
