---
workflow: 2
manna: mn-14cace
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'Spike and build: the test host launches without activating'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:ae16138256e4c4274e6eb42d12c68cec0744fe2e7bc4648a1646d92c733f56d3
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

## Receipt: 2026-11-12 approved acceptance stopped before launch

Erik authorized exactly one broader acceptance run, serially, with the five exclusions above; 0.2-second frontmost sampling for the whole run; immediate abort at the first change; literal general-pasteboard strings before and after; all build output under `.dev/`; no retry after abort. This approval supersedes the earlier focused-only ambiguity for this one attempt.

The attempt stopped at its first prerequisite. `agent-do macos clipboard` returned exit 6 from `clipboard()` before the runner constructed or spawned `xcodebuild`. No clipboard baseline was recorded. No `xcodebuild.log`, result bundle, or frontmost sampling log was created. No retry or alternate clipboard path was attempted.

- Executed tests: **0**. Test pass/fail/skip totals: unavailable because XCTest did not start.
- Frontmost samples: **0**. Frontmost change: **not measured**.
- General pasteboard before/after: **not recorded**. Pasteboard change: **unknown**.
- Retained failure record: `.dev/mn-94da98/mn-14cace-acceptance-once/preflight-failure.json`, explicitly recorded from the failed invocation rather than presented as an XCTest result.
- The runner changes for first-change abort and private clipboard evidence remain uncommitted in `scripts/test-holy-quiet-host.py`. Syntax and a real SIGINT process-group check passed before this attempt; the full acceptance path has not executed. Preserve these edits for diagnosis; do not claim them as accepted integration.

This item remains in progress and held by `codex-01a1d1ffbaa07d11`. The worker stopped under Erik's no-retry instruction. A successor needs the clipboard prerequisite diagnosed and explicit authorization for any fresh acceptance attempt. No later track item was claimed or built.

## Receipt: 2026-11-12 hash-only standalone preflight failed

Erik identified the previous exit 6 as `LIVE_APPROVAL_REQUIRED` for desktop scope and explicitly authorized `/usr/bin/pbpaste` instead, with SHA-256 receipts only and no persisted clipboard contents. He required standalone preflight to write the before-receipt and exit 0 before one fresh acceptance attempt, with an explicit stop if preflight failed again.

The worker reclaimed the track and changed the runner to hash the raw `pbpaste` bytes, adding `--preflight-only`. The standalone command was `python3 scripts/test-holy-quiet-host.py --preflight-only --output .dev/mn-94da98/mn-14cace-pbpaste-preflight`.

Preflight exited 1. `/usr/bin/pbpaste` succeeded, but the worker's receipt writer called `Path.open(..., opener=...)`; `Path.open` rejects that keyword and raised `TypeError` at line 29. The before-receipt was not written. This is an implementation bug, not another desktop-approval refusal. No clipboard contents were persisted. No Xcode process started, no tests executed, and no frontmost samples were collected. Clipboard and frontmost changes are unknown. The failure is retained in `.dev/mn-94da98/mn-14cace-pbpaste-preflight/preflight-failure.json`.

The worker stopped without correcting or retrying after the failed preflight, as Erik required. Runner edits remain uncommitted because they do not yet work; no item was closed. The concrete code correction for a future authorized continuation is to use built-in `open(..., opener=...)` or an equivalent supported file-opening API, rather than `Path.open`. The `mn-14cace` claim remains held. No later item was claimed or built.

## Receipt: 2026-11-12 preflight corrected and verified

Erik clarified that the stop-and-report boundary begins only after `xcodebuild` launches. Preflight may be repaired and rerun in fresh directories without asking. One subsequent serial acceptance attempt is authorized with the same five exclusions, 0.2-second frontmost sampling, immediate abort on a focus change, SHA-256-only pasteboard receipts, and output under `.dev/`. Once Xcode launches, any failure or abort stops the lane with no second launch.

The writer now uses built-in `open(output / name, "x", opener=...)`. Standalone command `python3 scripts/test-holy-quiet-host.py --preflight-only --output .dev/mn-94da98/mn-14cace-pbpaste-preflight-fixed` exited 0. The before-receipt was verified to contain exactly one `sha256` field with a 64-character hexadecimal digest and file mode `0600`. Only `receipt.json` and `pasteboard-before.json` were created; `xcodebuild_started` is false. `git diff --check` passed. No clipboard contents were persisted. The runner can now be committed; this preflight is not the broader XCTest acceptance receipt.
