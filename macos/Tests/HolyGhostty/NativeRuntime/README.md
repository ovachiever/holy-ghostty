# Native runtime proof seam

Owned by `mn-523f53`. This directory does not implement managed hiring or an
alternative terminal UI. Signed-in proofs require explicit operator scope and
run separately from unit tests. The canonical handoff and `.dev/mn-523f53/`
receipts distinguish executed native behavior from synthetic regression tests.

## Deterministic checks

```sh
python3 -B -m unittest discover -s macos/Tests/HolyGhostty/NativeRuntime -p 'test_*.py' -v
python3 scripts/test-holy-quiet-host.py --output .dev/mn-523f53/quiet-02 --derived-data .dev/mn-523f53/DerivedData -- -testPlan HolyQuiet -only-testing:GhosttyTests/HolyNativeRuntimeProbeTests
```

The Swift regression test executes 26 Python tests. It never reads credentials or starts a
model turn. Use a fresh output directory for each quiet-host run; preserve
failed receipts. `xcodebuild test` must actually execute, not just compile.

## Explicit signed-in probes

```sh
python3 -B macos/Tests/HolyGhostty/NativeRuntime/codex_signed_proof.py --output .dev/mn-523f53/codex-signed-proof-02.json
python3 -B macos/Tests/HolyGhostty/NativeRuntime/claude_signed_proof.py --output .dev/mn-523f53/claude-signed-proof-02.json
```

Outputs refuse overwrite. `--binary` and `--source-home` override local discovery;
Codex also accepts `--agent-do`. Auth staging is limited to subscription fields
in disposable homes. Claude uses its authoritative macOS Keychain entry, checks
expiration, and stages a mode-0600 copy. Credentials and all temporary state are
removed on exit. Never copy complete provider homes or launch these against a
live repository, board, tmux pane, or installed Holy app.

Codex pins `gpt-6-astra` high. It creates two internal context threads and starts
at most two turns in each: question/callback and correction in one; interrupted
callback and continuation in the other. The callback executes `agent-do manna
state --json` against an initialized disposable board. A separate native remote
TUI and an observer client disconnect before later callbacks. MCP status is read
per thread before and after reconnect. A newly allocated empty thread cannot be
resumed in 0.157.1 before a turn creates its rollout. This proof therefore does
not establish a hired worker's terminal-before-assignment contract.

Claude pins `claude-opus-5-5` high. Its ordinary interactive TUI receives one
initial prompt, reports native Stop, receives one correction through its exact
PID-owned native inbox using production `notify_frame`, reports Stop again, and
reopens the same session without a third turn. Native hooks bind the exact
session and socket. It has empty settings sources, empty explicit MCP config
with strict mode, a fresh plugin directory, and no exposed model tools. This
does not exercise native permission/question dialogs or arbitrary human input.

## Always-Terminal Reload interface

Hired Antigravity uses ordinary live
`agy`, never ACP or focus-driven attach/detach. `always_terminal_reload.py` is a
fixture-only state machine, not a new production journal. Its test journal
represents the existing controller's queued/dispatching/completed contract:

1. Serialize lifecycle, focus, draft and dispatch events under the terminal
   owner's lock. Bind native conversation ID to the exact owned live process.
2. Hold while working, focused, draft-present, or any evidence is unknown.
3. Persist dispatch uncertainty before signaling only the owned idle child.
   Reap it, then run the pinned base command with `--conversation ID -i TEXT`
   using the same PTY wrapper. No controller keystrokes or rival writer.
4. Require a new native binding and fully-idle completion before acknowledgment.
   A recovered dispatching record remains unknown, never automatically retried.

The synthetic tests use real disposable child processes to verify these gates,
same-PTY replacement, stale-generation refusal, sibling survival, and replay
behavior. The explicit `antigravity_signed_proof.py` now executes two ordinary
interactive turns at `gemini-4-neon` low, including a native denied command,
question/reply, fully-idle Stop, simulated focus/draft holds and exact-conversation
reload. Receipt `antigravity-signed-proof-02.json` includes the native transcript.
The earlier sign-in failures remain preserved. The approved isolation fix links
only `Library/Keychains` into the temporary HOME and unlinks it first on cleanup;
zero `.gemini` files are copied. Native models/MCP/plugin readiness is recorded.
A fresh fixture explicitly initializes its own onboarding booleans; otherwise
the model can finish a turn behind the first-run theme picker, which is not
proof of accessible terminal history.

## Evidence and review boundary

`managed_conversation_acceptance: false` means these explicit fixtures do not
install a production hiring controller or grant independent acceptance. The
canonical handoff records the actual native outcomes, including failed attempts.
Synthetic focus/draft/crash cases stay labeled as simulations. Terminal access
is exercised by a real private tmux client; no controller types into that client.
Installed visual behavior and an operator's physical typing are not exercised.

## Private roster and return-journey fixture

`native_return_journey.py` is an explicit, bounded fixture driver. It creates
three real native workers in separately owned `tmux -S` servers, three real
Git/Manna/Coord stores and one native Codex lead context. It permits at most two
assignment turns per worker and two review turns in the lead. The lead's native
tools read canonical Manna reports and create actual Coord corrections. Workers
execute the real `manna submit` path, revise the fixture counter and resubmit.
The fixture controller owns monitoring and durable Coord wake reservations;
workers receive ordinary assignments, never watcher prompts.

Before any assignment, `HolyNativeRosterBindingTests` saves and reopens all
three live bindings through production Holy SQLite persistence. This test only
runs when the explicit driver supplies `HOLY_NATIVE_ROSTER_MANIFEST`; ordinary
unit discovery never reads credentials. The driver checks the returned durable
roster acknowledgment, rejects an unbound assignment, and reconnects a native
tmux viewer to the same pane. Private wrapper commands never type into stdin;
they only start, inspect, signal and reap their own child. Exact socket inode
checks prevent cleanup from unlinking a replacement socket.

Codex's remote TUI creates a thread before its first model turn. The controller
admits that binding, starts the first turn, waits for native rollout metadata,
and rejoins the exact running thread to receive approvals. Resuming an empty
thread before its first turn fails in 0.157.1. Native command approvals include
an executable shell wrapper; only the exact fixture command is accepted.
Codex's sandbox explicitly grants the disposable `.git/agent-do` directory
because Coord's production lock lives there. No live Git directory is writable.
Claude publishes
SessionStart before its first turn. Antigravity creates its initial conversation
through an explicit initialization prompt stopped by its documented
PreInvocation `terminationBehavior: terminate`, before a model call. The native
SessionStart and fully-idle Stop then bind that terminal. This initialization is
not a user assignment; its transcript contains only the initialization record.
The first assignment uses the same idle-only reload contract as corrections.

Example (fresh output paths required):

```sh
python3 -B macos/Tests/HolyGhostty/NativeRuntime/native_return_journey.py \
  --output .dev/mn-523f53/native-return-journey-NN.json \
  --quiet-output .dev/mn-523f53/quiet-NN
```

The driver invokes the canonical quiet-host wrapper and actual `xcodebuild test`
for the two focused suites. A compile error or quiet-host failure blocks every
assignment. Preserve failed output directories. The fixture-only admission and
transport gates describe the future adapter contract; this work does not wire
managed hiring into production Holy or extend its Claude-only inbox policy.
The canonical handoff and final receipts, not this interface description, state
which full native journeys actually passed independent review.

Native permission hooks deny every tool command except the two exact fixture
submission commands. Claude uses `permissionDecision: allow`; Antigravity uses
its native `decision: auto_approve` (plain `allow` does not approve the later
terminal permission check). Both first attempt a deliberately denied command.
Actual Coord actors are captured from native tool execution and must stay the
same across correction; the driver never assumes its initial setup identity is
the worker's native identity. The worker itself acknowledges the correction.

Adoption limits: owned Codex app-server/TUI sessions are supported by this seam;
converting an arbitrary existing standalone Codex terminal is not proven. Claude
requires the exact live PID-owned inbox and session. Antigravity requires an
owned wrapper and child, exact native conversation binding, and verified idle,
unfocused, draft-free state. Unknown ownership or lifecycle must hold admission.
The proof does not extend production `HolyCoordWakePolicy` beyond its current
Claude inbox transport. Dependent adapters must carry the existing Coord
reservation/dispatch/replay contract and these gates into production tests.
