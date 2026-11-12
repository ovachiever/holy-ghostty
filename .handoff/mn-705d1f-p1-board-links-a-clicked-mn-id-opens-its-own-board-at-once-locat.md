---
workflow: 2
manna: mn-705d1f
track: null
source: Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: '[P1][BOARD][LINKS] A clicked mn- id opens its own board at once: locate first, never read the whole estate to prove it'
inputs:
- Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43
binding: sha256:8dad924ba5f2f03a188452d4c0b4caa1efa7a841e9a82d69ae92fe3bcae634c4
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
