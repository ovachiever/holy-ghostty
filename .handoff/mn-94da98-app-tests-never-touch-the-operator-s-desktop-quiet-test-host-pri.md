---
workflow: 2
manna: mn-94da98
track: null
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'App tests never touch the operator''s desktop: quiet test host, private inputs, isolated session'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:6203f5fa3ecf1b7a2a8115a41d97faf15f7e083883d3a59d03e64e0bb422927f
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
