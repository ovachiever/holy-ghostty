---
workflow: 2
manna: mn-f0bc55
track: null
source: MacBook screenshot CleanShot 2026-11-09 at 10.55.53 PM@2x.jpg
base_commit: 1f166025715e1aeee61d36a98a7648a5e9307ba4
scope: '[P1] Remote Board launch exceeds tmux command limit before the worker starts'
inputs:
- MacBook screenshot CleanShot 2026-11-09 at 10.55.53 PM@2x.jpg
binding: sha256:25e691cead1b4835572c940df9d1623f9db66ac17f54140fb4665014866ae0bc
---

# Handoff: [P1] Remote Board launch exceeds tmux command limit before the worker starts

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-f0bc55
```

## Scope

[P1] Remote Board launch exceeds tmux command limit before the worker starts

## Inputs

- MacBook screenshot CleanShot 2026-11-09 at 10.55.53 PM@2x.jpg

## Work order

Observed on MacBook when launching sealed track mn-5db142. Durable creation C4BD4F4E-9F64-4A3C-AFDA-B187C242589B became outcome_unknown immediately; Studio has no matching creation marker or worker and track remains unclaimed. Generated bootstrap is 18087 bytes, over the tmux command-message limit reproduced read-only. Correct the typed production creation transport without truncating prompts, bypassing identity checks, or replaying an uncertain creation. Prove realistic Board-sized payloads and loss/reconciliation with isolated finite test processes. Preserve all existing tmux servers, sessions, panes and workers. No live restoration, bulk actions, pushes or PRs. Record remaining installed acceptance separately.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-f0bc55`.
4. Commit with `Manna: mn-f0bc55` and run `agent-do manna done mn-f0bc55` only after the work is verified.

## Correction and verification, 2026-11-09

Source `9a25326ba13dbb1f967b6aaae6e4689efcb1134f` streams remote creation through tmux's native stdin source reader. The failed MacBook launch expanded a 2,807-byte worker command to an 18,087-byte tmux argument, exceeding the command-message limit. No matching Studio worker or claim exists in the read-only observations.

Five real-tmux regression scenarios pass under Python 3.9 and 3.15; the pre-fix helper failed three of the initial four scenarios. Also passed: 2 attachment tests, 9 child-supervisor/codec tests, 10 bootstrap tests, 9 source checks and 26 Swift mutation/wire tests. All new tmux fixtures exit naturally. No existing tmux server, session or pane was terminated. Full app/Host Link suites and installed acceptance were not run.

Clean ReleaseLocal build and stable signature verification passed. Signed MacBook artifact: `Transfer/Holy-Remote-Launch-9a25326ba/Holy-Ghostty-9a25326ba.zip`, SHA-256 `1ae4f6e048bdc1b20c5838d91452ec24d483e624b56bd781066bbba81ac201a1`. It includes the recent session-switching fix. No installation or app restart occurred in this correction.

Full receipt: `.dev/track-launch-20261109/review-and-correction.md`. Test logs and build hashes are alongside it. Existing uncertain creation remains fenced. After installing, detach only that failed row from the roster and use the normal Board action for one new explicit launch. Do not replay it by editing the ledger. Keep this item in progress until the installed MacBook check succeeds.
