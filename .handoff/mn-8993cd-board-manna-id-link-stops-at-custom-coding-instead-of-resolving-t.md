---
workflow: 2
manna: mn-8993cd
track: mn-9a97cc
source: 'Erik 2026-11-03 screenshot and report: mn-9b4359 should resolve to agent-do'
base_commit: 4fb602e6e8333e4ce643afd76a5916ea96c6bd07
scope: 'Board: Manna ID link stops at Custom-Coding instead of resolving the owning project'
inputs:
- 'Erik 2026-11-03 screenshot and report: mn-9b4359 should resolve to agent-do'
binding: sha256:5a3b91201314c3df7a9e393496af0af42132f1436997c3ffc63d1d9c00a12046
---

# Handoff: Board: Manna ID link stops at Custom-Coding instead of resolving the owning project

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-8993cd
```

## Scope

Board: Manna ID link stops at Custom-Coding instead of resolving the owning project

## Inputs

- Erik 2026-11-03 screenshot and report: mn-9b4359 should resolve to agent-do

## Work order

Observed regression: command-clicking mn-9b4359 from the agent-do conversation opens Holy board filtered to that ID but shows Storage not initialized in /Users/erik/Custom-Coding (remote route eriks-mac-studio-1), so no item or Launch is available. Screenshot: /Users/erik/Library/Mobile Documents/com~apple~CloudDocs/Screen Shots/CleanShot 2026-11-03 at 9.26.02 PM@2x.jpg. Expected: resolve the cited ID to its existing agent-do board and display its normal claim/launch action, without Erik manually choosing a project. Do not initialize a parent-directory board.

Read-only findings: mn-9b4359 exists open with a sealed handoff in agent-do; local manna estate lists agent-do and no Custom-Coding board. Current source HolyMannaBoardLinkResolver already catches the canonical missing-board refusal and scans the origin host estate, so a missing board alone does not explain the runtime failure. Trace actual installed build and host route, focused context, refusal envelope, estate resolution, and asynchronous board refresh/cancellation before choosing a fix. Inspect the already-done mn-9eb053 (live pane directory versus launch directory regression); do not assume its source fix is active or sufficient in the installed app.

Relevant sources: HolyMannaBoardLink.swift, HolyMannaBoardClient.swift, HolyMannaBoardStore.openItemLink, AppDelegate.handleHolyAutomationURL, HolyMannaBoardContext, and existing HolyMannaBoardLinkTests. Preserve originating host identity, handle missing-board origin by resolving on that host, and prevent a stale origin refresh from replacing successful destination state. Refuse ambiguous IDs and transport failures with truthful evidence; do not pick a guessed board or silently cross hosts.

Acceptance: reproduce the observed parent-root failure through the real routing boundary; missing-board origin plus unique agent-do match opens the correct board and selection; cover remote typed Host Link responses, competing refresh completion, valid focused-board match, missing ID, ambiguous IDs, and failed estate reads. Command-click remains read-only navigation and never launches a worker itself. Record source tests separately from installed acceptance. No app installation, live session launch/injection, push or PR in this work order. Coordinate with the in-flight Holy rewrite; no parallel broad refactor. Return SUBMITTED for independent review with exact pins and receipts.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-8993cd`.
4. Commit with `Manna: mn-8993cd` and run `agent-do manna done mn-8993cd` only after the work is verified.

## Live session comparison, 2026-11-03

Read-only comparison identified this exact session through CODEX_THREAD_ID 01a18d74-9b11-70e3-8df1-8e646fddcd79 and tmux pane %145, session holy-shell-55-shell-591A3B3D, socket holy. Live pane_current_path is /Users/erik/Custom-Coding/agent-do, but @holy_working_directory is /Users/erik/Custom-Coding. Persisted session 9633705A-D2F7-4417-9961-F5BDF2F87D15 also has launchSpec.workingDirectory at the parent, despite its working_directory column being agent-do.

Comparison agent-do sessions: MI worker holy-worker-d7374883-95f6-4527-8a32-6903a350f8b8 (%168) and DPT holy-shell-35-shell-723D68A7 (%64) both have live pane_current_path AND @holy_working_directory AND launchSpec directory at agent-do. These are comparison sessions, not independently GUI-tested successful clicks.

Direct code cause in current source: Remote/HolyHostLinkHostsAdapter.swift:108 chooses optional("@holy_working_directory") before optional("pane_current_path"). Thus the Host Link discovery path selects this session's stale parent metadata even while it receives the correct live directory. Screenshot's route is via eriks-mac-studio-1, consistent with that path. The legacy discovery format in HolyRemoteTmuxDiscoveryService.swift:623 has the same precedence. Fix current-directory versus launch-directory semantics at the owning discovery boundary; preserve creation metadata separately. Add a fixture with conflicting metadata and live directory, and retain separate tests for estate fallback after a missing board. No sessions, tmux options, or database rows were changed in this comparison.

## Broader census: mismatch is not unique

Read-only census of all 45 live panes on the local holy tmux socket found 15 mismatches (all stored at Custom-Coding while live in a project): holy-ghostty: 6, versova-works: 2, versova-supply-intelligence: 1, agent-do: 2, aldebaran-group: 2, business-plan-builder: 1, vms.io: 1. The other 30 match. This includes a second agent-do session and thirteen non-agent-do panes. No command-click was exercised in this census; it does NOT establish 15 click failures. The stale directory is a proven broader discovery defect, but cannot alone explain why Erik observes only this session failing. Compare a demonstrated working mismatched session with this one through the actual installed host/context/resolver path, including estate fallback and refresh/cancellation, before claiming complete root cause. Census receipt: agent-do/.dev/independent-integration-review/session-directory-census.json.

## Second observed click, 2026-11-11 (Erik)

Erik, 2026-11-11 09:35, to the builder: Command-clicking `mn-f568d0` from a Holy session opened the holy-ghostty board filtered to that id with no rows; the item belongs to agent-do; it was a Command-click, not a typed search. "Cover an existing but wrong origin board, alongside the earlier missing-board case. The click should open agent-do and select the item." Screenshot: `CleanShot 2026-11-11 at 9.29.24 AM@2x.jpg` in the iCloud Screen Shots folder.

## Builder return, 2026-11-11

**SUBMITTED for independent review.** Builder `claude-db073adc889047ef` (Fable 5.2, max). Code: `2f624db29` on `main`, parent `74f040788`, not pushed. Source acceptance is executed and recorded below. Installed acceptance is its own item, `mn-bb14d8`; nothing was installed, launched or screenshotted in this lane. The item is unmanaged (`manna assess`: `managed: false`, `next_action: agent-do manna done`), so `manna submit` refuses it and the close followed the 2026-09-09 ruling: done on receipts, the installed check filed separately.

Binding at claim: `sha256:7cd4802447e3f0b3ef7f625ec817f6013d0ac7588f334c24933e5b98c60983b7`, recomputed with manna's own rule (`workflow.rs`, `binding_material`) and equal to the board row, the frontmatter and the dispatch.

### What was wrong

Three causes, stacked. Each was read or measured; none is inferred from the screenshots.

1. **The search of the host's other boards died on a registered root that holds no board.** `agent-do manna estate --json` on the Studio lists 35 roots, all `exists: true`. One, `fritsch-food`, is an empty `.manna` directory dated 2026-06-22, and `manna state --json` there exits 2 with "Storage not initialized". The resolver treated that refusal as absence only at the origin; anywhere else in the estate it ended the whole search. Run through the production resolver, the production client and the real CLI before any change: `mn-f568d0` from holy-ghostty threw after 43.3 s, `mn-9b4359` from `~/Custom-Coding` after 39.6 s, both naming `fritsch-food`. Every cross-board click on this host failed this way; same-board clicks never reach the search, which is why most clicks worked.
2. **A remote origin without a board never reached the search at all.** Since `5528ea750` (2026-10-30) the host helper opens `<directory>/.manna` before it runs the CLI. For a directory with no `.manna`, or no directory, the real helper answers with an error frame, `code FileNotFoundError, stage operation`, never the CLI's refusal (probe against the real helper in a private temp HOME). The resolver recognised only the CLI's words, so `Custom-Coding via <host>` stopped there with a transport-shaped error. The existing remote tests could not see this: their fixture looked for the directory in the quoted argv of the ssh command that Host Link replaced, and both remote cases failed on their first executed run (baseline: 20 ran, 18 passed, 2 failed).
3. **Host Link's census reported the wrong directory for a pane that moved.** `HolyHostLinkHostsAdapter.sessions` took `@holy_working_directory` ahead of `pane_current_path`, as this handoff's comparison found. Those census rows become a remote session's observed directory whenever a scope's rich inspection has not completed (`applyDiscoveredRemoteSessionMetadata` applies them unfiltered; the local path filters them, with a comment saying why), and they seed a session attached from Hosts. So a MacBook view of a Studio shell created at the umbrella started its link at the umbrella.

One more thing made the failure look worse than it was reported: the Board showed nothing while it searched, and the origin's own refusal overwrote the search's answer on the next live read (75 s cadence).

The build that produced the 2026-11-03 screenshot cannot be identified from here. Both machines now run 2026-11-10 builds (Studio binary 09:19, MacBook 14:33, read over SSH) that include the `.manna` pre-open; that screenshot's text is the CLI's refusal over a remote route, which today's helper does not produce for a directory without `.manna`.

`mn-9eb053` (6dbc72782) is an ancestor of `565115561`, the last source commit before the installed Studio build, and the 2026-11-11 screenshot shows the session's own board, so its local fix is active. Its end-to-end test is not running: see the neighbour receipts.

### What changed

- `Board/HolyMannaBoardLink.swift`: a directory without a board is an answer anywhere in the search (origin or estate): no item lives there. Every other failure still blocks, and a board that cannot be read is named (`HolyMannaBoardLinkError.unreadableBoard`). The result records which boards were read and which roots held none. An optional progress callback reports the estate read and each board's reply.
- `Board/HolyMannaBoardClient.swift`: `state(for:)` turns Host Link's absent-directory failure into `HolyMannaBoardClientError.noBoard`; `isAbsentBoard` is the one definition of "no board here" (the CLI's refusal, or the typed absence). The estate read never takes that failure for absence.
- `Board/HolyMannaBoardStore.swift`, `Board/HolyMannaBoardView.swift`: a link owns one line under the lens chips. While searching it shows a spinner, what is being read (`Finding <id>: N of M other boards on <host> read…`) and seconds since the click. When a search ends without an owner the answer stays there, above the origin's own failure line, until the search is edited or a board is chosen. The origin's read failure is no longer replaced by, and no longer replaces, that answer. A stopped search removes its line.
- `Remote/HolyHostLinkHostsAdapter.swift`, `Remote/HolyRemoteModels.swift`, `Tmux/HolyTmuxLifecycleIdentity.swift`: a census row's `workingDirectory` is where the pane is (live path, the creation register only when tmux reports none), the rule `holy_host_inspect.zsh` already applies. The register rides apart as `launchWorkingDirectory`, and legacy missing-name identity evidence compares against it, so that comparison is unchanged for census rows.

Left alone on purpose: the local identity inventory (`identityDiscoveryScript`) still prints the creation register first. Its rows never become an observed directory (the local refresh applies only inspected rows), and `identityInventoryReadsStableMetadataFromScratchServer` pins that field as the stable register. `AppDelegate.handleHolyAutomationURL` is untouched. No stale-origin replacement defect was found in `applyState` (it keeps only the current key); two tests now pin both orders.

### Receipts

All `xcodebuild` runs from `macos/`: `xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests <-only-testing flags as a zsh array> -derivedDataPath ../.dev/DerivedData-mn-8993cd -resultBundlePath ../.dev/verification/mn-8993cd/<run>.xcresult`. Counts are from `xcrun xcresulttool get test-results summary`. Every row below was executed, not only compiled. Bundles and logs are under `.dev/verification/mn-8993cd/` (`.dev` is ignored by git).

| Run | Suites | Result |
|---|---|---|
| `baseline` at `74f040788`, before any change | `HolyMannaBoardLinkTests`, live reproduction | 20 ran, 18 passed, 2 failed (the two remote cases, fixture reads retired ssh argv); live reproduction threw on `fritsch-food`, 43.3 s and 39.6 s |
| `run2`, fix in place | five link suites, live reproduction | 44 ran, 44 passed; live reproduction resolved both ids to `/Users/erik/Custom-Coding/agent-do`, 38.7 s and 35.6 s, 35 estate boards |
| `final-link`, the committed tree | `HolyMannaBoardLinkTests`, `HolyMannaBoardLinkAbsentBoardTests`, `HolyMannaBoardLinkSearchTests`, `HolyMannaBoardLinkDestinationTests`, `HolyMannaBoardLinkOriginTests` | 43 test functions (89 cases) ran, 43 passed, 0 failed, exit 0. 24 functions (49 cases) are new |
| `final-neighbors`, the committed tree | `HolyMannaBoardTests`, `HolyMannaBoardActionsTests`, `HolyMannaBoardContextTests`, `HolyMannaBoardRenderSmokeTests`, `HolyAutomationURLEntryPointTests`, `HolyTmuxLifecycleIdentityTests`, `HolyHostsDiscoveryTests`, `HolyDiscoveredWorkingDirectoryTests`, `HolyRemoteTmuxDiscoveryTimeoutTests` | 135 ran, 133 passed, 2 failed, exit 65 |
| `head-discovered-directory`, this lane's changes set aside | `HolyDiscoveredWorkingDirectoryTests` | 9 ran, 7 passed, 2 failed: the same two |
| Python, real host helper | `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_board_archive.py' -v` | 4 ran, OK; one is new and pins the typed absent-board reply |

The two red tests in `final-neighbors` are `liveSessionKeepsCreationDirectoryAndRecordsExistingObservation` and `sessionDirectoryFollowsTheObservedPaneAndBoardFindsItsManna`: "The test runner exited with code 1 before finishing running tests." They fail identically at HEAD without this change. The second is `mn-9eb053`'s end-to-end guard. Cause not established; parked as `mn-2cebb8`.

The live reproduction was a temporary test (kept as `live/HolyMannaBoardLinkLiveDiagnostic.swift.txt`, never committed) that ran `HolyMannaBoardLinkResolver(client: HolyMannaBoardClient())` against this machine's estate with read-only verbs. Its four lines are `live/live-resolution-before-after.txt`. Estate timings, the duplicate-id census and the helper probe are `live/estate-state-timings-2026-11-11.txt`.

Acceptance, by the work order's own list:

- Parent-root failure reproduced through the real boundary: the live reproduction (real resolver, client, CLI, estate), before and after; and `movedRemotePaneStartsItsLinkFromItsOwnBoardAndTheUmbrellaStillFindsTheOwner`, which takes a census pane with conflicting registers through the adapter, a live deferred `HolySession`, `HolyMannaBoardContext.focused(session:)` and the store.
- Missing-board origin plus a unique agent-do match opens the right board and selection, and Erik's wrong-origin-board case: `clickOnAnotherBoardsItemLandsOnThatBoardWithTheItemSelected`, six cases (local and remote, three origin shapes).
- Remote typed Host Link replies: `remoteDirectoryWithoutABoardAnswersNoBoardNotATransportFailure`, `everyOtherHostLinkFailureStaysAFailure`, `estateReadNeverTakesATypedFailureForAbsence`, every remote case of the search and destination tests, and the Python contract test against the real helper.
- Competing refresh completion: `originReadThatFinishesAfterTheDestinationCannotReplaceIt` (a late refusal, and late rows of another board), `originFailureDuringTheSearchShowsTheSearchThenTheDestination`, `outcomeOfASearchThatFoundNothingSurvivesTheOriginsLiveRefresh`.
- Valid focused-board match, missing id, ambiguous ids, failed estate reads, an unreadable board: `HolyMannaBoardLinkSearchTests` and `searchWithoutAProvenOwnerStaysOnTheOriginAndSaysWhy`.
- Read-only navigation: every destination and dead-end test asserts that only `manna state` and `manna estate` ran, no dispatch or mutation is pending, and the launcher was never called. The search never leaves the host the click came from.

The line itself was looked at in three offscreen renders (`render/link-search-waiting.png`, `link-search-landed.png`, `link-search-dead-end.png`), the repository's hosting-view harness. That is a drawing of the view in the test host, never the installed app.

### What this does not prove

- Nothing here ran in the installed app. `mn-bb14d8` is that check, with the three clicks to make and what each should show.
- No real SSH route was exercised. The remote replies are the ones the real helper gave in a local probe.
- The census fix reaches a live remote session at its next metadata refresh; the cadence was read, not timed.

### Findings left for a decision

- **A cross-board click is correct now and slow.** 36 to 39 s on this estate: the search reads every board's full state to prove the match unique, and `aldebaran-group` alone takes about 29 s. The owner answers in about 1.7 s. Holy cannot shorten this with the verbs it has. Parked as `mn-7164cd`.
- **Ids copied into registered worktrees are refused as ambiguous.** 125 of agent-do's 224 ids also live on its five registered worktrees. From agent-do itself they open at once; from any other board the search names the holders and asks for a choice, as the work order requires. Whether the primary checkout should win is Erik's call. Parked as `mn-a6156b`.
- `fritsch-food` is still a registered root with an empty `.manna`. It no longer blocks links. Nothing was done to it.
