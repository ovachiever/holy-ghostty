---
workflow: 2
manna: mn-285186
track: mn-5db142
source: Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
base_commit: f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
scope: '[FIELD CHECK][DB] Verify installed retention, recovery records, and attributable storage growth'
inputs:
- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
binding: sha256:848d39458c523e4218bfa5f5b876c1f7688e8270b30c2e553c756b18087da9e8
---

# Handoff: [FIELD CHECK][DB] Verify installed retention, recovery records, and attributable storage growth

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-285186
```

## Scope

[FIELD CHECK][DB] Verify installed retention, recovery records, and attributable storage growth

## Inputs

- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
- Earlier instructions and receipts remain in Git history; this work order supersedes their stale execution wording.

## Work order

Verify the current installed retention policy with read-only evidence: per-session event limits after bounded maintenance drains, age/floor behavior, protected recovery records, and save latency. Retain the seven daily observations, reuse valid comparable observations, and distinguish event growth from other app data, SQLite free pages, and WAL. A flat total database file is not the product contract. Coordinate receipt collection with the existing installed acceptance window; never write or compact the live database for this check.

### Current contract

Retention implementation `mn-ca1805` is delivered; this item accepts installed behavior, not a rebuild. Read the policy from the exact candidate's `HolyWorkspaceRetentionPolicy.swift`. At the reviewed baseline, events have a 30-day age policy, a 512-event per-session maximum and a 12-event retained floor; maintenance drains in bounded batches. These are existing implementation contracts, not new limits imposed by this work order. Protected recovery metadata remains on session records.

`HolyDatabaseCompactor.swift` reclaims free pages only through an explicit maintenance action. Event pruning does not imply that the SQLite file shrinks. New Archive or other application data can legitimately grow the file. Replace the old unconditional "file not growing day over day" criterion with attributed retention behavior.

### Collection and acceptance

1. Record installed source/build identity, database schema, policy values, observation time, session count, and normal workload. Treat the October installed version and counts as historical evidence, not the current baseline. Use brief read-only queries against the database the installed app actually uses; do not hold a long reader transaction that itself prevents WAL progress.
2. Retain seven daily observations of normal installed operation. Reuse existing observations when their build/policy/workload provenance supports this contract; document applicability instead of restarting a seven-day clock because the work order changed. The same calendar window may supply P7's soak receipts, but a short observation does not become a seven-day soak.
3. Record total and per-session event counts, age distribution under the retained-tail rule, eligible prune backlog and evidence of maintenance progress/retry. Evaluate the cap after bounded maintenance has had an opportunity to drain. Account for ongoing event production and session-count changes; an arbitrary fixed total count is not the bound. A stuck or growing eligible backlog fails acceptance.
4. Track database/WAL bytes, SQLite page size/count and free pages where available. Attribute growth to retained events, reclaimable pages, or other application data before diagnosing a retention regression. Unexplained retention-related growth remains a failure; legitimate unrelated growth is not one. No `VACUUM`, checkpoint, maintenance action, or manual pruning is authorized by this field check.
5. Observe an existing protected recovery row before and after normal maintenance and verify `recoveryReason` and `recoveryBootBatchID` survive unchanged. Reuse applicable executed production-path tests as supporting evidence; do not present fixtures as installed observations or create a recovery incident in the user's fleet to manufacture evidence. If the required observation is unavailable, report that gap.
6. Reuse the user-owned restore acceptance window (`mn-ffc2a4`) to collect existing save/flight-recorder timings, with a comparable baseline and workload. Explain any regression attributable to retention or lock contention. Do not run another restore solely to obtain timing data. Missing comparable evidence stays named rather than becoming a zero-regression claim.

### Verification and return

Publish timestamped read-only observations, actual policy values, comparison method and remaining gaps under `.dev/`, linked from this item. The original 48-test receipt at `59c8ef7d6` is historical implementation evidence, not proof of today's installed database. Relevant current tests include `HolyWorkspacePersistenceRetentionTests`, `HolyDatabaseCompactorTests`, and persistence write-churn/read-only contracts; inspect their receipts before repeating them.

This item has no dependency on the Connections fixes and may collect evidence in parallel. Its acceptance feeds `mn-3bb820`; P7 need not wait for retention sampling to start. No live database writes, app restart/install, tmux/SSH changes, or destructive recovery tests are authorized by this work-order refresh.

## Completion

1. Produce the scoped deliverables and verification receipts. Missing required acceptance keeps the item open or blocked.
2. Update this handoff only when continuation context changes; preserve historical evidence.
3. Seal changes with `agent-do manna handoff seal mn-285186`.
4. Commit exact owned paths with `Manna: mn-285186`. Run `agent-do manna done mn-285186` only after the scoped work and required checks are verified.
