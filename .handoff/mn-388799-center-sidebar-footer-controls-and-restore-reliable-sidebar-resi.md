---
workflow: 2
manna: mn-388799
track: mn-9a97cc
source: null
base_commit: ab9aeb6a5666c2e00b441b1a519aff605e110ddc
scope: Center sidebar footer controls and restore reliable sidebar resizing
inputs: []
binding: sha256:0ba9d26b83cad63aff4a4eefb3708b4895ea2d975e29e110c21a3a4a3c59fb18
---

# Handoff: Center sidebar footer controls and restore reliable sidebar resizing

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-388799
```

## Scope

Center sidebar footer controls and restore reliable sidebar resizing

## Inputs

- None declared.

## Work order

Group Panes and Sort compactly in the center of the footer while preserving narrow-width access. Repair the actual sidebar resize control, using stable drag coordinates and the existing native resize cursor support. Verify with UI-only fixtures, strict lint and ReleaseLocal build. Install and immediately relaunch Studio Holy. Do not issue tmux commands or run session/restore tests.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-388799`.
4. Commit with `Manna: mn-388799` and run `agent-do manna done mn-388799` only after the work is verified.

## Result, 2026-11-04

Panes and Sort now form one centered group with a 32-point gap between them. The first installed version used 12 points; Erik's 09:45 screenshot showed that was too tight, so the final spacing was increased. When the sidebar is too narrow for one row, the groups stack and every control remains visible. The duplicate sidebar status stays removed; terminal status remains beneath the terminal.

The workspace divider is now an actual AppKit mouse target embedded in SwiftUI. It provides the horizontal resize cursor, accepts a first click in an inactive window, and measures each drag in window coordinates so moving the divider does not change its coordinate origin. Existing sidebar width persistence and limits remain in place. The right panel shares the same control and retains its existing width behavior.

### Verification

- `swift test --package-path .dev/holy-sidebar-2026-11-04/native-fixture`: six Swift Testing tests executed and passed against the production divider source. Covers moving-divider translation, a second drag, removal during a drag, callback replacement during a drag, the full-height hit target, and actual SwiftUI embedding. Fixture windows are owned and invisible, with no terminal surfaces or session store.
- Strict SwiftLint passed for the workspace view, native divider, and new tests: zero violations in three files.
- Rendered the production footer methods at sidebar widths 180, 272, 394, and 560 points. The 394-point render confirms the final gap and centering; the narrow renders retain all controls in two rows.
- Evidence is under `.dev/holy-sidebar-2026-11-04/`, including `native-tests.log`, the isolated fixture package, and `footer-final-*.png`.
- `scripts/install-holy-ghostty.sh ReleaseLocal` passed in isolated checkout `.dev/hi-20261104`, with the two production files copied from this change. Both architecture builds and installation succeeded. The installed Studio app was immediately reopened via `/usr/bin/open '/Applications/Holy Ghostty.app'`; PID 87141 was verified at `/Applications/Holy Ghostty.app/Contents/MacOS/holy-ghostty`. Receipt: `install-spacing-32.log`. The build excluded unrelated working-tree changes.

The native interaction was executed in fixtures. A manual drag in the installed app remains Erik's acceptance check; no claim is made that automated live-app dragging was performed. No tmux commands, session restoration tests, MacBook operations, pushes, or unrelated source edits belong to this task.
