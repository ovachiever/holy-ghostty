---
workflow: 2
manna: mn-d32a4a
track: mn-9a97cc
source: null
base_commit: 4fb602e6e8333e4ce643afd76a5916ea96c6bd07
scope: Remove duplicate sidebar status and restore Panes/Sort footer alignment
inputs: []
binding: sha256:8ff1f144e4cec1898fd25c9e4bd757a97a66d921bbcf31c1c32a96dac0161983
---

# Handoff: Remove duplicate sidebar status and restore Panes/Sort footer alignment

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-d32a4a
```

## Scope

Remove duplicate sidebar status and restore Panes/Sort footer alignment

## Inputs

- None declared.

## Work order

Remove the selected-session status from the roster footer. Keep status beneath the terminal, Panes at the leading edge, Sort and count at the trailing edge, and narrow-width overflow behavior. Verify lint and ReleaseLocal build, then install and relaunch on Studio. No tmux commands or runtime restore tests.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-d32a4a`.
4. Commit with `Manna: mn-d32a4a` and run `agent-do manna done mn-d32a4a` only after the work is verified.

## Result, 2026-11-04

Removed the selected-session status from the left footer and its unused color helper. Panes leads the row; Sort and the count trail it. The narrow-width scrolling fallback remains. The terminal status rail is unchanged.

The label dates to May 2026 (`b2806b36d` / `0f84481e4`). September commit `415176c23` made it conditional on available sidebar width, which explains why it appeared intermittently.

Strict SwiftLint passed with zero violations. The canonical ReleaseLocal installer built and verified the app from the isolated checkout with only this source file changed, installed it on Studio, and immediately relaunched it. Running executable confirmed at `/Applications/Holy Ghostty.app/Contents/MacOS/holy-ghostty`, PID 85224. Build log: `.dev/holy-footer-2026-11-04/install.log`.

No automated session tests or tmux commands were run. An after screenshot was unavailable because Computer Use permission is off; visual acceptance remains with Erik.
