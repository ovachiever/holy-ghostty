# Holy Claude Account Slots: four logins, one browser authorization each

Plan of record for the program Erik ratified on 2026-10-27. Board items cite this file by path and SHA-256; the board in `.manna/` stays canonical for status.

## 1. Rulings (Erik, 2026-10-27)

1. Build design B: every Anthropic account stays signed in at once, each in its own Claude Code config folder ("slot"). Rejected: cascading one login across sessions (every switch costs a browser click on the Studio) and copying a login between slots (two renewal chains for one account drift apart and one dies).
2. New sessions go to the least-used slot.
3. When a slot nears its cap, Holy moves that slot's idle sessions to another slot automatically, browser-free, gated on idle-with-nothing-running.

Goal stated by Erik: four browser authorizations total, one per account, then none. No `/login` per switch, none per session. He often works from the MacBook, so a browser popup on the Studio is unreachable.

## 2. Facts the design rests on

Each fact names where it was read. Nothing below is remembered or inferred.

- Anthropic documents multi-account use: "To stay signed in to multiple accounts at once, such as work and personal accounts, give each account its own configuration directory." (code.claude.com/docs/en/authentication, read 2026-09-29 by a docs agent.)
- Claude Code 2.1.284 (build 2026-09-28, the binary at `/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe`) names the keychain item `Claude Code-credentials` for the default folder and `Claude Code-credentials-<h>` otherwise, where `<h>` is the first 8 hex digits of SHA-256 of the NFC-normalized folder path. Read from the binary's secure-storage module. Confirmed on the Studio: the item `Claude Code-113fef05` (older naming, no `-credentials`) matches SHA-256 of `/Users/erik/.claude-1m`.
- The keychain read is cached 30 s per process; the API client builder runs a credentials change check before each request. When `<folder>/.credentials.json` exists, that check compares the file's mtime instead of re-reading the keychain. `~/.claude/.credentials.json` exists on the Studio (509 bytes, 2026-08-14). Not part of this design, recorded because it is the likeliest reason a `/login` elsewhere never reached running sessions.
- `/login` completes with `preserveInProcessTokens: true` and does not revoke the previous account; `/logout` and `claude auth logout` revoke. Read from the binary.
- The login flow prints "If the browser didn't open, visit: <url>" and "Paste code here if prompted >" and accepts a pasted code. Read from the binary. This is how slots 2-4 get signed in from the MacBook.
- `claude auth status --json` reports the signed-in account; `claude auth login` signs the folder named by `CLAUDE_CONFIG_DIR` in. From `claude auth --help` on the Studio.
- Every session writes its account identity (`oauthAccount`) into its own folder's `.claude.json` at startup. Read from the binary. So slots cannot share a folder; the undocumented `CLAUDE_SECURESTORAGE_CONFIG_DIR` split is rejected.
- `CLAUDE_CODE_OAUTH_TOKEN` tokens from `claude setup-token` "can only make model requests" (no Remote Control, no claude.ai connectors), per the same docs page. Rejected as the primary path.
- `~/.claude/settings.json` has no `apiKeyHelper`, so a slot folder linking that file inherits no API-key auth that would outrank the subscription login.
- `~/.claude-1m` is an API-key folder from before 1M context was available to subscriptions. It is out of scope and must not be touched.
- Holy today (survey 2026-09-29, anchors re-verified 2026-10-27): launches `claude` inside `sh -lc` with no config-folder choice (`macos/Sources/HolyGhostty/Tmux/HolyTmuxCommandBuilder.swift`, `bootstrapCommand`); the usage probe reads one keychain item and one `~/.claude.json` (`Claude/HolyClaudeUsageBridge.swift`, `KEYCHAIN_SERVICE`, `read_account`); the guard hook identifies its session by `session_id` only; the archive scans every `~/.claude-*/projects` (`Archive/HolyArchiveProviders.swift`, `allSessionDirectories`); restore builds `claude --resume <id>` (`Restore/HolyRestoreCommandBuilder.swift`, `resumeArguments`); the database schema is at version 13 (`Database/HolyDatabaseMigrator.swift`).
- Open zpc position pos-2d30fb records the cascade claim and its falsifier. It no longer gates this program.

## 3. The slot model

**Slots.** Slot 1 is `~/.claude`, the existing login. Slots 2-4 are `~/.claude-2`, `~/.claude-3`, `~/.claude-4`. One account per slot, one slot per account, never the same account in two slots. Plain `claude` in a terminal keeps using slot 1.

**Folder contract for slots 2-4.** Symlinks back to `~/.claude` for everything shared: `settings.json`, `CLAUDE.md`, `commands`, `hooks`, `skills`, `plugins`, `projects` (so every slot sees every transcript and `--resume` works from any slot), plus every other shared entry the slot lane finds in `~/.claude` that is not per-login state. Own files: `.claude.json` seeded from `~/.claude.json` with `oauthAccount` removed and everything else kept (user-level MCP servers, per-project trust, onboarding flags), `history.jsonl`, `sessions`, `todos`, `plans`, `file-history`, `debug`, caches. Never copied: `.credentials.json`, `.api-key`, anything under `~/.claude-1m`.

**Registry.** The slot script writes `~/Library/Application Support/Holy Ghostty/claude-accounts/slots.json`: a list of `{index, path, created_at}`. The usage probe writes the live view `usage/slots.json`: per slot `{index, path, keychain_service, signed_in, email, account_uuid, organization, token_expires_at, refresh_token_expires_at, buckets, level, checked_at}`. Holy and the hooks read these two files and nothing else to know what slots exist and how they are doing.

**Keychain service per slot.** Slot 1: `Claude Code-credentials`. Others: `Claude Code-credentials-<h>` with `<h>` as in section 2; if absent, try the older `Claude Code-<h>`.

**Session identity.** A session's slot is the folder Holy launched it with. Hooks and the status-line helper derive it from the `transcript_path` they receive (its prefix is the slot folder as Claude Code spells it) and fall back to `CLAUDE_CONFIG_DIR` in their environment. The launch lane verifies both sources on a live session before anything depends on them.

**Routing (least used).** Among slots that are signed in and not at the critical tier: lowest `weekly_all` percent wins; ties go to lower `session` (5h) percent, then lower slot index. Tiers reuse `holy.claudeUsage.warnPercent / restrainPercent / criticalPercent` as they stand (75/90/95, Erik's ruling 2026-09-02). No new thresholds.

**Moving.** Trigger: a slot reaches the restrain tier. Candidates: Claude sessions on that slot whose lifecycle is `finished` or `idle` (hook envelope), never `working` or `needs-user`, and not pinned. Action: the pane is respawned running `claude --resume <id>` under the router's pick; the move is recorded as a `session_relaunched` event with the reason and both slots. Cost accepted by Erik: the moved conversation is re-read once on the new slot (cold prompt cache), and anything the old process was running outside the transcript ends.

## 4. Lanes

Each lane is one board item with disjoint owned paths. Dependencies are board blockers, not prose.

| # | Item | Owned paths | Blocked by |
|---|------|-------------|------------|
| L1 | Slot folders: create, seed, inspect | `scripts/holy-claude-account-slot.sh`, `scripts/test-holy-claude-account-slot.sh`, `docs/` entry | none (keystone) |
| L2 | field check: sign slots 2-4 in from the MacBook, prove isolation | none (Erik) | L1 |
| L3 | Probe, guard and meter read every slot | `Claude/HolyClaudeUsageBridge.swift`, `Claude/HolyClaudeUsage.swift`, `Claude/HolyClaudeUsageMonitor.swift`, `Workspace/HolyClaudeUsageMeterView.swift`, their tests | L1 |
| L4 | Sessions carry a slot: launch spec, bootstrap, schema v14, restore, board workers, roster badge | `Domain/HolyModels.swift`, `Tmux/HolyTmuxCommandBuilder.swift`, `Database/HolyDatabaseMigrator.swift`, `Restore/*`, `Board/HolyMannaBoardWorker.swift`, `Workspace/HolySessionRosterView.swift`, `Workspace/HolyNewSessionSheet.swift`, their tests | L1 |
| L5 | Router: least-used slot for every new session | new `Claude/HolyClaudeAccountRouter.swift`, `Workspace/HolyWorkspaceStore+ClaudeUsage.swift`, the create path in `Workspace/HolyWorkspaceStore.swift`, tests | L3, L4 |
| L6 | Mover: idle sessions leave a tired slot | new `Claude/HolyClaudeAccountMover.swift`, `Events/HolySessionEvent.swift`, tests | L5 |
| L7 | Archive: one entry per shared transcript, resume under the recorded slot | `Archive/HolyArchiveProviders.swift`, `Archive/HolyArchiveFederation.swift` resume spec | L1, and the archive work `codex-01a17ee803957282` holds on 2026-10-27 |
| L8 | field check: a week with no browser prompt | none (Erik) | L5, L6 |

Every Swift lane ends with `scripts/install-holy-ghostty.sh` and `open /Applications/Holy\ Ghostty.app` (by path), per the standing rule; a commit Erik cannot see in the installed app is not done.

## 5. Quantities

No new bounding literals. The 8-hex-digit hash length and the 30 s keychain cache are Claude Code's, cited in section 2. Tiers and poll interval are the existing `holy.claudeUsage.*` defaults. Router tiebreaks are ordinal. If a lane needs a number not listed here, it names the authority in its handoff or stops.

## 6. Non-goals

No automation of the browser authorization. No copying or moving of tokens between slots. No `CLAUDE_SECURESTORAGE_CONFIG_DIR`, no `setup-token`, no `apiKeyHelper`. No writes to any keychain item or to any slot's `.claude.json` after seeding. No change to `~/.claude-1m`. No push.

## 7. Risks and what settles them

- A symlinked `settings.json` rewritten as a plain file by Claude Code: watched in L2 (the link must survive a signed-in session), settled by inspection.
- Claude Code writing `<slot>/.credentials.json` when the keychain is locked (SSH with a locked login keychain): L3 reports a slot whose login lives in the file; L1 documents that the file is per slot and never copied.
- A slot nobody uses expiring: L3 shows `refresh_token_expires_at` per slot and the meter flags a slot inside its lead window; routing keeps all four warm.
- The sibling-login watcher in Claude Code adopting another slot's login: it only acts on a session showing "Not logged in" (read from the binary); L2 confirms a signed-in slot never flips.
- Background work killed by a move: the mover's lifecycle gate and the pin are the mitigation; L8 reports any session that lost work.
- The Host Link and archive programs touch `Restore/*` and `Archive/*` concurrently: L4 and L7 claim through coord and never edit a path under a live foreign claim.
