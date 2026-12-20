<div align="center">
  <img src="./docs/holy-ghostty/assets/holy-ghostty-crest.png" alt="Holy Ghostty crest" width="148">
  <h1>Holy Ghostty</h1>
  <h3>The native macOS terminal operating system for cross-lab AI coding fleets.</h3>
  <p>
    <a href="#quickstart">Quickstart</a>
    ·
    <a href="#why-my-teams-run-holy-ghostty">Why Holy Ghostty</a>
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
    <kbd><strong>Required Runtime:</strong> <a href="#required-runtime-agent-do"><strong>agent-do (v2+)</strong></a> &nbsp;·&nbsp; 105 tools, Manna work boards, and kernel-verified coordination across 7 agent runtimes</kbd>
  </p>
  <img src="./docs/holy-ghostty/assets/holy-ghostty-app.jpg" alt="Holy Ghostty workspace with an AI session roster and live terminal panes" width="920">
</div>

Single-vendor wrappers lock you into one lab and let the same model grade its own homework. **Holy Ghostty** (built on **Ghostty 1.4.0**) is the unified macOS command center for every major coding harness: **Claude Code**, **Codex**, **Antigravity**, **OpenCode**, **Factory Droid**, **Cursor CLI**, and **Sourcegraph Amp**. A Lead agent from one frontier lab scopes work, dispatches parallel workers onto rival labs, and verifies their diffs independently so no model ever checks its own work. Scale to **50+ live sessions** across repositories and Macs from an embedded work-order board (**Manna**) and multi-track wave launcher (**War Plan**), with workers nested directly under the Lead that spawned them. Detached `tmux` persistence, live status orbs synced across machines, searchable eight-provider history with **Reboot Restore**, and real-time quota gauges keep the entire fleet running without babysitting tabs.

---

## Quickstart

### Option A: One Command via Homebrew (macOS App + `tmux` + `agent-do` v2+)

```bash
brew install --cask ovachiever/tap/holy-ghostty
"$(brew --prefix agent-do)/libexec/install.sh" --lazy-browsers --register-hooks
```

### Option B: Signed Disk Image (`.dmg`) + Prebuilt `agent-do` Bootstrap

1. **Install `agent-do` v2+ on each session host** (macOS or Linux, SHA-256 verified, no Rust compiler required):

```bash
curl -fsSL https://raw.githubusercontent.com/ovachiever/agent-do/main/bootstrap.sh | bash
```

2. **Install Holy Ghostty on your Mac:** Download the latest **Holy-Ghostty-*.dmg** from [GitHub Releases](https://github.com/ovachiever/holy-ghostty/releases), open the notarized, Developer ID-signed disk image, drag **Holy Ghostty** into **Applications**, and open `/Applications/Holy Ghostty.app`. (If `agent-do` is not installed yet, Welcome & Setup Step 2 offers the same 1-click bootstrap command directly in-app.)

The first-run **Welcome & Setup** wizard has four steps:

1. **How Holy works:** sessions, hosts, and the workspace.
2. **Tools, sign-in and indicators:** check `agent-do`, tmux, and runtime readiness, sign in through the provider CLIs, and enable lifecycle hooks.
3. **AI & models (optional):** choose which lab, model, and effort power Board AI summaries, Board Ask, Library Ask, semantic search, and default worker dispatch (`Auto` uses your signed-in CLI out of the box).
4. **Start working:** choose a host and launch your first session.

Reopen the wizard from **Help > Welcome & Setup…** or configure every Holy preference anytime in **Holy Ghostty > Settings… (`Command-,`)**.

**Requirements:** macOS 15 or newer; [agent-do](https://github.com/ovachiever/agent-do) v2+, tmux, and your selected agent runtime on each session host. Remote hosts need SSH access and Python 3 with SQLite support. GitHub Inbox also needs authenticated GitHub access. Bare terminal panes and offline Library search open before host setup finishes, while Board, War Plan, Coord wakes, and fleet supervision require `agent-do`.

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

## Why My Teams Run Holy Ghostty

| Raw terminals & single-lab apps | What Holy Ghostty replaces it with |
| :--- | :--- |
| **Tab explosion and single-vendor lock-in:** Every lab and worker needs another window to track. | **One fleet roster:** Claude Code, Codex, Antigravity CLI, OpenCode 2.x, Factory Droid, Cursor CLI, Sourcegraph Amp, and shells share a workspace, with workers grouped under their Leads. |
| **Closing a window kills running agents:** The viewer owns the process lifetime. | **Detached tmux persistence:** The default local server runs in its own launchd job; closing or updating Holy leaves its sessions running. |
| **Blind status checks across dozens of panes:** You open each terminal to find the agent waiting for you. | **Host-owned lifecycle orbs:** Working, needs-you, unread, recency, and sleeping states travel with the session across attached Macs. |
| **Manual copy-paste between orchestrators and workers:** Task instructions and parentage get lost. | **Board dispatch and Lead drawers:** Claim & build delivers a sealed work order; War Plan launches ready workers in dependency waves. |
| **Losing 50 sessions on a macOS reboot:** Process recovery becomes a conversation hunt. | **Reboot Restore:** Shutdown groups retain session context and provider conversation identities for explicit recovery. |
| **Surprise quota lockouts mid-wave:** Limits become visible only when requests fail. | **Provider headroom and Claude Usage Guard:** Live gauges show account windows; percentage thresholds warn, restrain new Claude workers, and request checkpoints. |
| **Conversation transcripts scattered across Macs:** Decisions are buried in separate provider histories. | **Eight-provider Library:** Search local and remote host indexes, inspect parent and child sessions, and resume supported conversations on their source host. |

---

## Five Core Capabilities

### 1. Cross-Lab Fleet Orchestration, Lead Drawers & Detached tmux Persistence

Run **Claude Code**, **Codex**, **Antigravity CLI**, **OpenCode 2.x**, **Factory Droid**, **Cursor CLI**, **Sourcegraph Amp**, and plain shells locally or over SSH. Optional **Holy Shoggoth (experimental)** provides continuation workspaces.

- **Lead/Worker drawers:** Cross-lab and cross-repository workers retain explicit spawn parentage beneath their Lead. A new worker stays visible for **3m33s** unless you collapse its drawer; the selected worker and workers needing attention remain visible. Unmatched workers appear under **Unassigned Workers**.
- **Detach or terminate:** **Clear** detaches the roster without stopping tmux. Attach reconnects existing sessions. **Command-click an orb** terminates the selected session after its identity is verified.
- **Independent process lifetime:** The default local `tmux -L holy` server starts through the separate `org.holyghostty.tmux` launchd job. Closing, force-quitting, or updating Holy does not kill a server started through that job. Existing servers retain their original process ownership. A host reboot still ends processes; Restore recreates sessions from recorded identities.

### 2. Authoritative Host-Owned Orbs & Shared Session State

Enable **Authoritative Agent Indicators** in **Settings (`Command-,`) > Harnesses & Indicators** (or during Welcome & Setup). Hooks and plugins publish bounded lifecycle metadata without prompt or response text for Claude Code, Codex, Antigravity CLI, OpenCode 2.x, Factory Droid, Cursor CLI, and Sourcegraph Amp. Codex handlers require approval through `/hooks`. OpenCode's plugin supports standalone sessions and shared-service clients, including `opencode attach`; ambiguous pane routing is refused.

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

<div align="center">
  <img src="./docs/holy-ghostty/assets/holy-ghostty-board.jpg" alt="Holy Ghostty Manna Board showing tracks, active workers, ready work orders, and live AI ticket summaries" width="920">
</div>

**War Plan, Command-W** is a popup over the workspace. It arranges work into topological launch waves, showing each item's lab, parallelism, blockers, and what it unlocks. **Launch Wave** opens a pre-flight sheet to choose workers and models. Holy checks every included row before the first worker launches; a refusal stops the wave and names the cause.

<div align="center">
  <img src="./docs/holy-ghostty/assets/holy-ghostty-war-plan.jpg" alt="Holy Ghostty War Plan modal linking repositories into multi-lab dependency waves with live file-contention checks" width="920">
</div>

Board reads the canonical `agent-do manna state --json` and `agent-do manna estate --json` contracts on the selected host. Mutations and dispatch use confirmed CLI actions. **Session > Sweep Done Workers…** and `agent-do manna reap` remove finished workers after verification.

<a id="multi-mac--restore"></a>

### 4. Multi-Mac SSH Fleet, Eight-Provider Library & Reboot Restore

**SSH fleet:** An OpenSSH multiplexed pane pool gives foreground typing an isolated lane, keeping background scrollback bursts off its connection. Import hosts from **SSH config** or **Tailscale**, then use **Attach All** to reconnect the discovered sessions on a connection, including rows hidden by search. Attach reconnects existing tmux sessions; it does not start agents or resume conversations. The [50-session attach test](macos/Tests/HolyGhostty/HolyAttachAllPerformanceTests.swift) completed in **about 3 seconds over loopback SSH**, with 32 MiB of workspace history, six multiplexed SSH masters, and one workspace save. Remote-host and network conditions affect timing.

**Eight-provider Library:** Holy indexes **Claude Code, Codex, Antigravity, Factory Droid, Cursor, Sourcegraph Amp, OpenCode, and Shoggoth (experimental)** into `holy-archive.sqlite3`. Offline keyword search needs no model credentials. Optional semantic search uses configured embeddings. Remote libraries read the existing index on each host, retain source identity, and show freshness; annotations are edited on the owning host.

<div align="center">
  <img src="./docs/holy-ghostty/assets/holy-ghostty-library.jpg" alt="Holy Ghostty eight-provider Library indexing local and remote SSH sessions with subagent trees and one-key resume" width="920">
</div>

**Reboot Restore:** Sessions are grouped by shutdown. Captured provider IDs resume exact conversations; when identity is missing, Library resolves candidates and presents a picker for ambiguity. Missing history offers an explicit shell-only fallback. Claude Code, Codex, Antigravity, OpenCode, Factory Droid, Cursor CLI, and Sourcegraph Amp support roster resume. Cursor IDE-only workspace history and Shoggoth history remain browsable. Unknown host state and resolver failures remain visible instead of being treated as missing sessions.

Library owns its index and Restore resolver. It can import retained history from an existing `agent-sessions` index without modifying that database; it does not require the standalone executable. See the [interoperability contract](docs/holy-ghostty/agent-sessions-interoperability.md).

### 5. Live Provider Headroom & Claude Usage Guard

The tmux status bar shows provider usage beside the clock:

- **Claude:** Account windows, reset times, and per-session readings where available.
- **Codex:** Rate limits, model windows, and credits from `codex app-server`.
- **Antigravity:** Native Gemini quota buckets and credits, with background account-switch reload. Stale, signed-out, or unsupported observations remain unavailable.

Enable **Claude Usage Guard** in **Settings (`Command-,`) > Harnesses & Indicators** to apply its default thresholds:

| Usage | Claude action |
| :--- | :--- |
| **75%** | Notify and continue working. |
| **90%** | Block new worker spawns; existing work continues. |
| **95%** | Request a checkpoint and pause. |

**Percent is the only trigger.** Holy does not project time to a cap from usage percentages. The guard applies to Claude; Codex and Antigravity gauges do not enforce those providers' limits. OpenCode lifecycle support does not imply quota reporting.

---

<a id="required-runtime-agent-do"></a>

## Required Runtime: [agent-do](https://github.com/ovachiever/agent-do)

<table>
  <tr>
    <td colspan="2">
      <strong>REQUIRED RUNTIME (v2+)</strong> &nbsp;·&nbsp; <a href="https://github.com/ovachiever/agent-do"><strong>agent-do</strong></a> &nbsp;·&nbsp; Execution, Coordination &amp; Quality Engine for AI Coding Fleets
    </td>
  </tr>
  <tr>
    <td width="136" valign="top">
      <a href="https://github.com/ovachiever/agent-do">
        <img src="./docs/holy-ghostty/assets/agent-do-logo.png" alt="agent-do" width="112">
      </a>
    </td>
    <td valign="top">
      <p><strong>Holy Ghostty is the native macOS workspace built on top of <a href="https://github.com/ovachiever/agent-do">agent-do</a>.</strong> While <code>agent-do</code> runs standalone in any terminal, Holy Ghostty depends on <code>agent-do</code> v2+ on each local or SSH session host to turn raw terminal sessions across Claude Code, Codex, Antigravity CLI, OpenCode 2.x, Factory Droid, Cursor CLI, and Sourcegraph Amp into one deterministic engineering system:</p>
      <ol>
        <li><strong>Manna work-order boards &amp; dependency waves:</strong> Git-backed tracks and tickets (<code>.manna/</code>), cryptographically sealed handoffs, authenticated claims, isolated Git worktree worker dispatch, and verified completion receipts that drive Holy's <strong>Board</strong> (<code>Command-B</code>) and <strong>War Plan</strong> (<code>Command-W</code>).</li>
        <li><strong>Kernel-verified Coord presence &amp; automatic wakes:</strong> Live process-verified file ownership, instant overlapping-writer contention alerts, durable Lead/Worker ruling drops, and host-pushed idle wakeups so orchestrators never burn tokens polling.</li>
        <li><strong>105 machine-contracted tools &amp; Keychain secret injection:</strong> Uniform, schema-validated commands for headless browsers, databases, GitHub PR reviews, cloud providers, and design verification, with credentials injected directly from macOS Keychain instead of plaintext <code>.env</code> files.</li>
        <li><strong>Seven-runtime quality &amp; hygiene gates:</strong> Session-isolated anti-slop prose linting (<code>deai</code>), public/private repository leakage and sprawl checks (<code>hygiene</code>), and code-anchored sensor tripwires (<code>zpc</code>) enforced automatically before commits and pushes.</li>
      </ol>
      <p>Bare terminal panes and offline <strong>Library</strong> search open even before host setup finishes so you can bootstrap a fresh Mac cleanly.</p>
      <p><strong><a href="https://github.com/ovachiever/agent-do">Install &amp; explore agent-do on GitHub &rarr;</a></strong></p>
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

The packager builds, signs, notarizes, and staples the release, producing **`.dev/dist/Holy-Ghostty-1.0.0.dmg`**. It does not install or launch an app. `HOLY_AGENT_DO_MIN_REF` records the minimum required `agent-do` revision. See the [release procedure](docs/holy-ghostty/engineering-spec.md#release-procedure) for acceptance and publication gates.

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
