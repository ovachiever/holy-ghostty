# Board cells clip and the way out stays put, 2026-11-02

Item mn-4399da on track mn-9a97cc. No push.

## What Erik saw at 12:41

Board, `all` filter, grep `mn-ed3cc3`, the one row hovered with `[claim & build]`: the digest ran straight through the TRACK column and the track title was drawn on top of it. In the top bar, "‹ terminal" was pushed too far left. "This is easy peasy visualization stuff that has been solved 50 years ago … you just don't blend shit into shit."

## Measured

- A hosting-view replica of `itemRow` truncated correctly (digest text 349 pt in a 354 pt cell, zero digest-coloured pixels in the track cell), with and without `.textSelection(.enabled)`, with and without `.clipped()`.
- The real `HolyMannaBoardView` rendered offscreen from a capture of aldebaran-group's `manna state --json` (`.dev/board-display/aldebaran-state.json`, 210 items) truncated correctly at 900, 1000, 1280, 1512, 1728 and, grep-filtered under `all` with the row selected, at 1512, 2000 and 2600 (`render/` PNGs).
- A hierarchy dump of the hosting view (`selectable-text-hierarchy-probe.swift`) showed the hover case: with `.textSelection(.enabled)` on the board root, every `Text` is backed by an AppKit `SelectionTextField` inside a `SelectionOverlay` host with `clipsToBounds == false`, sized to the truncated width but holding the whole string. The pointer over the row activates it and it draws the string through the next cell. The same dump showed `.clipped()` wrapping the platform view in an `_NSGraphicsView` with `clipsToBounds == true`.
- The crumb was `.fixedSize()` inside a centred fixed-width bar. Probe (`topbar-overflow-probe.swift`): at 1000 pt the terminal crumb's x was −116, at 1200 −16. The real render at 1000 and 1512 showed "‹ terminal" cut at the left and "refresh" cut at the right.

## Delivered

- Every fixed-width cell in the board, inbox, peer, claim, drop and estate rows is `.frame(width:).clipped()`. Those rows carry `.textSelection(.disabled)`; the inspector's prose keeps its explicit selection. A ledger row is scanned and clicked, not selected.
- The crumb: `‹ terminal › estate ›` is `.fixedSize().layoutPriority(2)`; the board name and `via host` truncate in the middle at priority 1; the grep field stays the compression valve. The bar is `.frame(width:alignment: .leading).clipped()`, so anything that still does not fit leaves on the right, never the left.
- `HolyMannaBoardBleedRenderTests`: renders the grep-filtered, `all`, selected row from a captured state when `HOLY_BOARD_RENDER_STATE_JSON` and `HOLY_BOARD_RENDER_DIR` are set; a no-op otherwise.

After: at 1512 the bar reads `‹ terminal › estate › aldebaran-group via re…ple.com` with `refresh` whole; at 1000 the way out sits at the left edge and the board name takes the squeeze (`a…up v…om`). Ledger unchanged where it was already right.

## Receipts

- `.dev/board-display/debug-tests.log`, `debug-tests.xcresult`: `HolyMannaBoardBleedRenderTests`, `HolyMannaBoardRenderSmokeTests`, `HolyMannaBoardContextTests` passed. Three failures in `HolyMannaBoardTests.presentingWithoutABoardLandsOnTheEstate` and the two `builder@example.com` cases of `HolyMannaBoardLinkTests` fail identically with this change stashed (`board-tests-without-my-change.log`); they exercise the remote client that `5528ea750` (2026-10-30, Host Link) rerouted. Not mine, left alone.
- Strict swiftlint clean on the view and the new test (`lint.log`).
- Renders: `render/` (before) and `render-after/`.
- Install: `install.log`.
