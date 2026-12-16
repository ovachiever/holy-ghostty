# Antigravity CLI sessions

Holy's Antigravity runtime is `antigravity`, executable `agy`. It is distinct
from Gemini CLI and the Antigravity desktop application. New Session preserves
the chosen launch profile, execution host, environment and project directory.
Board uses the canonical board directory and the selected worker model/effort.
Executable discovery runs on that host, including `~/.local/bin/agy`; the
viewing Mac's executable path is never substituted for a remote path.

## Native invocation

- New conversation: `agy`, optionally `--model <native-id>`, `--effort
  low|medium|high|xhigh|max`, `--mode accept-edits|plan` and `--add-dir <path>`.
- Board assignment: the same native arguments plus `--prompt-interactive
  <complete sealed work order>`. The Manna ID is stamped in the roster note at
  creation. No Manna actor pin is supplied to the child.
- Exact resume: `agy --conversation <recorded UUID>`. A missing, invalid or
  duplicate recorded identity is refused. The execution host must have that
  conversation's native database. No latest-conversation or Gemini history
  fallback is used.
- Attach, including after Clear, uses the existing tmux identity and never
  invokes the launch helper, a new agent or a resume command.

Codex's `--no-daemon` policy remains mandatory for ordinary Codex launch and
does not become an Antigravity argument. Antigravity's optional explicit
permission-bypass choice is not a launch default.

## Readiness on the execution host

`Remote/HostLink/holy_host_antigravity.py` is bundled once and used by local
creation and the existing typed Host Link path. New Session and Board check
readiness before opening a worker; creation checks again in the actual pane.
Remote probes use Host Link's bounded child lifecycle and cancellation.

1. Resolve the installed agent-do checkout through `~/.agent-do/install-path`
   (or the selected `AGENT_DO_HOME`) and read `lib/launch-identity.json`.
2. Require `launch-identity/2`. Remove every inherited identity variable in
   its clear-list, including complete inherited Manna pins. Run the canonical
   `agent-do manna identity --preflight --json` in the final child environment.
   Require `launch-preflight/1`, `ready: true` and a matching compiled contract
   digest. The launcher invents no native conversation or participant identity.
3. Require `antigravity-hooks-status/1` with `ready: true` for the actual
   project, using the installed `agent-do-antigravity-hook.py` entry. Global,
   project, ancestor and plugin hook conflicts or coverage gaps block launch.
4. Require the native CLI options and its existing signed-in account route.
   The bounded `agy models` check uses no interactive input. Setup failures are
   reported without opening login or changing billing. A configured API model
   provider is refused. Native permission rules remain intact.
5. Require disabled MCP servers in global, project, ancestor and plugin
   configuration. Enabled, malformed or unreadable configuration is refused.
   No invented disable-all flag or global settings rewrite is used.
6. Apply session-only settings `{"agentMode":"","enableTerminalSandbox":false}`.
   The accepted agent-do identity contract cannot authenticate commands inside
   Antigravity's terminal sandbox. Auto mode, which re-enables that sandbox,
   is refused. The launcher explains this behavior before launch.
7. Before native exec, verify this process's tty and pane ancestry against the
   exact socket in `TMUX`. Clear the same identity variables from that verified
   server's global environment. An inherited parent pane cannot authorize this
   write. Existing worker process environments are not rewritten.

The native hook binds the signed agy process to its one conversation. It uses
the `gemini` hook-source label; Holy accepts that conversation only alongside
the typed Antigravity runtime and a native UUID. A bare Google model/source
label is insufficient. Discovery prefers actual executables over stale runtime
metadata, titles and words in a prompt. Board and Lead workers may start
subagents: since agent-do mn-77b683 the process keeps its first verified root
conversation, a subagent's hooks never replace or invalidate it, and a command
gets Manna and Coord identity only when its `ANTIGRAVITY_CONVERSATION_ID`
matches that root. Subagents therefore receive no Manna or Coord identity of
their own, and the Board brief no longer forbids them.

An unresolved Board launch retains its session link. Time without a claim is
not proof of absence. Pending persisted Host Link creation intent is matched
before another worker can open, and the existing row must reconcile first.

## Validation and remaining acceptance

The source fixtures execute through `scripts/test-holy-quiet-host.py` and
`xcodebuild test`. Their native executable, authentication and hook outputs are
owned stand-ins. The tmux exercise uses a private explicit `-S` socket and
private configuration outside live Git ancestors. It verifies final identity
clearing and Attach without relaunch; it is not signed-in native acceptance.

The implementation uses the existing Restore engine. Its local exact-resume
seam is extended. The shared engine still refuses remote Restore for every
runtime; ordinary remote create and Attach use Host Link. Shared recovery
persistence, matching and confirmed outcomes remain owned by `mn-274a50` after
the native lifecycle consumer lane `mn-e13961`. This change does not certify a
native resume merely because a shell or tmux session was created.

Read-only pin on 2026-11-24: installed `agy 1.5.16`, SHA-256
`b746bd68eb150f594e53af1e5577c8b101eaf33bd44ca10ac683af90e0630cf3`.
The accepted agent-do permission comparison covered CLI 1.5.15. Independent
source review and a separately coordinated, owned native launch/resume and
live/visual pass must cover the actual release before Manna closure. No
installed app launch, installation, screenshot or real provider session was
performed by this build lane.

References: the canonical agent-do `docs/LAUNCH-IDENTITY.md` and
`hooks/antigravity/agent-do-antigravity-register.py`, the coordinator ruling in
`.handoff/COORDINATOR-RULING-MN-9378C4-CANONICAL-AGENT-DO-2026-11-24.md`, the
[native CLI reference](https://antigravity.google/docs/cli/reference/),
[settings schema](https://antigravity.google/schemas/v1/settings.json) and
[MCP configuration](https://antigravity.google/docs/mcp/).
