# Holy Host Link implementation work orders

Created 2026-10-19 at Erik's request to build the Manna parent and dependent phase items. This is a navigation index, not a second workflow ledger. Current status, ownership, dependencies, and canonical handoff paths come from `agent-do manna state --json` and `agent-do manna show <id>`.

Parent track: **`mn-c9746b`**, Holy Host Link implementation and installed acceptance.

Design: [Holy Host Link engineering specification](HOLY-HOST-LINK-DESIGN-2026-10-19.md), R2 normative sections 9-18, committed at `e04fee411ba48e9764b04a3fb5083dd75492c149`. Specification SHA-256: `36529447847a7970d430e95c1a3edd74ff607eb7877bc6f95e210a044d2a76a1`. Original-proposal audit and expanded-spec authorship: `mn-8bb8f7`. The supplied independent review and correction dispositions are recorded in section 18.1. Related release track: `mn-5db142`; Manna tracks do not nest, so the implementation owns a separate track.

**Authorization:** these changes update documentation and work records only. The design remains an audited candidate. Count the independent review already supplied; its focused check of the R2 changes and Erik's explicit ratification/implementation go must be recorded in `mn-cdfbf4` before P0 can start. No phase was claimed, implemented, application-tested, or accepted by this revision.

## Phase map

| Phase | Manna | Work | Direct prerequisites | Required acceptance |
|---|---|---|---|---|
| G0 | `mn-cdfbf4` | Record supplied review, focused delta check and explicit ratification | None; human decision gate | Corrected spec pin, external delta receipt, resolved blocking findings, Erik's recorded implementation go |
| P0 | `mn-fd3980` | Contracts, policy register, isolated cleanup reproduction and runtime feasibility | G0 | Executed T1/T6/T9 fixtures, justified control bounds/defaults, version/ownership/operation/codec/bootstrap/seam receipts |
| P1 | `mn-26dc3e` | Owned link and read-only remote Hosts | P0 | T2-E/T3-E, T4-T6/T10, replacement T1 and applicable T9; cheap large-inventory fixture; no write capability or per-RPC SSH opens |
| P2 | `mn-fc9773` | Remote monitoring and host journal preservation | P1 | T8/T10/T11 with two viewers and journal contention |
| P3 | `mn-72ffc6` | Sync and supervisor using complete incarnation-aware evidence | P2 | T4/T5 and applicable T7; complete and partial Sync receipts |
| P4 | `mn-4cc6d8` | Typed operations and create/attach separation | P3 | T7-T11/T16; all operations classified, lost-reply reconciliation and token isolation |
| P5 | `mn-f2e102` | Safe pane pool and attachment accounting | P4 | T13-E/T14 and independent T15 accounting across real allocation/rejection/drain boundaries; full scale remains P7 |
| P6 | `mn-21f123` | Local control cutover and superseded control-path removal | P4 | T16, relevant executed regression suites, full source ownership scan |
| P7 | `mn-5eb745` | Installed two-host certification, long stress, real scale and seven-day soak | P5, P6, `mn-b6f422`, `mn-ffc2a4` | T2-S/T3-S, T12/T13-S, T14-T18 and earlier safety receipts; justified target card, exact physical denominators and installed field receipts |

The full tests, policy authority, invariants, and safety requirements remain authoritative in the spec. Each actionable item has a separately sealed canonical handoff containing its deliverables, acceptance criteria, authority, and evidence requirements. `-E` means focused early proof and `-S` means sustained/full-scale certification; early references to a family do not import its marathon workload.

Separate current-code repair: **`mn-92f3fc`**, failed tmux inspection must never prove absence or archive live rows. It belongs to release track `mn-5db142`, has no Host Link blockers, and can be authorized independently. Filing it does not implement the fix or authorize application changes.

```mermaid
flowchart LR
    G0["G0: mn-cdfbf4"] --> P0["P0: mn-fd3980"]
    P0 --> P1["P1: mn-26dc3e"]
    P1 --> P2["P2: mn-fc9773"]
    P2 --> P3["P3: mn-72ffc6"]
    P3 --> P4["P4: mn-4cc6d8"]
    P4 --> P5["P5: mn-f2e102 / pane pool"]
    P4 --> P6["P6: mn-21f123 / control cleanup"]
    P5 --> P7["P7: mn-5eb745 / installed acceptance"]
    P6 --> P7
    F1["Inventory field check: mn-b6f422"] --> P7
    F2["Restore All field check: mn-ffc2a4"] --> P7
```

## Execution and closure rules

1. G0 is a decision item. Count the supplied independent review; require a focused external check of the corrections and Erik's explicit authorization receipt. The author's self-check is not that external receipt. The eight phase items remain blocked in Manna.
2. P0's feasibility gate and justified control-policy register precede consumer migration. If the old incident cannot be reproduced, its mechanism remains unproven. A failed required runtime or launch-status seam returns to the spec; it does not authorize a workaround. Unsupported literals cannot silently become defaults or acceptance thresholds.
3. P5 and P6 are separate branches after P4. P6 removes superseded control paths only. Pane wrappers and admission remain until P5 accepts their successor. P5's focused pool tests do not establish the 1,000-attachment requirement, which remains T13-S work at P7.
4. Existing field checks retain their original ownership, scope, and status. P7 depends on both, and still requires its own installed-build tests. Earlier inventory/Restore All evidence cannot substitute for new-link acceptance.
5. Tests use owned isolated resources. Live app-hosted runs, installs, route changes, and large-surface tests require the coordinated execution window in the spec. Never interrupt the user's SSH/tmux sessions, rewrite sshd/Tailscale policy, or use a silent legacy fallback.
6. Return receipts include the exact source/build/helper pin, host/runtime identities, commands, actual executed counts, denominators, raw bounded evidence, failures, and remaining uncertainty. Keep application compilation distinct from executed tests and fixture results distinct from installed acceptance.
7. Keep the parent open until G0 and P0-P7 are accepted. Missing tests, a short soak, reduced scale denominators, resource failures, or unaccepted field checks prevent the production-ready claim. Creating or revising this plan completes documentation/tracking work only.

## Canonical retrieval

```sh
agent-do manna show mn-c9746b
agent-do manna show mn-cdfbf4
agent-do manna state --json
```

Follow each item's current `prompt` path. Manna presentation synchronization can rename numbered handoffs, so item IDs are the durable references.

## Filing and R2 verification

- Initial filing created one parent track, one decision gate, and eight phase items through the canonical Manna CLI. R2 additionally filed standalone repair `mn-92f3fc`.
- R2 re-pinned all ten implementation records (the parent plus nine actionable items) to the corrected specification commit and digest, and re-sealed the nine canonical handoffs. The parent is a track and has no separate work-order file.
- Verified bindings, the unchanged eleven direct blocker edges, absence of dependency cycles, all eight phases' blocked state, T1-T18 family coverage and the explicit early/certification split. No implementation item was claimed or closed. The supplied independent review counts; its focused external delta check and human sign-off remain pending.
- The repo already had board-wide handoff ordering/filename/index drift and four untracked-item lint findings before filing. New default handoff filenames also await that same board-wide presentation sync. This task does not renumber unrelated work orders or repair the pre-existing board backlog; canonical IDs, dependencies, and content bindings are valid.
- The specification, board records, handoffs and this index are the intended committed changes. Application tests are not applicable to these document edits. Application code and live SSH/tmux state were not changed.

**TL;DR (12th grade):** The corrected implementation plan remains under `mn-c9746b`, with every work order pinned to R2. It requires reasons for numeric policy, keeps focused safety tests early and puts marathon/full-scale tests at P7. The current false-empty bug is separately tracked as `mn-92f3fc`. Implementation and final approval have not happened.
