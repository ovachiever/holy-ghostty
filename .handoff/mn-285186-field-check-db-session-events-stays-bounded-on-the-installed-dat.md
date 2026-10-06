---
workflow: 2
manna: mn-285186
track: mn-5db142
source: orchestrator 2026-10-06; mn-ca1805 sealed report 2026-09-29
base_commit: 3b7541c5f78b593f7cf3a4b9a84eaefcbfcaddc9
scope: '[FIELD CHECK][DB] session_events stays bounded on the installed database under the retention build (mn-ca1805 acceptance)'
inputs:
- orchestrator 2026-10-06; mn-ca1805 sealed report 2026-09-29
binding: sha256:80abb9b7b1d5958783b8e7fb3a02c19ae2f920a51921d32a878a0ad67d86e3b0
---

# Handoff: [FIELD CHECK][DB] session_events stays bounded on the installed database under the retention build (mn-ca1805 acceptance)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-285186
```

## Scope

[FIELD CHECK][DB] session_events stays bounded on the installed database under the retention build (mn-ca1805 acceptance)

## Inputs

- orchestrator 2026-10-06; mn-ca1805 sealed report 2026-09-29

## Work order

mn-ca1805 closed 2026-10-05 on its executed suites (HolyDatabaseCompactorTests, HolyWorkspacePersistenceRetentionTests, HolyWorkspacePersistenceWriteChurnTests, HolyRestoreIntegrationTests, HolyDatabaseReadOnlyTests: 48 executed, 48 passed, clean worktree at 59c8ef7d6, 2026-09-29). Its last acceptance line, a production-shaped soak with a flat growth curve on the installed database, can only come from the live app. The build carrying 11b6cdba1 was installed 2026-10-05 16:55 and the Studio GUI has run it since 2026-10-06 07:51 local. Baseline, read-only, 2026-10-06 17:15Z: session_events 34,688 rows (126,497 on 2026-08-07 before retention), oldest row 2026-08-09T03:51Z, file holy-ghostty.sqlite3 1,635,856,384 bytes, WAL 4,148,872 bytes, sessions 283. Measure with the GUI running, read-only: sqlite3 "file:$HOME/Library/Application Support/org.holyghostty.app/HolyGhostty/holy-ghostty.sqlite3?mode=ro" 'select count(*) from session_events' and stat -f %z on the file. Done when: seven daily samples show the row count holding within the retention bound the implementation declares (read the bound from HolyWorkspaceRetentionPolicy.swift, never from this text) and the file not growing day over day; a crash-restore archive row keeps recoveryReason and recoveryBootBatchID after a prune (query, do not infer); and save latency during a restore is not worse than before (measure from the flight-recorder log). Any failed check is a new item. Never write to the live database.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-285186`.
4. Commit with `Manna: mn-285186` and run `agent-do manna done mn-285186` only after the work is verified.
