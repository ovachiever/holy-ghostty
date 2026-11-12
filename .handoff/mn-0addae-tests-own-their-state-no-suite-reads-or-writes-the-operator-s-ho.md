---
workflow: 2
manna: mn-0addae
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'Tests own their state: no suite reads or writes the operator''s home, crash folder or live host-link markers'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:a559ad2f0b4c4ccf3dbd4120230600e2d4cbae8569c4111f62bd94bc327e2795
---

# Handoff: Tests own their state: no suite reads or writes the operator's home, crash folder or live host-link markers

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-0addae
```

## Scope

Tests own their state: no suite reads or writes the operator's home, crash folder or live host-link markers

## Inputs

- agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation

## Work order

Found 2026-11-12: three test_journal.py tests failed because the real ~/.holy-host-link held cleanup-blocked-<boot> (dated 2026-11-11 10:13, unresolved child pid 22002), and app-hosted crashes wrote reports into the operator's ~/.local/state/ghostty/crash. The journal fixture now uses a private HOME; audit the remaining HostLink Python suites and the app-hosted fixtures for the same reach and give each a private root. Separately decide what the operator should do about the real marker, which by holy_host_agent.py blocks host-link mutations on this machine until reboot. Verification: the full Python and app suites pass with a planted cleanup-blocked marker in the real directory, and leave no new file under the operator's home.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-0addae`.
4. Commit with `Manna: mn-0addae` and run `agent-do manna done mn-0addae` only after the work is verified.
