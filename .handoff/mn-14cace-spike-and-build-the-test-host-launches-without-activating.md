---
workflow: 2
manna: mn-14cace
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'Spike and build: the test host launches without activating'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:300972f656076b4c7cd7cec43a5c7dbe42218463081e1fb0138b52a119ae656a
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

## Receipt: 2026-11-12 startup spike

Status: implemented and focused tests executed; full noninteractive-plan acceptance remains pending. Do not close this item on the focused receipt alone.

- `macos/Sources/App/macOS/main.swift` sets the activation policy to `.accessory` before `NSApplicationMain`, only in a Debug XCTest host. Normal Debug launches and release builds keep their existing policy. No Info.plist change was needed for the focused spike on macOS 26.6.1.
- `scripts/test-holy-quiet-host.py` executes `xcodebuild test`, records `lsappinfo front` on a 0.2-second schedule, retains the exact command and result bundle, and fails if any sampled frontmost app differs or the executed test result is not a nonempty pass.
- Build isolation: source snapshot `ae9ece05cee5695138468aafe366f676798ab8d0` in `/Users/erik/Custom-Coding/holy-ghostty-mn-94da98`, with only this item's `main.swift` change copied in. The existing GhosttyKit framework and resources were copied into that worktree. Manna commands stay in the primary checkout.
- Initial spike: `.dev/mn-94da98/mn-14cace-accessory-startup/`, 22 executed, 22 passed, 0 failed, 0 skipped; 224 frontmost samples, 0 changes.
- Final sampler check: `.dev/mn-94da98/mn-14cace-focused/`, 22 executed, 22 passed, 0 failed, 0 skipped; 48 frontmost samples, 0 changes. Claude (`com.anthropic.claudefordesktop`) stayed frontmost. These are executed tests, not build-for-testing receipts.
- Focused SwiftLint on `main.swift` and `git diff --check` passed. No installed-app launch, installation, screenshot, push, pull request, or live coding-session spawn occurred.

Reproduce from the primary checkout with a new output directory:

```bash
python3 scripts/test-holy-quiet-host.py \
  --source-root /Users/erik/Custom-Coding/holy-ghostty-mn-94da98 \
  --output .dev/mn-94da98/mn-14cace-focused \
  --derived-data .dev/mn-94da98/DerivedData \
  -- -only-testing:GhosttyTests/HolyClaudeUsageGuardTests
```

The dispatch restricts this lane to focused suites; this sealed work order also requires the full default plan excluding interactive suites. The worker asked Erik whether that broader check may run at this item's close. Until answered, the broader run has not been executed and the item remains in progress. The next step is that acceptance run, excluding `HolyModeClipboardTests`, `HolyAutomationURLEntryPointTests`, `HolyHostsSheetTests`, `HolyHostsProfileTests`, and `GhosttyUITests`, with focus sampling retained. Do not claim a later track item before closing this one.
