# Holy Host Link implementation work orders

Created 2026-10-19 at Erik's request to build the Manna parent and dependent phase items. This is a navigation index, not a second workflow ledger. Current status, ownership, dependencies, and canonical handoff paths come from `agent-do manna state --json` and `agent-do manna show <id>`.

Parent track: **`mn-c9746b`**, Holy Host Link implementation and installed acceptance.

Design: [Holy Host Link engineering specification](HOLY-HOST-LINK-DESIGN-2026-10-19.md), normative sections 9-18, committed at `b053427da`. Completed design audit: `mn-8bb8f7`. Related release track: `mn-5db142`; Manna tracks do not nest, so the implementation owns a separate track.

**Authorization:** this request creates work records only. The design remains an audited candidate. Independent review and Erik's explicit ratification and implementation go must be recorded in `mn-cdfbf4` before P0 can start. No phase was claimed, implemented, tested, or accepted by creating these items.

## Phase map

| Phase | Manna | Work | Direct prerequisites | Required acceptance |
|---|---|---|---|---|
| G0 | `mn-cdfbf4` | Independent design review and explicit ratification | None; human decision gate | Reviewed spec pin, resolved blocking findings, Erik's recorded implementation go |
| P0 | `mn-fd3980` | Contracts, isolated cleanup reproduction, runtime and pane-status feasibility | G0 | Executable T1/T6/T9 fixtures; version, ownership, operation inventory and codec/bootstrap/seam receipts |
| P1 | `mn-26dc3e` | Owned link and read-only remote Hosts | P0 | T2-T6/T10, replacement T1 and applicable T9; no write capability or per-RPC SSH opens |
| P2 | `mn-fc9773` | Remote monitoring and host journal preservation | P1 | T8/T10/T11 with two viewers and journal contention |
| P3 | `mn-72ffc6` | Sync and supervisor using complete incarnation-aware evidence | P2 | T4/T5 and applicable T7; complete and partial Sync receipts |
| P4 | `mn-4cc6d8` | Typed operations and create/attach separation | P3 | T7-T11/T16; all operations classified, lost-reply reconciliation and token isolation |
| P5 | `mn-f2e102` | Pane pool and 1,000 real attachments | P4 | T13/T14 and independent T15 accounting on supported clients and lab MaxSessions 1/10/110 |
| P6 | `mn-21f123` | Local control cutover and superseded control-path removal | P4 | T16, relevant executed regression suites, full source ownership scan |
| P7 | `mn-5eb745` | Installed two-host certification, scale, recovery and seven-day soak | P5, P6, `mn-b6f422`, `mn-ffc2a4` | All T1-T18 accounted for on the certified build, including exact scale denominators and installed field receipts |

The full tests, numeric budgets, invariants, and safety requirements remain authoritative in the spec. Each actionable item has a separately sealed canonical handoff containing its deliverables, acceptance criteria, authority, and evidence requirements.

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

1. G0 is a decision item. Closing it requires the independent review and Erik's explicit authorization receipt, not an agent's inference from this tracking request. The eight phase items are blocked in Manna.
2. P0's feasibility gate precedes consumer migration. If the old incident cannot be reproduced, its mechanism remains unproven. A failed required runtime or launch-status seam returns to the spec; it does not authorize a workaround.
3. P5 and P6 are separate branches after P4. P6 removes superseded control paths only. Pane wrappers and admission remain until P5 accepts their successor. Control-link progress does not imply that the 1,000-attachment requirement has passed.
4. Existing field checks retain their original ownership, scope, and status. P7 depends on both, and still requires its own installed-build tests. Earlier inventory/Restore All evidence cannot substitute for new-link acceptance.
5. Tests use owned isolated resources. Live app-hosted runs, installs, route changes, and large-surface tests require the coordinated execution window in the spec. Never interrupt the user's SSH/tmux sessions, rewrite sshd/Tailscale policy, or use a silent legacy fallback.
6. Return receipts include the exact source/build/helper pin, host/runtime identities, commands, actual executed counts, denominators, raw bounded evidence, failures, and remaining uncertainty. Keep application compilation distinct from executed tests and fixture results distinct from installed acceptance.
7. Keep the parent open until G0 and P0-P7 are accepted. Missing tests, a short soak, reduced scale denominators, resource failures, or unaccepted field checks prevent the production-ready claim. Creating this plan completes the tracking task only.

## Canonical retrieval

```sh
agent-do manna show mn-c9746b
agent-do manna show mn-cdfbf4
agent-do manna state --json
```

Follow each item's current `prompt` path. Manna presentation synchronization can rename numbered handoffs, so item IDs are the durable references.

## Filing verification

- Created one parent track, one decision gate, and eight phase items through the canonical Manna CLI.
- Verified all nine work-order bindings, the eleven direct blocker edges, the absence of dependency cycles, all eight phases' blocked state, and coverage of T1-T18. No implementation items were claimed or closed.
- The repo already had board-wide handoff ordering/filename/index drift and four untracked-item lint findings before filing. New default handoff filenames also await that same board-wide presentation sync. This task does not renumber unrelated work orders or repair the pre-existing board backlog; canonical IDs, dependencies, and content bindings are valid.
- Board records, handoffs, and this index are the only intended committed changes. Application tests are not applicable to filing work orders. Application code and live SSH/tmux state were not changed.

**TL;DR (12th grade):** The implementation is now tracked under `mn-c9746b`. Review and approval come first, followed by eight phases with explicit dependencies and proof requirements. Pane scaling has its own branch, and the parent cannot count as accepted until the installed two-host build passes the full test and soak requirements.
