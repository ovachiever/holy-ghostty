---
workflow: 2
manna: mn-4d70fd
track: mn-94da98
source: Erik explicit approval and field-check assignment, 2026-11-12; mn-6a7ad2 acceptance continuation
base_commit: 42885227392fb972af0ba8ac7b237c0aa40198d2
scope: 'field check: HolyQuiet leaves an unlocked desktop unchanged (owner: Erik)'
inputs:
- Erik explicit approval and field-check assignment, 2026-11-12; mn-6a7ad2 acceptance continuation
binding: sha256:ba809e4fb0898c66f3c9fd48445628507292db69cd6ccb0808b0e281a62c078b
---

# Handoff: field check: HolyQuiet leaves an unlocked desktop unchanged (owner: Erik)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-4d70fd
```

## Scope

field check: HolyQuiet leaves an unlocked desktop unchanged (owner: Erik)

## Inputs

- Erik explicit approval and field-check assignment, 2026-11-12; mn-6a7ad2 acceptance continuation

## Work order

Owner: Erik. This is a human field check, not an automatically dispatchable coding task. Keep it open until Erik records the observation. A locked-console pass (frontmost com.apple.loginwindow) does not satisfy this check.

At the primary checkout on current main, unlock the console and leave another application frontmost. Run the same guarded full HolyQuiet command once in a fresh evidence directory:

python3 scripts/test-holy-quiet-host.py --output .dev/mn-94da98/field-unlocked-UNIQUE --derived-data .dev/mn-94da98/DerivedData-field-unlocked -- -testPlan HolyQuiet

Replace UNIQUE with a new attempt identifier; never reuse an output directory. The runner executes xcodebuild test serially, samples lsappinfo front every 0.2 seconds, aborts on the first focus change, and stores only SHA-256 pasteboard hashes before and after in mode-0600 receipts. Do not run HolyInteractive. Do not install, push, or launch an installed app for this check.

Pass requires an unlocked initial console with another app frontmost, a nonempty passing full HolyQuiet result, zero frontmost changes throughout the run, and an unchanged general-pasteboard hash. Record commit, timestamp, macOS version, initial frontmost name/bundle ID, console_locked=false, test totals and all skips, sample count, focus-change count, pasteboard_changed, command.json, receipt.json and xcresult location. If the run aborts or fails, stop and preserve the receipt; no automatic retry. A failure creates a follow-up citing this item and mn-6a7ad2; it does not erase the accepted locked-console result.

This check covers the unlocked-desktop gap from mn-14cace and mn-6a7ad2 on track mn-94da98. It does not certify isolated interactive testing, which remains mn-26f18f's separate responsibility.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4d70fd`.
4. Commit with `Manna: mn-4d70fd` and run `agent-do manna done mn-4d70fd` only after the work is verified.
