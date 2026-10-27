---
workflow: 2
manna: mn-e98cb8
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L3][PROBE] Probe, guard and meter read every slot'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:0af4b25aaff6fc8485550a01102358b2fd389455965eaa133dec441e31b091eb
---

# Handoff: [ACCOUNTS][L3][PROBE] Probe, guard and meter read every slot

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-e98cb8
```

## Scope

[ACCOUNTS][L3][PROBE] Probe, guard and meter read every slot

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Owned paths

`macos/Sources/HolyGhostty/Claude/HolyClaudeUsageBridge.swift` (the embedded probe and guard), `Claude/HolyClaudeUsage.swift`, `Claude/HolyClaudeUsageMonitor.swift`, `Claude/HolyClaudeModelBridge.swift` (the status-line helper only; added to the plan's L3 list here because the per-session slot receipt lives there), `Workspace/HolyClaudeUsageMeterView.swift`, and their tests under `macos/Tests/HolyGhostty/`.

### Deliverables

1. Probe: read `claude-accounts/slots.json`; when it is absent behave exactly as today (slot 1 only). For each slot derive the keychain service per plan section 3, read the blob with `security find-generic-password`, poll `/api/oauth/usage`, take identity from `<slot>/.claude.json` `oauthAccount`, and write `usage/slots.json` per the plan's live-view contract, including `refresh_token_expires_at` from the blob's `refreshTokenExpiresAt` converted the way `expiresAt` already is. Keep `latest.json`, `history.jsonl` and `accounts/<email>.json` as they are for slot 1 so nothing downstream breaks; add the slot index to history rows.
2. Guard hook: resolve its own slot from the hook input's `transcript_path` prefix matched against the registry paths as Claude Code spells them (not real paths), falling back to `CLAUDE_CONFIG_DIR` in the environment; use that slot's buckets as the machine-wide numbers; wrap-up requests carry slot index and e-mail and match on them.
3. Status-line helper: derive the slot the same way and store it as `slot` in `usage/sessions/<id>.json`.
4. Meter: one row per slot with e-mail, 5h / weekly / Fable percentages, tier, reset times, sign-in state, and refresh-token expiry; the current session's slot highlighted; a slot inside the lead window flagged; the sentence "Run /login in any Claude session to switch; the meter follows the keychain" replaced with slot-aware text.
5. Tests: service-name derivation with `/Users/erik/.claude-1m` to `113fef05` as a fixture; a two-slot registry fixture for probe, guard and helper; the no-registry path unchanged.

### Acceptance

1. With a registry naming slots 1 and 2 (slot 2 may be signed out until L2), `usage/slots.json` lists both with correct service names and sign-in state, and the meter shows both rows.
2. After L2, a session under slot 2 gets slot 2's numbers from the guard and records `slot` 2 in its session file.
3. With no registry file, every existing usage test passes unchanged.

### Verification and return

Focused tests, then `scripts/install-holy-ghostty.sh` and `open /Applications/Holy\ Ghostty.app`; Erik reviews the installed meter. Receipts in `.dev/`. Seal, commit with `Manna: mn-e98cb8`, `done`.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-e98cb8`.
4. Commit with `Manna: mn-e98cb8` and run `agent-do manna done mn-e98cb8` only after the work is verified.
