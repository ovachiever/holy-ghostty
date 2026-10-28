# Archive Ask composer, 2026-10-28 (afternoon)

Item mn-56c24a on track mn-9a97cc. Follows the morning's `1508aba69` (Ask as a chat). No push.

## What Erik saw at 12:29

The installed Ask tab: the composer box filled 40% of the sheet with a two-line draft centred inside it, `[send]` stranded under its bottom-right corner, and the empty-state copy floating centred in an otherwise empty sheet. Erik: "look how ridiculously big the input area is … did you even use front-end design best practices".

## Causes, measured

An `NSHostingView` probe (`.dev/archive-ask-rework/composer-layout-probe.swift`) hosted the shipped modifier chain and the candidate, and read the frames back:

| case | shipped | fixed |
|---|---|---|
| composer box, empty draft | 300 (the cap) | 24 |
| composer box, two lines | 300 | 40 |
| composer box, sixty lines | 300, inner view 968 unclipped | 300, scrolls |
| empty state x in a 1940-wide sheet | 250 (centred) | 0 (leading) |

- `.fixedSize(vertical)` followed by `.frame(maxHeight:)` resolves to the cap for every draft and centres the field in it. The cap has to go on first, then `fixedSize`.
- A vertical `ScrollView` centres content narrower than itself. The measure-width frame needs an outer `.frame(maxWidth: .infinity, alignment: .leading)`.

A second probe with synthesized key events (`return-key-probe.swift`) tested the Return hook the morning handoff left unverified:

- Return reaches `onKeyPress` and sends; nothing is inserted.
- Shift-Return never reaches a handler keyed on `.return`; it falls through to `onSubmit` and submits. The morning claim "Shift-Return breaks the line" was wrong.
- The general `onKeyPress(phases:)` handler sees Shift-Return. `insertNewlineIgnoringFieldEditor:` on the field editor inserts the break at the caret (`a|b` → `a\nb`); `insertNewline:` submits. The field editor is found through the key window, then any window (nil key window under a test host).

## Delivered

- Composer: one line tall when empty (the search field's `grepFieldHeight`), grows with the draft, scrolls past 40% of the sheet. Footer row under the field: `model gpt-6-astra ▾ · intelligence xhigh ▾` on the left, `[send]` on the right, catalog errors on a line beneath.
- Transcript pinned to the leading edge at full width, turns capped at the measure.
- Empty chat: the invitation sits just above the composer, one short line ("Answers cite the sessions they rest on and end with resume commands. The first exchange names the chat."), not at the top of a void.
- Return sends; Shift-Return and Option-Return insert a line break at the caret.
- Status-bar legend on the ask tab: `return send · shift-return newline · esc sessions` (Escape there closes the chat and returns to the sessions list, `handleEscape`).

## Receipts

- Probes: `.dev/archive-ask-rework/composer-layout-probe.swift`, `return-key-probe.swift` (compile with `swiftc -O`, run; output quoted above).
- Debug tests: 56 passed, 3 suites (`HolyArchiveResearchModelTests`, `HolyArchiveModeTests`, `HolyArchivePresentationTests`), `.dev/archive-ask-rework/debug-tests-2.log` and `debug-tests-2.xcresult`.
- Strict swiftlint: clean on both changed files (`lint-2.log`).
- Gitleaks on the diff: no leaks (`gitleaks-2.log`). `git diff --check` clean.
- Install: `install-2.log`, exit 0, core payload verified (ReleaseFast, Zig 0.15.2); relaunched by path at 12:49.

## Still unverified in the installed app

`screencapture` still fails here ("could not create image from display") and `agent-do macos click` needs Erik's live local-control approval, so the look is proven by the hosting-view probe, not by a screenshot. Field-check item mn-480f8e covers the one real question-and-answer run; the Shift-Return claim in it is now backed by the key probe.
