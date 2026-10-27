# Archive model picker delivery, 2026-10-27

Implementation complete in local commit `5410e34aa` (`feat(archive): select provider models and intelligence per chat turn`). No push or installation was performed. Live paid-provider calls and visual acceptance in the installed app remain unverified.

## Delivered

- Archive has OpenAI and Anthropic provider selection, live model catalogs with refresh, and direct model ID entry. Catalog errors are visible; model access and text/tool compatibility are ultimately enforced by the provider API.
- Intelligence follows the model: explicit OpenAI family capabilities, Anthropic Models API capabilities, and token budgets for older Claude thinking models. Unknown OpenAI IDs retain the API effort vocabulary and Model default, so new IDs are not blocked by a Holy release.
- Selections apply on the next message in an existing chat and persist to that chat. Archive defaults now use their own preference keys, with migration from the prior deep-model preference.
- Anthropic uses native Messages API tool calls and tool results. Signed thinking blocks and conversation state persist in the existing chat state JSON; no database migration or dependency was added.
- Switching models/providers replays stored conversation and evidence without forwarding incompatible response IDs or signed thinking blocks. Existing citation IDs remain available.
- In-flight requests capture their selection, and chat changes/deletion are guarded while a turn is running.

## Validation

Native Debug build and focused tests passed: **51 passed, 0 failed, 0 skipped**, from the xcresult summary. Suites: HolyArchiveResearchModelTests, HolyArchiveModeTests, HolyLoginShellEnvironmentTests. Coverage includes model-specific intelligence, native request payloads, catalog pagination/authentication, preserved signed thinking and parallel tool results, malformed/truncated responses, next-turn model changes, conversation replay, and citation continuity.

```sh
xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .dev/archive-model-picker/DerivedData \
  -resultBundlePath .dev/archive-model-picker/debug-tests.xcresult \
  -parallel-testing-enabled NO \
  -only-testing:GhosttyTests/HolyArchiveResearchModelTests \
  -only-testing:GhosttyTests/HolyArchiveModeTests \
  -only-testing:GhosttyTests/HolyLoginShellEnvironmentTests test
```

Strict SwiftLint passed on the six changed files. `git diff --cached --check` passed. Staged Gitleaks scan passed with no leaks. `scripts/build-holy-ghostty-core.sh verify` passed for the existing ReleaseFast core (Zig 0.15.2).

Receipts: `.dev/archive-model-picker/test-summary.json`, `debug-tests.xcresult`, `debug-tests.log`, `lint-final.log`, `gitleaks.log`, `core-verify.log`.

Earlier failed attempts are retained: initialization order was fixed; ReleaseLocal was found unsuitable for the repository test target because tests use DEBUG-only helpers, so the canonical Debug configuration was used; a throwing lookup was moved outside a Swift Testing macro; strict lint findings were fixed. No checks were bypassed.

The native tests executed the Debug test host. The installed production app was not restarted or replaced. Tests used controlled provider responses and temporary repositories, not live paid model requests. The pre-existing Ask layout/copy, usage-guard, and board changes were left outside the implementation commit.

## Files

- `macos/Sources/HolyGhostty/Archive/HolyArchiveResearchModels.swift`: provider catalog, capabilities, authenticated transport, Anthropic adapter.
- `macos/Sources/HolyGhostty/Archive/HolyArchiveResearch.swift`: provider routing, request settings, next-turn selection, continuation/replay.
- `macos/Sources/HolyGhostty/Archive/HolyArchiveModeStore.swift`: selection persistence and catalog state.
- `macos/Sources/HolyGhostty/Archive/HolyArchiveModeView.swift`: provider/model/intelligence controls.
- `macos/Tests/HolyGhostty/HolyArchiveResearchModelTests.swift` and `HolyArchiveModeTests.swift`: regression coverage.

## Source contracts checked

- [OpenAI reasoning](https://developers.openai.com/api/docs/guides/reasoning)
- [GPT-6.1 Sol](https://developers.openai.com/api/docs/models/gpt-6.1-sol), [GPT-6 Sol](https://developers.openai.com/api/docs/models/gpt-6-sol), [GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna), [GPT-6.1 Terra](https://developers.openai.com/api/docs/models/gpt-6.1-terra)
- [Anthropic Models API](https://platform.claude.com/docs/en/api/models/list), [effort](https://platform.claude.com/docs/en/build-with-claude/effort), [Messages API](https://platform.claude.com/docs/en/api/messages/create)

Needed before installed-app acceptance: install through the normal Holy release path, verify both provider catalogs with configured API keys, and exercise an Archive conversation and provider switch in the UI. This is outside the requested local coding delivery.

Lessons logged: 6 (new) | Decisions logged: 0 (new)
