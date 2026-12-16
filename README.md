<div align="center">
  <img src="./docs/holy-ghostty/assets/holy-ghostty-logo.jpeg" alt="Holy Ghostty logo" width="128">
  <h1>Holy Ghostty</h1>
  <h3>The native macOS terminal operating system for cross-lab AI coding fleets.</h3>
  <p>
    <a href="#quickstart">Quickstart</a>
    ·
    <a href="#why-teams-run-holy-ghostty">Why Holy Ghostty</a>
    ·
    <a href="#five-core-capabilities">Five Core Capabilities</a>
    ·
    <a href="#multi-mac--restore">Multi-Mac &amp; Restore</a>
    ·
    <a href="#build-from-source--release-packaging">Build &amp; Packaging</a>
    ·
    <a href="#documentation">Documentation</a>
    ·
    <a href="https://erikfritsch.substack.com/p/the-terminal-became-the-holy-ghost">The Essay</a>
  </p>
  <p>
    <kbd><strong>Companion Runtime:</strong> <a href="#companion-runtime-agent-do"><strong>agent-do</strong></a> &nbsp;·&nbsp; 104 tools, Manna work boards, and kernel-verified coordination across 5 agent runtimes</kbd>
  </p>
  <img src="./docs/holy-ghostty/assets/holy-ghostty-app.jpg" alt="Holy Ghostty workspace with an AI session roster and live terminal panes" width="920">
</div>

Running 20 to 60 AI coding sessions across labs, repositories, and Macs turns attention into the bottleneck: which agent needs you, which worker belongs to which Lead, and what survives when a window closes? **Holy Ghostty** brings that fleet into one native macOS workspace. Its Metal-accelerated **Ghostty 1.4.0** terminal core pairs with launchd-isolated tmux persistence, cross-lab Lead/Worker drawers, authoritative host-owned lifecycle orbs, an embedded Manna Board and War Plan, a seven-provider searchable Library, Reboot Restore, and live provider headroom gauges.

---

## Quickstart

Download **Holy-Ghostty-1.0.0.dmg** from [GitHub Releases](https://github.com/ovachiever/holy-ghostty/releases), open the notarized, Developer ID-signed disk image, and drag **Holy Ghostty** into **Applications**. Open `/Applications/Holy Ghostty.app`.

The first-run **Welcome & Setup** wizard has four steps:

1. **How Holy works:** sessions, hosts, and the workspace.
2. **Tools, sign-in and indicators:** check tmux and runtime readiness, sign in through the provider CLIs, and enable lifecycle hooks.
3. **Library search keys (optional):** configure semantic search if you want it. Keyword search works without model credentials.
4. **Start working:** choose a host and launch your first session.

Reopen the wizard from **Help > Welcome & Setup…** at any time.

**Requirements:** macOS 15 or newer; tmux and your selected runtime on each session host. Remote hosts need SSH access and Python 3 with SQLite support. Board requires [agent-do](https://github.com/ovachiever/agent-do) on the selected host; GitHub Inbox also needs authenticated GitHub access.

To add the optional companion runtime, follow its [installation requirements](https://github.com/ovachiever/agent-do#installation--verification), then run:

```bash
git clone https://github.com/ovachiever/agent-do.git
cd agent-do
./install.sh --yes --register-hooks
```

| Shortcut | Action |
| :--- | :--- |
| **Command-B** | Toggle Manna Board. |
| **Command-W** | Toggle the War Plan overlay in the workspace. |
| **Command-L** | Toggle Library. |
| **Command-I** | Open the GitHub Inbox dock. |
| **Command-R** | Open Restore. |
| **Command-click `mn-xxxxxx`** | Open the ticket's Board card from terminal output. |
| **Command-click a session orb** | Terminate that tmux session immediately. |

---

## Why Teams Run Holy Ghostty

| What breaks with raw terminals & single-lab wrappers | What Holy Ghostty replaces it with |
| :--- | :--- |
| **Tab explosion and single-vendor lock-in:** Every lab and worker needs another window to track. | **One fleet roster:** Claude Code, Codex, Antigravity CLI, OpenCode 2.x, and shells share a workspace, with workers grouped under their Leads. |
| **Closing a window kills running agents:** The viewer owns the process lifetime. | **Detached tmux persistence:** The default local server runs in its own launchd job; closing or updating Holy leaves its sessions running. |
| **Blind status checks across dozens of panes:** You open each terminal to find the agent waiting for you. | **Host-owned lifecycle orbs:** Working, needs-you, unread, recency, and sleeping states travel with the session across attached Macs. |
| **Manual copy-paste between orchestrators and workers:** Task instructions and parentage get lost. | **Board dispatch and Lead drawers:** Claim & build delivers a sealed work order; War Plan launches ready workers in dependency waves. |
| **Losing 50 sessions on a macOS reboot:** Process recovery becomes a conversation hunt. | **Reboot Restore:** Shutdown groups retain session context and provider conversation identities for explicit recovery. |
| **Surprise quota lockouts mid-wave:** Limits become visible only when requests fail. | **Provider headroom and Claude Usage Guard:** Live gauges show account windows; percentage thresholds warn, restrain new Claude workers, and request checkpoints. |
| **Conversation transcripts scattered across Macs:** Decisions are buried in separate provider histories. | **Seven-provider Library:** Search local and remote host indexes, inspect parent and child sessions, and resume supported conversations on their source host. |

---

## Five Core Capabilities

### 1. Cross-Lab Fleet Orchestration, Lead Drawers & Detached tmux Persistence

Run **Claude Code**, **Codex**, **Antigravity CLI**, **OpenCode 2.x**, and plain shells locally or over SSH. Optional **Holy Shoggoth (experimental)** provides continuation workspaces.

- **Lead/Worker drawers:** Cross-lab and cross-repository workers retain explicit spawn parentage beneath their Lead. A new worker stays visible for **3m33s** unless you collapse its drawer; the selected worker and workers needing attention remain visible. Unmatched workers appear under **Unassigned Workers**.
- **Detach or terminate:** **Clear** detaches the roster without stopping tmux. Attach reconnects existing sessions. **Command-click an orb** terminates the selected session after its identity is verified.
- **Independent process lifetime:** The default local `tmux -L holy` server starts through the separate `org.holyghostty.tmux` launchd job. Closing, force-quitting, or updating Holy does not kill a server started through that job. Existing servers retain their original process ownership. A host reboot still ends processes; Restore recreates sessions from recorded identities.

### 2. Authoritative Host-Owned Orbs & Shared Session State

Enable **Authoritative Agent Indicators** from the app menu. Hooks publish bounded lifecycle metadata without prompt or response text for Claude Code, Codex, Antigravity CLI, and OpenCode 2.x. Codex handlers require approval through `/hooks`. OpenCode's plugin supports standalone sessions and shared-service clients, including `opencode attach`; ambiguous pane routing is refused.

| Orb state | Meaning |
| :--- | :--- |
| **Working** | A committed working event is supported by process evidence. |
| **Needs-you** | A question, permission request, or failure needs attention. |
| **Unread** | A completed reply has not been seen. |
| **Used-today** | A real user prompt occurred within 24 hours. |
| **Inactive** | No prompt occurred within 24 hours, but another activity occurred within 48 hours. |
| **Sleeping** | No activity occurred within 48 hours. |

Seen state belongs to the **tmux host**. Reading a visible session acknowledges it across attached Macs; clicking a session in a background window never clears unread status. Questions and permissions remain until resolved by the provider. A host-side SQLite journal preserves lifecycle, conversation identity, prompt recency, and seen state through Clear, reattachment, and reboot.

### 3. Four Faces of One Workspace

| Surface | What you do there |
| :--- | :--- |
| **Terminal** | Arrange sessions in single, side-by-side, stacked, or quad layouts. Shared-worktree and changed-file overlap badges flag concurrent edits. |
| **Board, Command-B** | Read Manna items, handoffs, claims, and coord activity. Ask natural-language questions with clickable item citations, or use **Claim & build** to dispatch a worker. |
| **Library, Command-L** | Search conversations across providers and hosts, read transcripts and subagent trees, add notes, and resume supported sessions. |
| **GitHub Inbox, Command-I** | Review the GitHub attention dock for all repositories or the selected session's repository. |

**War Plan, Command-W** is a popup over the workspace. It arranges work into topological launch waves, showing each item's lab, parallelism, blockers, and what it unlocks. **Launch Wave** opens a pre-flight sheet to choose workers and models. Holy checks every included row before the first worker launches; a refusal stops the wave and names the cause.

Board reads the canonical `agent-do manna state --json` and `agent-do manna estate --json` contracts on the selected host. Mutations and dispatch use confirmed CLI actions. **Session > Sweep Done Workers…** and `agent-do manna reap` remove finished workers after verification.

<a id="multi-mac--restore"></a>

### 4. Multi-Mac SSH Fleet, Seven-Provider Library & Reboot Restore

**SSH fleet:** An OpenSSH multiplexed pane pool gives foreground typing an isolated lane, keeping background scrollback bursts off its connection. Import hosts from **SSH config** or **Tailscale**, then use **Attach All** to reconnect the discovered sessions on a connection, including rows hidden by search. Attach reconnects existing tmux sessions; it does not start agents or resume conversations. The [50-session attach test](macos/Tests/HolyGhostty/HolyAttachAllPerformanceTests.swift) completed in **about 3 seconds over loopback SSH**, with 32 MiB of workspace history, six multiplexed SSH masters, and one workspace save. Remote-host and network conditions affect timing.

**Seven-provider Library:** Holy indexes **Claude Code, Codex, Antigravity, Droid, Cursor, OpenCode, and Shoggoth (experimental)** into `holy-archive.sqlite3`. Offline keyword search needs no model credentials. Optional semantic search uses configured embeddings. Remote libraries read the existing index on each host, retain source identity, and show freshness; annotations are edited on the owning host.

**Reboot Restore:** Sessions are grouped by shutdown. Captured provider IDs resume exact conversations; when identity is missing, Library resolves candidates and presents a picker for ambiguity. Missing history offers an explicit shell-only fallback. Claude Code, Codex, Antigravity, and OpenCode support roster resume. Droid, Cursor, and Shoggoth history is browsable. Unknown host state and resolver failures remain visible instead of being treated as missing sessions.

Library owns its index and Restore resolver. It can import retained history from an existing `agent-sessions` index without modifying that database; it does not require the standalone executable. See the [interoperability contract](docs/holy-ghostty/agent-sessions-interoperability.md).

### 5. Live Provider Headroom & Claude Usage Guard

The tmux status bar shows provider usage beside the clock:

- **Claude:** Account windows, reset times, and per-session readings where available.
- **Codex:** Rate limits, model windows, and credits from `codex app-server`.
- **Antigravity:** Native Gemini quota buckets and credits, with background account-switch reload. Stale, signed-out, or unsupported observations remain unavailable.

Enable **Claude Usage Guard…** from the app menu to apply its default thresholds:

| Usage | Claude action |
| :--- | :--- |
| **75%** | Notify and continue working. |
| **90%** | Block new worker spawns; existing work continues. |
| **95%** | Request a checkpoint and pause. |

**Percent is the only trigger.** Holy does not project time to a cap from usage percentages. The guard applies to Claude; Codex and Antigravity gauges do not enforce those providers' limits. OpenCode lifecycle support does not imply quota reporting.

---

## Companion Runtime: agent-do

<table>
  <tr>
    <td><strong>COMPANION RUNTIME</strong> &nbsp;·&nbsp; <a href="https://github.com/ovachiever/agent-do"><strong>agent-do</strong></a> &nbsp;·&nbsp; Execution, coordination, and quality for AI coding fleets</td>
  </tr>
  <tr>
    <td>
      <p><strong>Holy Ghostty gives you the workspace; agent-do gives your agents a shared operating contract.</strong> Its 104 tools cover browsers, databases, cloud services, GitHub, credentials, and engineering checks across Claude Code, Codex, Cursor, Antigravity CLI, and OpenCode 2.x.</p>
      <ul>
        <li><strong>Manna work boards:</strong> Sealed handoffs, authenticated claims, dependency waves, isolated worker dispatch, and verified completion.</li>
        <li><strong>Kernel-verified coordination:</strong> Live process identity, declared file ownership, contention notices, and durable Lead/Worker questions.</li>
        <li><strong>Shared quality gates:</strong> Prose linting, repository hygiene, and structured tools that every runtime can call.</li>
      </ul>
      <p>Install agent-do on each host where you use Board or its other integrations. Terminal sessions and the native Library remain usable independently.</p>
      <p><strong><a href="https://github.com/ovachiever/agent-do">Explore agent-do on GitHub &rarr;</a></strong></p>
    </td>
  </tr>
</table>

---

<a id="build-from-source"></a>

## Build from Source & Release Packaging

The v1.0 baseline is **Ghostty 1.4.0 + Zig 0.17**, with **Xcode 26 or newer** and its **Metal Toolchain** component. Check `zig version` against `build.zig.zon` before a local core build.

### Import the CI core, then install

Download a matching `HolyGhostty-Core-ReleaseFast.zip` artifact from the **Build Holy macOS core** workflow. From this checkout:

```bash
./scripts/build-holy-ghostty-core.sh import /path/to/HolyGhostty-Core-ReleaseFast.zip &&
  ./scripts/install-holy-ghostty.sh
```

The import verifies the source and payload receipts. The installer builds the Swift app as **ReleaseLocal** and installs `/Applications/Holy Ghostty.app`. It retains the previous app for rollback until signing, registration, and final verification pass. It does not launch the app.

### Build the full source locally

```bash
brew install zig &&
  xcodebuild -downloadComponent MetalToolchain &&
  ./scripts/build-holy-ghostty-core.sh build &&
  ./scripts/install-holy-ghostty.sh
```

The core builder produces the universal **ReleaseFast** framework, resources, and receipts. Source or payload mismatches block installation. Direct framework-only builds do not produce the supported release payload.

For a Swift app build without installation, first build or import the core, then run:

```bash
./scripts/build-holy-ghostty-core.sh verify &&
  xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty \
    -configuration ReleaseLocal SYMROOT=build build
```

### Package the notarized DMG

With a verified core, an explicit Developer ID Application identity, and a configured notarytool Keychain profile:

```bash
HOLY_DEVELOPER_ID_APPLICATION='Developer ID Application: ...' \
  HOLY_NOTARY_PROFILE=profile \
  HOLY_AGENT_DO_MIN_REF=approved-commit-or-tag \
  ./scripts/package-holy-ghostty-dmg.sh 1.0.0
```

The packager builds, signs, notarizes, and staples the release, producing **`.dev/dist/Holy-Ghostty-1.0.0.dmg`**. It does not install or launch an app. `HOLY_AGENT_DO_MIN_REF` records the minimum compatible companion revision. See the [release procedure](docs/holy-ghostty/engineering-spec.md#release-procedure) for acceptance and publication gates.

### Data and automation

| Data | Location |
| :--- | :--- |
| Workspace and Library databases | `~/Library/Application Support/org.holyghostty.app/HolyGhostty/`, containing `holy-ghostty.sqlite3` and `holy-archive.sqlite3`. |
| Debug workspace | The same layout under `org.holyghostty.app.debug`. |
| Claude bridge helpers and usage history | `~/Library/Application Support/Holy Ghostty/`. |
| Provider transcripts | Each provider's own history directory. |

Create sessions through **`holy-ghostty://spawn`**, AppleScript **`spawn`**, or [scripts/holy-spawn-session.sh](scripts/holy-spawn-session.sh). Optional host administration tools are covered in the [engineering spec](docs/holy-ghostty/engineering-spec.md#host-administration).

---

## Documentation

- **[Holy Ghostty Guide](docs/holy-ghostty/README.md):** Session controls, hosts, Board, Library, Restore, indicators, and usage setup.
- **[Engineering Spec](docs/holy-ghostty/engineering-spec.md):** Ownership boundaries, storage, transport, build validation, and release procedure.
- **[agent-sessions Interoperability](docs/holy-ghostty/agent-sessions-interoperability.md):** Native Library ownership, retained-history import, and conversation recovery.
- **[Changelog](CHANGELOG.md):** Release history.
- **[The Terminal Became the Holy Ghost](https://erikfritsch.substack.com/p/the-terminal-became-the-holy-ghost):** The story behind the workspace.

Holy Ghostty is a macOS fork of [Ghostty](https://github.com/ghostty-org/ghostty). The upstream terminal documentation is at [ghostty.org/docs](https://ghostty.org/docs). Licensed under the [MIT License](LICENSE).
