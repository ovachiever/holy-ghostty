# Archive Ask as a chat, 2026-10-28

Commit `1508aba69` (`feat(archive): make Ask work like a chat`), item mn-082eae on track mn-9a97cc. Installed through `scripts/install-holy-ghostty.sh` and relaunched by path. No push.

## What changed, as Erik will see it

- Send: the message appears at once in a raised amber-edged block. Below it a spinner line says what the researcher is doing (`thinking…`, `searching “…”`, `reading messages of <id>`), tool steps fold into one line per turn (`3 steps · scoped projects · searched “kernel zone” · read 2 sessions`, click to expand), and the answer lands in place. Fenced resume commands render as boxes with their own `[copy]`.
- Title: the sheet head shows the chat's title. It is the first prompt the instant it is sent, then the chat's own model writes a short title after the first exchange (title column only, `renameChat`, so a running turn's state is never clobbered).
- Composer: grows with the draft, scrolls past 40% of the sheet (`HolyArchiveMetrics.composerHeightFraction` = the TUI's secondary-pane share). Return sends, Shift-Return breaks the line (`onKeyPress` on macOS 14+, `onSubmit` fallback). `[send]` beside it.
- Model line under the field: `model gpt-6-astra ▾ · intelligence xhigh ▾`. The model menu lists the newest top-tier model of every family each lab serves, grouped Anthropic then OpenAI, computed from both live catalogs on open (`HolyArchiveResearchShortlist`); `all models ▸` holds the full catalogs; `other model id…` types one in place; `refresh catalogs`. Intelligence hangs off the value, not the label. No provider selector; the lab follows the model.
- Carried in from the working tree: tab and legend say `ask`, fullscreen toggle gone, Ask takes the full width.

## Receipts

- Debug tests: 56 passed, 3 suites (`HolyArchiveResearchModelTests`, `HolyArchiveModeTests`, `HolyArchivePresentationTests`); log and xcresult under `.dev/archive-ask-rework/`.
- Strict swiftlint: clean on all ten changed files (`.dev/archive-ask-rework/lint.log`).
- Gitleaks on the staged diff: no leaks (`.dev/archive-ask-rework/gitleaks.log`).
- Install: `.dev/archive-ask-rework/install.log`, exit 0, core payload verified.
- Shortlist rule checked against both live catalogs fetched today (142 OpenAI rows, 14 Anthropic rows): Anthropic → claude-fable-5-1, claude-opus-5-5, claude-sonnet-5-5; OpenAI → gpt-6.1-terra, gpt-6.1-sol, gpt-6-luna, gpt-6-sol, gpt-6-astra.

## Not yet verified in the installed app

Zoom Workplace was frontmost for most of the session (Erik in a meeting). Once Holy was frontmost, `agent-do macos click` on the rail's `Archive` button was refused: live local-control approval is required for scope `desktop` (snapshots are allowed, presses are not). An earlier press while Holy was in the background reported success and changed nothing. The check is filed as its own field-check item on the board. To check:

1. Archive → ask. Expect the head to read `$ new chat`, the model line under the field, no native pickers.
2. Type a question, press Return. Expect the message block at once, the spinner line, folded steps, the answer, then the head retitled within a few seconds.
3. Shift-Return should insert a line break; the field should grow and then scroll.
4. Open the model menu: two sections with checkmarks on the current model, `all models ▸`, `other model id…`, `refresh catalogs`.

If Return inserts a newline instead of sending, the `onKeyPress` hook is not reaching the field; the fallback is the existing `onSubmit`.
