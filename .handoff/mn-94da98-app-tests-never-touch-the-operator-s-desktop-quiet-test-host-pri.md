---
workflow: 2
manna: mn-94da98
track: null
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'App tests never touch the operator''s desktop: quiet test host, private inputs, isolated session'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:79506c3910ad9955f856de29ecb0e9278a6b8c8f85e91ab563a66b188b88d04d
---

# Handoff: App tests never touch the operator's desktop: quiet test host, private inputs, isolated session

Board state is canonical in `.manna/`. This file is the work order for one track: one agent works the track's items in dependency order, one claim at a time. It is not a claim on the items, a progress ledger, or coordinator authority.

## Claim

```bash
agent-do manna claim mn-94da98
```

## Scope

App tests never touch the operator's desktop: quiet test host, private inputs, isolated session

## Inputs

- agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation

## Work order

Running the app-hosted GhosttyTests suite takes over the machine it runs on. Measured 2026-11-12 on macOS 26.6.1: launching the debug test host for a 3-second suite that opens no windows moved the frontmost app from Arc to Holy Ghostty; four suites (HolyAutomationURLEntryPointTests, HolyHostsSheetTests, HolyHostsProfileTests, HolyModeClipboardTests) activate windows or require the key window; the clipboard tests write NSPasteboard.general; tests read and write the operator's real ~/.holy-host-link and ~/.local/state/ghostty/crash. Every worker lane on this machine runs these tests, so the operator loses keyboard focus and clipboard contents while agents validate. Done when the default test plan runs to completion with the operator's frontmost app, key window and general pasteboard unchanged, and the suites that genuinely need a real desktop run in a session that is not the operator's.

**Track dispatch protocol.** Every item in this track keeps its own claim, its own sealed work order, and its own close. The steps below are the whole assignment.

1. Read the track from the canonical board: `agent-do manna show mn-94da98 --json`. `children.next` names the one item to claim now: open, unclaimed, every blocker done, highest handoff priority first (`.manna/handoff-order.yaml`), then the oldest row, then the lowest id. `children.eligible` lists the rest in that order; `children.held`, `children.waiting`, and `children.decisions` say what is not yours to take; `children.stall` says why `next` is null.
2. Claim that item individually: `agent-do manna claim <item-id>`. A refusal (claimed elsewhere, blocked, a changed or unsealed work order) is final for that item: take the next eligible item instead. Never retry around a refusal, never claim through another identity, and never work an item you do not hold.
3. Read the item's sealed handoff named by its `prompt` field and follow it to completion exactly as a single-item worker would: its owned paths, its verification receipts, a Conventional Commit carrying `Manna: <item-id>`, and its own close. `agent-do manna done <item-id>` closes an ordinary item; a managed item takes `agent-do manna submit` instead, and a submission is not acceptance: the item stays in progress until its coordinator accepts it.
4. Refresh before every selection by running step 1 again. The board is the only record of progress. Items added to the track since your claim are listed under `children.added_since_claim`: each carries its own sealed work order, so name the change of scope in your report before claiming one; nothing is claimed silently. Items moved out of the track or deleted disappear from the list; one you already hold stays yours under its own work order.
5. Continue while `children.next` is non-null. When it is null and `children.open` is not zero, record the exact blocker (`children.stall`, the item ids, the owner of a claim held elsewhere, the external prerequisite) in your report and in this handoff's receipts, reseal, and stop. A lane that ends releases the track with `agent-do manna abandon mn-94da98`; every item claim and every commit stays where it is, and a successor claims the track and rebuilds progress from the board, never from this file.
6. Holding this track grants only the right to claim its eligible items one at a time. It reserves no item, blocks no independent worker (any session may claim this track's items at any time; the board's atomic claim decides), confers no coordinator authority, accepts nothing, and authorizes no merge, deploy, push, or pull request.

## Completion

1. `agent-do manna done mn-94da98` closes the track only when every item in it is done; the board refuses otherwise and lists what is open. Submitted-but-unaccepted items are open. An empty track cannot close; delete it or give it items.
2. Update this handoff only when continuation context changed; seal with `agent-do manna handoff seal mn-94da98`.
3. Commit board paperwork with `Manna: mn-94da98` only on a commit that advances the track itself; item work carries the item's own trailer.

## Continuation: 2026-11-12 startup item awaiting acceptance-scope clarification

The track and `mn-14cace` are held by `codex-01a1d1ffbaa07d11`. The track's initial binding was verified against the dispatch and canonical board. Work is sequential; no later item was claimed.

`mn-14cace` implementation is committed as `21e152e25` (`Manna: mn-14cace`). Its sealed handoff contains the commands and receipts. Two focused `xcodebuild test` runs each executed and passed all 22 `HolyClaudeUsageGuardTests`, with 0 failures or skips. The original frontmost app stayed unchanged in 224 samples on the first run and 48 on the final sampler run. Claude was frontmost on the final run. No Info.plist change was needed for this focused spike.

The item's mandatory full noninteractive-plan receipt is not yet present. The dispatch says to run focused suites only, while the sealed item explicitly requires a full default-plan run excluding interactive suites. Erik was asked whether that broader acceptance may run at item close. Do not treat the focused pass as full acceptance or close `mn-14cace` until the scope is resolved and its required verification is complete. Track and child claims remain held while awaiting that answer; this is not a completion or a claim refusal.

The build worktree is `/Users/erik/Custom-Coding/holy-ghostty-mn-94da98`, based on `ae9ece05cee5695138468aafe366f676798ab8d0` with this item's `main.swift` edit. All Manna commands belong in the primary checkout. `/Users/erik/Custom-Coding/holy-ghostty/.dev/mn-94da98/` contains the executed result bundles and frontmost logs; no other worker's source edits were included in the test snapshot. Later track work must refresh source deliberately without overwriting peer edits.

At this receipt the other items are unclaimed: `mn-6a7ad2` and `mn-0addae` are eligible; `mn-26f18f` waits on `mn-6a7ad2`. Re-read canonical `children` after closing the held item. No child is closed yet. No installs, installed-app launches, screenshots, live coding-session spawning, pushes, or pull requests occurred. Final integrated and isolated-desktop acceptance remains open.

## Continuation: 2026-11-12 approved attempt stopped at clipboard prerequisite

Erik resolved the scope conflict by authorizing the broader `mn-14cace` acceptance once, with serial execution, the exact five exclusions, 0.2-second frontmost sampling, immediate abort at the first focus change, before/after general-pasteboard strings, and no retry after abort.

The attempt stopped before Xcode launch: the required `agent-do macos clipboard` baseline read returned exit 6. Executed tests: 0; frontmost samples: 0; frontmost and pasteboard changes: unknown. No retry or alternate path was used. The failure record is `.dev/mn-94da98/mn-14cace-acceptance-once/preflight-failure.json`; the child handoff records the exact boundary. The first-change-abort and clipboard-recording runner edits remain uncommitted and must be preserved for diagnosis.

This lane stops under Erik's explicit stop-on-abort instruction. Release the track with `agent-do manna abandon mn-94da98`; the `mn-14cace` child claim remains where it is, as the dispatch protocol requires. No item is closed and no later item was claimed. The prior focused startup passes remain valid but do not satisfy the missing broader acceptance. Diagnose the clipboard prerequisite and obtain explicit authorization before a fresh acceptance attempt. Canonical board state determines current ownership and eligibility.

## Continuation: 2026-11-12 hash-only preflight stopped on runner bug

Erik explicitly authorized `/usr/bin/pbpaste` with SHA-256-only receipts, standalone preflight before a fresh acceptance attempt, and no retry if preflight failed. The track was reclaimed. The standalone preflight read the pasteboard successfully but failed to write its hash receipt: the worker used unsupported `Path.open(..., opener=...)`, raising `TypeError`. This is a runner bug. No clipboard contents were persisted, no Xcode process started, no tests ran, and no focus samples were collected. No retry occurred.

The exact failure is recorded in `.dev/mn-94da98/mn-14cace-pbpaste-preflight/preflight-failure.json` and the sealed child handoff. Runner changes remain uncommitted and unaccepted. Stop this lane and release the track under the dispatch protocol; keep the `mn-14cace` child claim where it is. All four items remain open. A future authorized continuation must correct the receipt-writing API and verify standalone preflight before attempting acceptance. Do not infer permission for another attempt from the unused Xcode run: Erik explicitly required stopping on another preflight failure.

## Continuation: 2026-11-12 quiet startup accepted; private-input split ready

Erik clarified that standalone preflight can be corrected and rerun without
another approval. Built-in `open(..., opener=...)` fixed the receipt writer.
The new standalone preflight exited 0, wrote only a SHA-256 in a mode-0600
before-receipt, and did not launch Xcode. The one fresh authorized mn-14cace
acceptance then passed: 1,452 top-level tests, 1,449 passed, 0 failed, 3 explicit
opt-in/disabled skips; 1,167 focus samples at 0.2 seconds with no change and
identical general-pasteboard hashes. The frontmost app was loginwindow on the
locked console. See the child handoff and `.dev/mn-94da98/mn-14cace-acceptance-pbpaste/`.
Runner commit `d0d437e45` and accepted closure `17f2923b2` carry the child trailer.
The board now records mn-14cace done.

The next eligible child mn-6a7ad2 was claimed individually. Its private-input
fixtures and explicit HolyQuiet/HolyInteractive split are committed at
`4d01f017a` with that child's trailer. Focused execution passed all 9 top-level
tests (81 parameter-expanded cases), 0 failed/skipped, 210 unchanged focus
samples and identical clipboard hashes. Strict lint passed. Its sealed handoff
records the exact receipt and distinguishes compiled interactive tests from
executed quiet tests. No native input assertion was removed.

The child remains in progress pending its full default-plan acceptance.
A scope clarification is pending because the dispatch permits focused suites
only and Erik explicitly scoped the prior broader exception to mn-14cace.
Do not launch that broader run without the requested answer. No interactive
plan may run on the operator desktop. Work remains sequential: mn-0addae is
unclaimed and eligible; mn-26f18f still depends on mn-6a7ad2. Read canonical
board state before proceeding. No install, push, screenshot or live coding
session was performed. The original worktree remains intact; mn-6a7ad2 was
validated in the primary checkout after concurrent source writers finished.


This lane stops awaiting that scope answer and releases the track via
`agent-do manna abandon mn-94da98`. The mn-6a7ad2 child claim remains held, as
required by the dispatch. No next child was claimed while this item is awaiting
acceptance. Reclaim the track before continuing. Lessons logged this resumed
lane: 1 new (`les-b21bc0`); decisions: 1 new (`dec-fe9237`).

## Continuation: 2026-11-12 approved HolyQuiet acceptance failed; stop

The track was reclaimed and its current sealed binding verified. Erik approved
one full HolyQuiet acceptance for mn-6a7ad2 from primary main and ruled that a
locked-console pass could close that item. He requested a separate field check
owned by Erik, and explicitly prohibited retry after failure, HolyInteractive,
installs and pushes.

The one run at main `42885227392fb972af0ba8ac7b237c0aa40198d2` failed: Xcode 65,
1,449 passed, 15 failed, 4 skipped (1,468 top-level tests). Across 1,237 samples,
frontmost stayed loginwindow, so the receipt records console_locked=true and
zero focus changes. The general-pasteboard hash changed. Fourteen failures
were interactive-session guard refusals because the default plan selected
interactive suites despite its exclusions; one Board navigation test timed
out. The child handoff records the details and preserved evidence under
`.dev/mn-94da98/mn-6a7ad2-acceptance-once/`. No retry or source fix was attempted.

The requested new scope is filed as `mn-4d70fd`, titled
`field check: HolyQuiet leaves an unlocked desktop unchanged (owner: Erik)`.
It belongs to this track, stays unclaimed by workers, and is blocked on
mn-6a7ad2. The human field check requires the same full guarded command with
another app frontmost on an unlocked console, zero focus changes, unchanged
pasteboard hash, and a passing nonempty result. It is not yet performed.

Stop this lane under Erik's explicit failure rule and release the track with
`agent-do manna abandon mn-94da98`; keep the mn-6a7ad2 child claim intact. The
track now has five children: mn-14cace done; mn-6a7ad2 held and failed acceptance;
mn-26f18f blocked on mn-6a7ad2; mn-0addae still unclaimed; mn-4d70fd pending Erik's
field check after repair. The requested continuation order remains mn-26f18f,
then mn-0addae once resumption is authorized and board eligibility permits it.
Neither was claimed in this stopped run. No HolyInteractive plan, installs,
pushes, screenshots or live coding sessions were started. Lessons logged this
continuation: 1 new (`les-b05056`); decisions: 0 new.
