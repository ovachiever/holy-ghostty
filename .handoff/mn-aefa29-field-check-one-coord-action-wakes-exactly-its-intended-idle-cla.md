---
workflow: 2
manna: mn-aefa29
track: mn-9a97cc
source: 'mn-702ea1 work order: Acceptance paragraph (installed/live gate, independent review)'
base_commit: 126f1383f2805d2fab9085a387edf70a4dea93d2
scope: 'field check: one Coord action wakes exactly its intended idle Claude worker in the background through the inbox socket, with Erik''s own interaction undisturbed'
inputs:
- 'mn-702ea1 work order: Acceptance paragraph (installed/live gate, independent review)'
binding: sha256:9c60d4fc01c8d2ab77d0328432b05c85e95183b85badd993ce944a5c4eb9aeed
---

# Handoff: field check: one Coord action wakes exactly its intended idle Claude worker in the background through the inbox socket, with Erik's own interaction undisturbed

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-aefa29
```

## Scope

field check: one Coord action wakes exactly its intended idle Claude worker in the background through the inbox socket, with Erik's own interaction undisturbed

## Inputs

- mn-702ea1 work order: Acceptance paragraph (installed/live gate, independent review)

## Work order

Live demonstration for mn-702ea1, reserved for Erik's explicitly designated test worker and installed-test authorization. This work order does not itself authorize an agent to install or launch Holy, create workers, send live notifications, or kill any tmux server or session.

Preconditions: the agent-do serving the test board includes the reviewed coord-wake/1 contract and current liveness fixes (integrated at 5229e77b91e408f7833fd646d021e4a0d427f294 or a verified successor); the installed Holy includes the reviewed correction b672b889f80b269ecc97f3c83605ee96a3b93657; and Erik designates an isolated test board and worker. Verify the actual binaries and target host. A verified Studio installation does not certify a MacBook installation. Do not use an active production worker or broaden the authorized recipient scope.

Procedure after authorization:
1. Use one isolated Claude worker in a Holy-managed tmux pane, bind it to the test item and let it become ready. Record its exact session incarnation and the initial drop state.
2. File one action drop addressed to that item. Observe the context panel and Coord history for reservation, dispatch-started and the transport outcome under the same request ID.
3. Treat notification submitted as evidence that the frame was written to the socket only. The runtime provides no delivery receipt. A generic UserPromptSubmit event, blue dot or prompt timestamp cannot prove this request was consumed.
4. Independently observe the intended worker consuming the fixed instruction, reading the exact drop and acknowledging it with drop ack. Record the drop ID, request ID, pinned recipient, host send record and worker acknowledgment. No other worker may receive the test notification, and Erik's draft, mouse focus, window and tab selection must remain undisturbed.
5. If delivery becomes uncertain, stop and preserve that state and its evidence. Do not resend or create a new request to manufacture a pass. A failed or held runtime message is a failed or blocked field check, not accepted delivery.

Also verify the bypass-permissions refusal within the designated test scope: Holy remains pending with recipient_bypasses_permission_prompts, sends nothing and opens no approval dialog. Record runtime inbound-message settings and any held/refused message. Do not infer runtime acceptance from socket-write success. The original prompt-hook confirmation criterion is superseded by the independent re-review at .dev/independent-board-wake-review-20261106/round2/review.md.

Acceptance requires the observed worker acknowledgment and preserved user interaction above. Capture exact installed build/CLI evidence and executed results; keep unexercised local/remote cases explicit. No tmux server cleanup is part of this check.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-aefa29`.
4. Commit with `Manna: mn-aefa29` and run `agent-do manna done mn-aefa29` only after the work is verified.
