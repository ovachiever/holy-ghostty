# Board opens the session's own board again, 2026-10-28

Commit `6dbc72782` (`fix(board): open the session's own board again`), item mn-9eb053 on track mn-9a97cc. No push.

## What Erik saw at 13:18

Board from a session in holy-ghostty: `agent-do manna state --json refused: Storage not initialized. Run 'manna-core init' first. (in /Users/erik/Custom-Coding)`, a wait, then the estate table instead of the project board. "It worked fine for months and then the past few weeks has been like this."

## Measured

- This shell is tmux `holy-shell-52-shell-7D5B2A4D`: `session_path` `/Users/erik/Custom-Coding`, `pane_current_path` `/Users/erik/Custom-Coding/holy-ghostty`. The stamped `@holy_working_directory` on that session is the umbrella.
- `sessions` table (read-only): every live shell created since 2026-09-26 records `working_directory = /Users/erik/Custom-Coding` with no repository root, while rows from August and early September carry the project directory. `tmux list-panes -a` shows the same split: older sessions started in their project, newer ones started at the umbrella and were moved by `cd`.
- `agent-do manna state --json`: umbrella refused in 0.9 s; holy-ghostty succeeded in 2.6 s; `holy-ghostty/macos` refused (manna reads `.manna` in its working directory only, no walk-up). `agent-do manna estate --json`: 7.0 s wall, 50 s CPU. That is the wait before the estate appears.

## Cause

`1a04ce38c` (2026-09-26, "discovery never overwrites a session's creation directory") fixed pane titles landing in launch specs by freezing the launch-spec directory and parking discovery's live pane path in `observedWorkingDirectory`. Only the archive snapshot read the new field. `HolySession.workingDirectory`, which the roster name, the git snapshot, new-shell inheritance (`contextualWorkingDirectory`), the GitHub project slug and the board root all read, kept returning the creation directory. Before that commit discovery rewrote the launch spec on every pass, so those readers followed the pane. New shells inherit the selected session's directory, so one session frozen at the umbrella seeded every shell created from it, which is why the symptom grew over weeks rather than appearing at once.

Local discovery itself is fine: the census uses the stamped directory, but each session's detail pass reads `pane_current_path` through the 2026-09-26 title rule, so the observation is the live path.

## Delivered

- `HolySession.workingDirectory` prefers `observedWorkingDirectory`; an attached tmux session without an observation keeps its recorded directory, and a non-tmux session keeps the surface pwd. The launch spec still keeps the creation directory.
- An observed directory change now marks the session changed, so it persists to `sessions.working_directory` and the git snapshot follows it.
- `HolyMannaBoardContext.boardRoot(repositoryRoot:workingDirectory:isRemote:boardExists:)`: the repository root when it holds `.manna`, else the nearest ancestor of the session's directory that does, else the old root (so the refusal and the estate fallback keep their meaning). Remote paths pass through unprobed.

Tests: `HolyMannaBoardContextTests` (six cases including a receipt against this checkout) and `HolyDiscoveredWorkingDirectoryTests.sessionDirectoryFollowsTheObservedPaneAndBoardFindsItsManna` (umbrella-created session, pane moved into `project/macos`, for both `createIfMissing` values: directory follows, launch spec stays, board root is the project).

## Receipts

- `.dev/board-root-fix/debug-tests.log`, `debug-tests.xcresult`: 81 tests in 5 suites, 80 passed. The one failure, `HolyMannaBoardActionsTests.hostMirrorFailureNamesTheFailedTmuxCommand`, fails identically with these files stashed (`mirror-test-without-my-change.log`, exit 65); its source and test file are unchanged since `e1e16f04f` (2026-10-22). Not mine, left alone.
- Strict swiftlint: the only finding is a pre-existing 9-parameter function at `HolySession.swift:2610`, present in HEAD (`lint.log`).
- Gitleaks on the staged diff: no leaks. `git diff --cached --check` clean.
- `HolySession.swift` carried seven uncommitted hunks from other agents; only my two were staged (`holysession-mine.patch`, applied with `git apply --cached`).
- Install: `install.log`.

## After relaunch

Existing rows adopt the live directory at the next discovery pass that observes them (the 15 s local refresh or the converge). Board from this session should open holy-ghostty's board directly. The umbrella sessions ("Palingenesis", "Iamthat App") still have no board and still land on the estate, which is correct.

Not touched: the 7 s estate read is agent-do's cost (`manna estate --json` walks every board); the title stamp and cross-host clobber from the 2026-10-19 roster notes are unchanged.
