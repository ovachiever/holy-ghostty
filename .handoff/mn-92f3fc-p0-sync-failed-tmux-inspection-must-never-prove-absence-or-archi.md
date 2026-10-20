---
workflow: 2
manna: mn-92f3fc
track: mn-5db142
source: User-supplied Host Link independent review and source audit, 2026-10-19; source 52eabfde5; filing only
base_commit: 52eabfde5a0644fd378234c3be2cfb9af123c81f
scope: '[P0][SYNC] Failed tmux inspection must never prove absence or archive live rows'
inputs:
- User-supplied Host Link independent review and source audit, 2026-10-19; source 52eabfde5; filing only
binding: sha256:8544b5f7e38f57b9639b21769e24c8f764493a69b610e18fb58ec66e01d3211b
---

# Handoff: [P0][SYNC] Failed tmux inspection must never prove absence or archive live rows

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-92f3fc
```

## Scope

[P0][SYNC] Failed tmux inspection must never prove absence or archive live rows

## Inputs

- User-supplied Host Link independent review and source audit, 2026-10-19; source 52eabfde5; filing only

## Work order

### Authority and scope

Standalone correction of the current observation/absence boundary, outside the Host Link implementation track. Filing records the defect; implementation has not started and needs a separate go. It does not wait for Host Link G0 or P0-P7. No app install, live session interruption, network/sshd change, or architecture rewrite is authorized by this filing.

### Source evidence

At source commit 52eabfde5, HolyRemoteTmuxDiscoveryService.identityDiscoveryScript (lines 1087-1095) converts failed tmux list-sessions results containing connection refused, no server running, or no such file or directory into exit 0 with no rows. The rich discovery script repeats this conversion around lines 981-989. HolyWorkspaceStore.converge treats returned discovery as successful coverage (lines 956-985); HolyConvergePlanner.plan archives missing rows in that coverage (lines 66-80), and applyConvergeActions executes the archive (lines 1238-1241). HolyTmuxLifecycleService.absenceCasePatterns (lines 515-519) similarly treats broad connection failures as absence. These are source-confirmed paths, not a reproduced installed-app incident. Recheck the symbols and current source pin before editing.

### Required invariant

Failure to observe a host/socket is unknown, never positive evidence that its sessions are absent. Only independently established current absence of the intended target/namespace may authorize archiving, forgetting, or reporting a successful lifecycle result. Never make one failed socket authoritative for another.

### Deliverables

1. Trace and repair the current production discovery, coverage, convergence, and lifecycle absence classifications. Preserve structured failure and scope through their actual interfaces; retain last-known rows and show the failed component/reason.
2. Prevent connection refusal, missing/inaccessible socket, authentication/transport failure, cancellation, timeout, malformed output, or interrupted collection from marking the affected namespace successfully inspected or authorizing archive/forget/absence. Other genuinely inspected namespaces may remain usable if their coverage is represented safely.
3. Preserve legitimate exact-target absence handling using verified evidence. Do not fix this by disabling all archiving or treating every genuinely empty result as an error. Keep session identities and existing metadata/journals intact.
4. Add focused regressions from production script/result classification through coverage and the actual convergence decision. Include an initially populated roster, one healthy and one failed socket, and a connection-refused response. Cover lifecycle probe/kill failure classification as well. Use isolated owned fixtures; no fault injection against the user's Studio sessions.
5. Return the smallest source change that enforces this invariant. No persistent-link migration, new runtime, schema change, arbitrary retry, manual database repair, or silent alternate transport belongs in this item.

### Acceptance

- A failed inspection leaves affected rows and metadata intact, reports unknown/unavailable with the real reason, and produces zero archive/forget/destructive decisions. It cannot update a success/completeness stamp as if the namespace was inspected.
- Healthy scoped evidence remains correct. Proven absence still follows the intended cleanup path, and a same-name replacement or different socket is never treated as the missing target.
- Focused discovery, convergence and lifecycle regressions execute and pass through production code. Record exact commands, source/build pin, actual test counts, failure fixtures and observed outcomes; build-for-testing alone is not a pass. Installed acceptance, if required, uses a coordinated window and preserves live sessions.
- Commit only owned changes with this item's Manna trailer; update and seal this handoff. No push or PR. Do not mark done from this source audit or work-order filing.

### Relationship to Host Link

The implementation plan is mn-c9746b. Its P3 item mn-72ffc6 must preserve this invariant during the future migration, but this repair is not dependent on the redesign. Carry the resulting regression into T5/T17 when that migration is eventually authorized.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-92f3fc`.
4. Commit with `Manna: mn-92f3fc` and run `agent-do manna done mn-92f3fc` only after the work is verified.
