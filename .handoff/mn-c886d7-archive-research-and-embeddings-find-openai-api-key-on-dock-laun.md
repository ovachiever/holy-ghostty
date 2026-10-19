---
workflow: 2
manna: mn-c886d7
track: mn-eb7a80
source: null
base_commit: c05087dbc7cb6449c25fce114fc0572b54dc4119
scope: Archive research and embeddings find OPENAI_API_KEY on Dock launches
inputs: []
binding: sha256:9b1a8eb7b11351c5b36cea7109b466497e46f8eb3c36b7d482b81635eb74887d
---

# Handoff: Archive research and embeddings find OPENAI_API_KEY on Dock launches

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-c886d7
```

## Scope

Archive research and embeddings find OPENAI_API_KEY on Dock launches

## Inputs

- None declared.

## Work order

Holy reads OPENAI_API_KEY only from its own process environment. A Dock or Spotlight launch carries launchd's 14 variables and none of the user's shell exports, so archive research fails with 'OPENAI_API_KEY is not set' and OpenAI embeddings silently go unavailable; an 'open' from a shell passes that shell's whole environment, which is why the post-install launch worked (measured 2026-10-19). Fix: a once-per-launch login-shell export capture (/bin/zsh -lc, same bound as the inbox PATH probe) overlaid only where the process lacks a value; research, the board digest and the embedding providers resolve keys through it; the missing-key error names where Holy looked. Verify: unit tests for parse/overlay/lookup; install; launch with a sparse environment and confirm the research chat starts.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-c886d7`.
4. Commit with `Manna: mn-c886d7` and run `agent-do manna done mn-c886d7` only after the work is verified.

## Receipts (2026-10-19)

- Diagnosis: the running Holy (pid 49501, Dock launch) carried 14 environment variables and no OPENAI_API_KEY; `launchctl getenv OPENAI_API_KEY` was unset; a throwaway app launched with `open` from a shell received all 90 of that shell's variables, key included.
- Tests: `xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests -only-testing:GhosttyTests/HolyLoginShellEnvironmentTests -only-testing:GhosttyTests/HolyArchiveModeTests -only-testing:GhosttyTests/HolyArchivePresentationTests -derivedDataPath .dev/DerivedData-mn-c886d7` → 49 tests in 3 suites passed, 9 of them new.
- Install: `scripts/install-holy-ghostty.sh` → BUILD SUCCEEDED, ReleaseFast core verified, signed, installed 10:42:17.
- Sparse launch: `env -i HOME USER LOGNAME SHELL PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR SSH_AUTH_SOCK open "/Applications/Holy Ghostty.app"` → pid 88528 with 14 variables and OPENAI_API_KEY absent from the process; the app log line `[org.holyghostty.app:HolyLoginShellEnvironment] login shell exported 31 variables` landed at 10:43:01.592, the launch second.
- A sparse `/bin/zsh -lc 'command env -0'` exports 25 names including OPENAI_API_KEY.
- Not done here: the research click itself is field check mn-c44326.
