---
workflow: 2
manna: mn-705d1f
track: null
source: Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: '[P1][BOARD][LINKS] A clicked mn- id opens its own board at once: locate first, never read the whole estate to prove it'
inputs:
- Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43
binding: sha256:6af0043323110e5a58ad7df3e6f26df17fc108bbfff0449b4e737734f175634c
---

# Handoff: [P1][BOARD][LINKS] A clicked mn- id opens its own board at once: locate first, never read the whole estate to prove it

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-705d1f
```

## Scope

[P1][BOARD][LINKS] A clicked mn- id opens its own board at once: locate first, never read the whole estate to prove it

## Inputs

- Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43

## Work order

Observed 2026-11-12 on the Studio: command-clicking mn-94da98 (a holy-ghostty item) from a session in agent-do opened the agent-do board, searched for about 100 seconds (29 of 34 other boards read at 86 s), then failed: 'Could not resolve mn-94da98: /Users/erik/Custom-Coding/aldebaran-group could not be read, so a unique match is not proven. Host Link child: read_timed_out'. The item was never shown. Cause: HolyMannaBoardLinkResolver.resolve reads the origin board, then the full derived state of every other registered board (35 registered here) to prove uniqueness, and one unreadable board vetoes a match already found. Measured the same afternoon: 'agent-do manna state --json' on aldebaran-group takes 25.31 s; 'agent-do manna show mn-94da98' run from the wrong board answers in 0.37 s naming the board that holds it ('it lives on holy-ghostty'); a plain text scan of every .manna/issues.jsonl under Custom-Coding finds the one holder in 0.054 s. Required behavior: resolve by locating the id, not by reading boards. Ask the host for which registered boards hold the id (the lookup manna already performs for its wrong-board pointer), open the holder directly, and never open the origin board first when it does not hold the id. One holder opens at once. Several holders show a chooser naming each board. A board that cannot be read is reported beside the result and never blocks a match found elsewhere. Whether agent-do needs a new machine-readable locate verb or an existing surface suffices is a taxonomy decision for Erik before any agent-do code; record the counterpart if one is filed. Supersedes the prove-by-full-read rule from mn-5a26f9 and the absent-board amendment mn-8993cd. Verification: (1) with 35 registered boards including one made unreadable, clicking an id held by exactly one other board shows that item in under 2 seconds, measured; (2) the origin board is never displayed for an id it does not hold; (3) an id on two boards shows a chooser; (4) an id on no board says so within the same bound; (5) remote hosts take the same path through Host Link; (6) tests cover each case with a slow and a failing board fixture.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-705d1f`.
4. Commit with `Manna: mn-705d1f` and run `agent-do manna done mn-705d1f` only after the work is verified.

## Investigation return: 2026-11-12

Outcome: claimed by `codex-01a1d1ff4b6879d1`; implementation is waiting for the CLI taxonomy decision explicitly reserved to Erik in this work order. The item remains `in_progress`. No acceptance requirement is marked verified, and no counterpart has been filed before that decision.

The original handoff was verified against canonical `manna show mn-705d1f --json`: normalizing only the frontmatter binding field to `binding: ''` produced `sha256:1681d63678b935170f0685cc9ebeafd0b3f22cafc17be5bc4430219179bd96a2`, matching both the supplied binding and canonical `handoff_digest`. The nearest applicable filesystem instruction file is `/Users/erik/Custom-Coding/AGENTS.md`; this checkout has no nearer `AGENTS.md`. Coord focus and claims cover this handoff and `.dev/verification/mn-705d1f`. Coord need: `mn-705d1f-locate-taxonomy`.

### Verified findings and proposed decision

- `HolyMannaBoardLinkResolver.resolve` in `macos/Sources/HolyGhostty/Board/HolyMannaBoardLink.swift` reads the origin state, estate, and full state of other boards. A failed read throws away matches already found.
- `openItemLink` in `macos/Sources/HolyGhostty/Board/HolyMannaBoardStore.swift` calls `present(context: origin)` before resolving. `prepare` reads and may display the origin's cached state. Changing the resolver alone would leave the wrong-board presentation defect.
- In agent-do at `7c61cf4c51de1be54f92ed00605aa509b3c1cd3b`, `tools/agent-manna/src/main.rs:1037` contains the existing registered-board lookup. It returns the first matching board, silently skips unreadable boards, and exposes its result only through the wrong-board error string. It cannot satisfy the duplicate chooser or read-warning requirements.
- Executed `agent-do manna show mn-94da98 --json` from the agent-do checkout: exit 1 in 0.318318 seconds, returning a YAML prose refusal naming holy-ghostty. `--json` does not make this failure a structured lookup response. `manna --help`, `show --help`, `list --help`, and `estate --help` expose no suitable lookup surface.
- Recommendation awaiting Erik: add `manna locate <id> --json` as the canonical structured lookup, returning every matching board name/root, inspected-board coverage, and per-board read failures. Registry failure must remain an error. A readable match is usable alongside warnings; no-match wording must preserve incomplete coverage. Record an agent-do counterpart after approval and route Holy's local and remote calls through the supported Host Link board-read operation. Do not parse the prose pointer or duplicate Manna's registry scanner in Holy.

Raw command output, timing, source pins, and the original binding receipt are in `.dev/verification/mn-705d1f/preflight.json`. The shared checkout advanced from `c2f5843d91adb2b2e700959de7502a20587919ec` to `ae9ece05cee5695138468aafe366f676798ab8d0` during inspection; these are other workers' commits. Other workers' staged and unstaged files were preserved.

### Validation and continuation

No source code was edited. No build, compiled-test pass, or executed-test pass is claimed. `xcodebuild test` has not run. No implementation commit exists. No installed app was launched, no installer or screenshot ran, and no live session was spawned.

After the taxonomy decision and a concrete producer contract, establish exact source-path claims and isolate compilation from the other active writers. Managed Integration is currently off. Keep Manna lifecycle operations in the canonical checkout. The focused validation surface is `HolyMannaBoardLinkTests`, `HolyMannaBoardLinkRoutingTests`, affected Board client/model tests, and Host Link board-operation tests. Replace obsolete uniqueness-veto and origin-first assertions; cover 35 registered boards, slow/failing unrelated boards, one/two/zero holders, cancellation, and both local/remote host routing. The existing routing suite contains a rendered-image case; respect the lane's no-screenshot boundary when selecting cases.

Use the repository's `xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests` command from `macos/`, with exact `-only-testing` selectors and isolated `.dev/` DerivedData/result bundles. Read executed counts with `xcrun xcresulttool get test-results summary --path <bundle>`. Verify the imported core before a ReleaseLocal build as documented in `docs/holy-ghostty/engineering-spec.md`; do not substitute a local core build. App-hosted test execution is authorized by the dispatch. Coordinate the live/visual acceptance window only after the implementation and focused tests are ready; the measured under-two-second click-to-item acceptance remains open.

Lessons logged: 2 (new), `les-94252b` and `les-40c178`. Decisions logged: 0 (new). The taxonomy question is pending, not approved.

## Builder return: 2026-11-12, approved producer and Holy implementation

Outcome: source implementation and automated acceptance are complete. Installed-app visual checks and a connection to an actual SSH host are pending the coordinated acceptance window requested from Erik at close. This item remains `in_progress`; do not mark it done on the following automated receipts alone.

Erik approved exactly `agent-do manna locate <id> --json` on 2026-11-12 at 17:14. The counterpart `mn-67ea8d` was already filed; it was claimed, built, tested, sealed, committed (`b9e9ce67194ef583248c18008d018946552a91e5`, documentation `a0cbab7`), and closed on its receipts. Its original verified seal was `sha256:b61d9795abc30b1d913f688f6df1a98f14fa9bc4baf9cf9901ba05385bc4d34d`. The exact live federation command is `agent-do manna relate`, not `manna federation relate`; it recorded this item's `depends_on` relation to `manna://mb-615bf342bcb87e41e7d54a7c6c0b84ae/mn-67ea8d` in `.manna/federation.yaml`.

### Changes and commits

Holy implementation: `ac5d3abd6` on the primary checkout, cherry-picked from isolated, verified `ecc752f04` on branch `mn-705d1f-locate-links`. Both carry `Manna: mn-705d1f`. The source worktree is `/Users/erik/Custom-Coding/holy-ghostty-mn-705d1f-locate-links`.

- Board links make one host-level locate request, independent of the origin directory. They neither read nor display the origin board, including cached origin rows. Late origin reads cannot replace the destination.
- A unique holder opens directly. Its canonical id, title, type and status are displayed from locate immediately; full board state then fills in asynchronously. No derived item is fabricated, and lifecycle actions stay unavailable until full state is read.
- Multiple holders present buttons naming each board and exact root. Only the chosen holder's full state is read. No holder returns a visible answer with coverage and warnings. Unreadable boards remain beside the result and do not veto a match.
- Host Link adds the read-only `board.locate` operation with a strict id-only argument contract. Remote invocations remain on the originating host. Unsupported/malformed producer replies fail visibly without a scan or prose-parsing fallback.
- Link navigation no longer triggers the implicit whole-estate refresh after landing. Normal explicit estate navigation retains its existing behavior.

The worktree began at `e3123990d`, which already contained the other worker's `mn-4bce42` cleanup implementation (`76bbf1d21`). The Host Link diff adds only the lookup operation and its board-read dispatch. Primary integration preserved foreign `scripts/test-holy-quiet-host.py`, board and drift edits. No push or pull request occurred.

### Executed verification

Primary receipt directory: `.dev/verification/mn-705d1f/`. Full logs, all attempts and result bundles remain in the isolated worktree under `.dev/mn-705d1f/`; final result bundle is `xcode-progressive/tests.xcresult` there. `verified-tests.json` and `xcode-summary.json` summarize the executed results, not compilation.

1. `swift test --package-path macos --scratch-path .dev/mn-705d1f/swift --filter HolyHostLinkWireTests`: 18 executed, 18 passed, zero failures.
2. `PYTHONPATH=macos/Tests/HostLink python3 -B -m unittest test_board_archive -v`: 5 executed, 5 passed. This includes the production helper over its real framed transport and the real CLI, with 35 boards, a malformed ledger, slow derivation inputs, zero/one/two holders, and rejected extra/invalid arguments. Host Link locate measured 0.444458 seconds for one holder and 0.319885 seconds for no holder.
3. Final app-hosted run used the canonical `scripts/test-holy-quiet-host.py`, executing `xcodebuild test` serially with explicit selectors for `HolyMannaBoardLinkTests`, `HolyMannaBoardLinkDestinationTests`, `HolyMannaBoardLinkAbsentBoardTests`, `HolyMannaBoardLinkOriginTests`, and `HolyMannaBoardTests`. Result: 56 executed, 56 passed, zero failed or skipped. It did not run GhosttyUITests or rendered-image suites. The exact command is in `xcode-progressive/command.json`. Environment: `TEST_RUNNER_HOLY_LINK_LIVE_ID=mn-705d1f` and `TEST_RUNNER_HOLY_LINK_LIVE_ORIGIN=/Users/erik/Custom-Coding/agent-do`, enabling the read-only real-estate timing case.
4. The final quiet-host sampler recorded 141 samples at 0.2-second intervals and zero frontmost-application changes. The selected suites do not write the general pasteboard. App-hosted test host execution is distinct from an installed-app launch.
5. `swiftlint lint --strict --quiet` on the seven changed Swift files and `git diff --check`: passed.
6. `scripts/build-holy-ghostty-core.sh import /Users/erik/Custom-Coding/holy-ghostty/.dev/combined-hosts-indicators-build-20261106/HolyGhostty-Core-ReleaseFast-verified.zip` and `scripts/build-holy-ghostty-core.sh verify`: passed, core fingerprint `df28bebb6ebfe4a473978513324c78da1f5148e4952f7f59d53e3806f7781141`, ReleaseFast, Zig 0.15.2. No local core rebuild.
7. `xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty -configuration ReleaseLocal -derivedDataPath .dev/mn-705d1f/ReleaseDerivedData SYMROOT=build build`: `BUILD SUCCEEDED`. This is compilation, separate from the executed tests above.

### Measured click-to-item bound

Measurements start at the production `openItemLink` click handler and stop when the destination's canonical item fields are published to the Board view. They are app-hosted production-store measurements, not physical Command-click or installed-app screen measurements.

- Real machine estate: `mn-705d1f` clicked from the agent-do origin reached the visible item on holy-ghostty in **0.665109 seconds**, below 2 seconds. The live registry contains 35 boards. Full board details arrived at **2.980557 seconds**.
- Isolated 35-board estate including one unreadable ledger, using the real CLI: visible item in **0.703787 seconds**, full details in **1.487500 seconds**.
- Slow-holder tests deliberately hold the full-state response and verify that canonical item fields are already visible under the bound, while no synthetic derived item or lifecycle action is available. Both local and remote invocation routes are covered.
- Scripted store cases cover zero/one/two holders, a permanently held unrelated state read, and a failing board. Real helper tests above measure no-holder and multiple-holder transport responses separately.

The first app-hosted attempt failed 3 of 25 tests: implicit post-landing estate reads violated the lookup-only invariant, and a full-detail deadline missed. Those failures are retained in `xcode-r1/`. A direct read of the actual Holy holder state took 4.297305 seconds, proving the initial full-state-gated implementation could not meet the bound. The final implementation displays the real locate fields first and loads complete details afterward. Subsequent runs passed 5/5, 54/54, then the final 56/56 tests. An earlier package selector matched no tests and is compile-only evidence. An older core archive failed the input-fingerprint check and was not used; the matching archive above passed the supported importer.

### Remaining acceptance and continuation

Erik was asked at close to authorize the coordinated installed-app install/relaunch and visible local/remote link checks. No answer has yet been recorded. No installed Holy was launched, installed, or captured during this lane, and no live coding session was spawned.

In the acceptance window, verify the actual Command-click displays the correct board and located item immediately, inspect the chooser and retained unreadable-board warning, and check an actual SSH host through Host Link. The remote host must expose the approved `manna locate` producer; its deployment/version has not been inspected or updated here. Do not claim remote installed acceptance from the loopback helper fixture. Preserve the 2-second distinction between first visible canonical item and subsequent full board details. Reseal this handoff with that final evidence, then close only when required acceptance is satisfied.

Lessons logged this continuation: 5 (new), three on agent-do (les-efb65a, les-f18ecb, les-776508) and two on Holy (les-3c5de8, les-4e1ea3). Decisions logged: 2 (new), dec-278955 records Erik's explicit verb approval; dec-88ebb6 records canonical locate fields displayed before full-state derivation. The earlier investigation's two lessons remain separate.

## Closure return: 2026-11-12, Coord follow-up

**Outcome: mn-705d1f is done.** Erik's 19:15 approval, recorded by the coordinator in drp-f5cc02ebc096, explicitly replaced the earlier hold-for-live-acceptance requirement with closure on verified source receipts plus a separate field check owned by Erik. That check is **mn-49c29a**, open and unclaimed, with owner Erik named in its title and work order. Its handoff is `.handoff/mn-49c29a-field-check-locate-first-board-links-locally-and-over-ssh-in-und.md`. Installed local and actual SSH-host acceptance remain pending there; no installed acceptance is claimed by this closure.

The three direct action drops were acknowledged in actual creation order: drp-f5cc02ebc096 (01:16:43Z), drp-dd863f0a80a3 (01:26:05Z), drp-d24c05bddb1e (02:10:10Z). The closure was held until the newer reported test failure was diagnosed and corrected. `holy_host_agent.py` was released at 02:18:09Z; its worker's later revision and commit 8ff28eb27 were acknowledged, and the release request was resolved again. No further helper edits were made.

### Discriminating regression test and correction

The unchanged `HolyMannaBoardActionsTests` suite was executed on both sides of ac5d3abd6 in the isolated worktree:

| Source | Executed result |
| --- | --- |
| ac5d3abd6^ = 35710db24 | 39 passed, 0 failed, 0 skipped |
| ac5d3abd6 | 38 passed, 1 failed, 0 skipped; only trackLinkSelectsWithoutDispatching failed |
| Current main base 8ff28eb27 plus fixture correction | 39 passed, 0 failed, 0 skipped |

The failure was a missed test-fixture update in my change: the Actions fixture answered the new `manna locate` request with a full `manna state` payload. The production client correctly rejected that mismatched response. The corrected fixture supplies the canonical locate payload, then holder state. The test asserts exactly those two navigation reads, selected track type/id, no claim, no launched worker, and dispatch only after the explicit request. It now dismisses on any assertion failure and surfaces a failed lookup's notice instead of only a generic timeout.

Correction commit on main: **df9dd21a38b6a7729271c3bf76ee9fbe359aa86b**, Conventional Commit `test(board): model locate replies in track navigation fixture`, trailer `Manna: mn-705d1f`. Worktree commit: 745b9efe8a1962fa321fbc0f98e116e3c27f2907. Only `macos/Tests/HolyGhostty/HolyMannaBoardActionsTests.swift` changed; no production behavior or other worker's dirty files changed.

### Executed commands and evidence

All new receipts are under `.dev/verification/mn-705d1f/track-regression/`. `summary.json` pins the source commits and results. Each of `before-actions/`, `after-actions/` and `fixed-actions/` retains the actual command, xcodebuild log, xcresult, parsed executed counts, focus samples and clipboard-hash receipts.

The unchanged guarded runner was pinned from primary ca038fa05 as `quiet-runner-ca038fa05.py`; the peer's ongoing runner and pasteboard-attribution edits were not used or modified. It aborts on focus change and hashes clipboard bytes before and after without recording their contents.

```bash
python3 /Users/erik/Custom-Coding/holy-ghostty/.dev/verification/mn-705d1f/track-regression/quiet-runner-ca038fa05.py \
  --source-root /Users/erik/Custom-Coding/holy-ghostty-mn-705d1f-locate-links \
  --output /Users/erik/Custom-Coding/holy-ghostty/.dev/verification/mn-705d1f/track-regression/fixed-actions \
  --derived-data .dev/mn-705d1f/DerivedData \
  -- -testPlan HolyQuiet -only-testing:GhosttyTests/HolyMannaBoardActionsTests
```

This executed `xcodebuild test`, serially, with GhosttyUITests excluded. Before/after runs used the same suite selector without `-testPlan HolyQuiet` because those exact historical commits predate that plan. Final SwiftLint on the changed Swift file and `git diff --check` passed. The earlier ReleaseLocal build receipt remains valid for unchanged production source; no extra ReleaseLocal build was run for this fixture-only correction.

All three executed runs recorded zero frontmost changes and identical before/after clipboard hashes. The observed frontmost application was loginwindow, so these receipts apply to a locked desktop only. They do not establish unlocked-desktop quietness or attribute clipboard writes. An initial function selector without Swift Testing parentheses matched zero tests; its `before/` receipt is retained as compilation only, not a test pass.

### Closure and remaining field work

`agent-do manna assess mn-705d1f` reported owner authority, no required managed checks and closable true. `agent-do manna done mn-705d1f` then succeeded on the source and executed-test receipts. The original 8dad924ba5f2... work-order binding was reverified before closure. The regression drop drp-dd863f0a80a3 is resolved, and the helper-release drop drp-d24c05bddb1e is resolved.

Closing the item made drp-f5cc02ebc096's pinned assignment stale before its resolve call. Coord refused recipient retirement, so the original owner was sent the completed receipts through drp-72ed362d61db, pointing at `.dev/coord-replies/2026-11-12-mn-705d1f-actions-followup.md`. The coordinator retired the original closure drop at 02:27:17Z; this was verified from the live Coord ledger, and the follow-up request was then resolved. **All three original drops are resolved.** The refusal remains in the receipt directory; no recipient guard was bypassed. Closure documentation was committed as 07c529a11 before this final ledger confirmation.

Field check mn-49c29a gives Erik exact installation, local single-holder, absent-origin, actual SSH-host, no-holder, duplicate chooser and unreadable-board steps, with the two-second first-visible-item bound and separate full-detail timing. Earlier automated measurements remain 0.665109 seconds on the real 35-board estate and 0.703787 seconds on the unreadable-board fixture. Physical-click measurements are still pending. No install, installed-app launch, screenshot, live session, push or PR occurred during this follow-up.

The final handoffs and Coord return are mirrored through `agent-do obsidian save` into `+/Holy Artifacts/Manna`. The save API returns `record.path` relative to the configured vault; final verification joins that path to the vault and checks the actual saved content. Nothing was copied to Transfer.

Lessons logged this follow-up: **4 (new)**, les-fae019 (protocol fixture and nonzero executed counts), les-6873ca (nested CLI discovery), les-34613c (stale item drop after closure), and the final Obsidian structured-path receipt lesson. Decisions logged: **1 (new)**, dec-ab5111 (Erik-approved closure with a separate field check).
