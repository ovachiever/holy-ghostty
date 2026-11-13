---
workflow: 2
manna: mn-6a7ad2
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: Clipboard and keyboard tests use private inputs; real-desktop assertions move to an interactive acceptance plan
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:edf9a5f011dbcf43c70a36b2a4c785bbbdac8d41c94b11c6c5c50b7912753ea0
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

## Implementation and focused receipt: 2026-11-12

Claim held by `codex-01a1d1ffbaa07d11`. The Ghostty scheme now defaults to
`HolyQuiet`; `HolyInteractive` explicitly selects the native keyboard suite,
activating Board URL navigation, ordered Hosts sheet interactions and Hosts
frame profiling. An environment guard fails before interactive fixtures set up
unless the explicit plan supplies `HOLY_INTERACTIVE_TESTS=1`. No interactive
assertion was dropped. The editable-empty-selection assertion became its own
interactive test; the original eleven clipboard methods are now twelve across
the two suites.

Quiet clipboard fixtures use `NSPasteboard.withUniqueName()`, release it after
use, never snapshot or restore the general pasteboard, and keep their window
unordered. Board row copy and Archive copy verbs accept a pasteboard dependency
whose production default stays `.general`. Existing direct window/store key
routes and native key-window production guards remain intact. Interactive
fixtures retain native AppKit copy/cut/paste/undo and application event delivery.
The engineering specification documents both plans and the isolated-login
requirement; this item does not assert that the isolated runner exists yet.

Executed from the primary checkout (no concurrent source writer):

```bash
python3 scripts/test-holy-quiet-host.py \
  --output .dev/mn-94da98/mn-6a7ad2-focused-1 \
  --derived-data .dev/mn-94da98/DerivedData-mn-6a7ad2 \
  -- -testPlan HolyQuiet \
     -only-testing:GhosttyTests/HolyModeClipboardTests \
     -only-testing:GhosttyTests/HolyAutomationURLEntryPointTests
```

`xcodebuild test` exit 0: 9 top-level tests passed, 0 failed, 0 skipped;
81 parameter-expanded cases passed. All test sources, including the moved
interactive cases, compiled. Interactive cases were not executed. The receipt
records 210 frontmost samples at 0.2 seconds, 0 changes, and equal SHA-256 hashes
before/after. Both hash-only files were verified mode 0600. Frontmost was
`com.apple.loginwindow` throughout; this is locked-console evidence, not an
unlocked desktop acceptance receipt. Only whitespace was normalized afterward.
Strict SwiftLint on the six changed Swift files reported 0 violations.
`xcodebuild -showTestPlans -project macos/Ghostty.xcodeproj -scheme Ghostty`
recognized HolyQuiet and HolyInteractive.

Full default-plan acceptance remains pending. The track dispatch restricts
worker runs to focused suites; Erik's broader approval was explicitly scoped to
the one mn-14cace acceptance, which passed and closed that item. This item must
not be closed until its broader acceptance scope is resolved and the required
executed receipt exists. No interactive run, install, screenshot, push or live
coding-session spawn occurred.
