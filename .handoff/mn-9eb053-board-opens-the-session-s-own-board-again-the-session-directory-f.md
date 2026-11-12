---
workflow: 2
manna: mn-9eb053
track: mn-9a97cc
source: null
base_commit: 7b1c1edbc215771f4136ec799ad67c99c958266c
scope: 'Board opens the session''s own board again: the session directory follows the live pane, and the board root is the nearest .manna'
inputs: []
binding: sha256:cd053d5b27e6ad072ebd64e4fb44fb3c02362ac1a6231aaa9d8a505e96a8252f
---

# Handoff: Board opens the session's own board again: the session directory follows the live pane, and the board root is the nearest .manna

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-9eb053
```

## Scope

Board opens the session's own board again: the session directory follows the live pane, and the board root is the nearest .manna

## Inputs

- None declared.

## Work order

Erik 2026-10-28 13:18: Board from a session showed 'agent-do manna state --json refused: Storage not initialized (in /Users/erik/Custom-Coding)', waited ~7 s, then fell back to the estate. Worked for months, broken for weeks. Measured: this shell is tmux holy-shell-52-shell-7D5B2A4D, started at /Users/erik/Custom-Coding, pane now in holy-ghostty; the sessions table records working_directory=/Users/erik/Custom-Coding for every shell created since 2026-09-26 (older rows carry the project). Cause: 1a04ce38c (2026-09-26) stopped discovery rewriting the launch-spec directory and parked the live pane path in observedWorkingDirectory, which only the archive snapshot read; HolySession.workingDirectory (roster, git snapshot, new-shell inheritance, GitHub slug, board root) kept the creation directory, and new shells inherit the selected session's directory, so the umbrella spread. manna reads .manna in its cwd only (holy-ghostty/macos refused too). Fix: workingDirectory prefers the observed pane path; an observed change persists and refreshes git; HolyMannaBoardContext.boardRoot walks up to the nearest .manna for local sessions (repository root first, old root as fallback, remote paths unprobed). Tests: HolyMannaBoardContextTests, HolyDiscoveredWorkingDirectoryTests.sessionDirectoryFollowsTheObservedPaneAndBoardFindsItsManna. Receipts .dev/board-root-fix.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-9eb053`.
4. Commit with `Manna: mn-9eb053` and run `agent-do manna done mn-9eb053` only after the work is verified.
