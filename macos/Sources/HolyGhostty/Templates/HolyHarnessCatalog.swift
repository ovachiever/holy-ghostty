import Foundation

enum HolyHarnessKind: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case claude
    case codex
    case antigravity
    case droid
    case cursor
    case amp
    case opencode
    case shoggoth

    var id: String { rawValue }

    var descriptor: HolyHarnessDescriptor {
        HolyHarnessCatalog.descriptor(for: self)
    }
}

struct HolyHarnessToggleOption: Identifiable, Equatable, Sendable {
    let id: String
    let flag: String
    let label: String
    let summary: String
}

struct HolyHarnessChoiceOption: Identifiable, Equatable, Sendable {
    let id: String
    let flag: String
    let label: String
    let summary: String
    let choices: [String]
}

struct HolyHarnessTextOption: Identifiable, Equatable, Sendable {
    let id: String
    let flag: String
    let label: String
    let placeholder: String
    let summary: String
}

struct HolyHarnessDescriptor: Identifiable, Equatable, Sendable {
    let kind: HolyHarnessKind
    let displayName: String
    let executable: String
    let toggles: [HolyHarnessToggleOption]
    let choices: [HolyHarnessChoiceOption]
    let textOptions: [HolyHarnessTextOption]

    var id: String { kind.rawValue }
    var menuTitle: String { "\(displayName)…" }
    var sheetTitle: String { "New \(displayName) Session" }
}

enum HolyHarnessCatalog {
    static let openCodeConfigurationVariable = "OPENCODE_CONFIG_CONTENT"

    static let all: [HolyHarnessDescriptor] = [
        claude,
        codex,
        antigravity,
        droid,
        cursor,
        amp,
        shoggoth,
        opencode,
    ]

    static func descriptor(for kind: HolyHarnessKind) -> HolyHarnessDescriptor {
        switch kind {
        case .claude: claude
        case .codex: codex
        case .antigravity: antigravity
        case .droid: droid
        case .cursor: cursor
        case .amp: amp
        case .opencode: opencode
        case .shoggoth: shoggoth
        }
    }

    // Verified against droid 1.38.0. A toggle is exactly one argv token;
    // --resume --last is deliberately not represented as a combined flag.
    static let droid = HolyHarnessDescriptor(
        kind: .droid, displayName: HolyRuntimeRegistry.spec(for: .droid).fullDisplayName, executable: HolyRuntimeRegistry.spec(for: .droid).primaryExecutable,
        toggles: [
            .init(id: "use_spec", flag: "--use-spec", label: "Start in spec mode", summary: "Plan before implementation"),
            .init(id: "no_telemetry", flag: "--no-telemetry", label: "Disable telemetry", summary: "Disable Factory telemetry for this run"),
            .init(id: "no_cloud_sync", flag: "--no-cloud-sync", label: "Disable cloud sync", summary: "Keep session contents out of Factory cloud sync"),
        ],
        choices: [
            .init(id: "auto", flag: "--auto", label: "Autonomy", summary: "Autonomy level for tool and command execution",
                  choices: ["low", "medium", "high"]),
        ],
        textOptions: [
            .init(id: "settings", flag: "--settings", label: "Settings", placeholder: "~/.factory/settings.json",
                  summary: "Optional runtime settings file merged for this process"),
        ]
    )

    // Verified against cursor-agent 2026.12.15-99da7c2.
    static let cursor = HolyHarnessDescriptor(
        kind: .cursor, displayName: HolyRuntimeRegistry.spec(for: .cursor).fullDisplayName, executable: HolyRuntimeRegistry.spec(for: .cursor).primaryExecutable,
        toggles: [
            .init(id: "continue", flag: "--continue", label: "Continue", summary: "Continue previous conversation"),
            .init(id: "force", flag: "--force", label: "Force allow commands", summary: "Force allow commands unless explicitly denied"),
            .init(id: "plan", flag: "--plan", label: "Plan", summary: "Start in read-only planning mode"),
            .init(id: "trust", flag: "--trust", label: "Trust workspace", summary: "Trust workspace without prompting"),
            .init(id: "approve_mcps", flag: "--approve-mcps", label: "Approve MCP servers", summary: "Automatically approve MCP servers"),
        ],
        choices: [
            .init(id: "mode", flag: "--mode", label: "Mode", summary: "Execution mode", choices: ["plan", "ask"]),
            .init(id: "sandbox", flag: "--sandbox", label: "Sandbox", summary: "Sandbox policy", choices: ["enabled", "disabled"]),
        ],
        textOptions: [
            .init(id: "model", flag: "--model", label: "Model", placeholder: "gpt-5, sonnet-4-thinking, or claude-opus-4-8[effort=high]",
                  summary: "Optional model override"),
        ]
    )

    // Verified against Amp 0.0.1797681644-gfa46c7 (2026-12-19).
    static let amp = HolyHarnessDescriptor(
        kind: .amp, displayName: HolyRuntimeRegistry.spec(for: .amp).fullDisplayName, executable: HolyRuntimeRegistry.spec(for: .amp).primaryExecutable,
        toggles: [
            .init(id: "no_ide", flag: "--no-ide", label: "Disable IDE connection", summary: "Disable open IDE selection injection"),
            .init(id: "fast", flag: "--fast", label: "Fast", summary: "Faster serving on supported models"),
            .init(id: "no_notifications", flag: "--no-notifications", label: "Disable notifications", summary: "Disable audio and terminal bell notifications"),
            .init(id: "no_remote_terminal", flag: "--no-remote-control-terminal", label: "Disable remote terminal", summary: "Disable remote web terminal control"),
        ],
        choices: [
            .init(id: "mode", flag: "--mode", label: "Mode", summary: "Agent mode", choices: ["high", "ultra", "medium", "low", "claude-code"]),
            .init(id: "effort", flag: "--effort", label: "Effort", summary: "Reasoning effort", choices: ["low", "medium", "high", "xhigh", "max"]),
            .init(id: "visibility", flag: "--visibility", label: "Visibility", summary: "Thread visibility", choices: ["private", "unlisted", "workspace", "group"]),
        ],
        textOptions: [
            .init(id: "model", flag: "--model", label: "Model", placeholder: "openai/gpt-6-astra or provider/model", summary: "Optional model override"),
        ]
    )

    static let shoggoth = HolyHarnessDescriptor(
        kind: .shoggoth,
        displayName: HolyRuntimeRegistry.spec(for: .shoggoth).fullDisplayName,
        executable: HolyRuntimeRegistry.spec(for: .shoggoth).primaryExecutable,
        toggles: [
            .init(id: "continue", flag: "--continue", label: "Continue last session in folder",
                  summary: "Resume the most recent session in this directory"),
            .init(id: "read_tools", flag: "--read-tools", label: "Read-only workspace tools",
                  summary: "Allow sandboxed read-only ls/rg/sed lookups inside workspace"),
        ],
        choices: [
            .init(id: "mode", flag: "--mode", label: "Mode", summary: "Post-chatbot interaction loop",
                  choices: ["dialogue", "triad", "slate", "geiger", "ratchet", "socratic"]),
            .init(id: "frame", flag: "--frame", label: "Frame", summary: "Conversation frame",
                  choices: ["salon", "adversary", "council", "dmt", "thoth", "marginalia",
                            "collider", "blindseer", "retrospect", "raw"]),
            .init(id: "backend", flag: "--backend", label: "Backend", summary: "Completion backend",
                  choices: ["auto", "local-70b-base", "local-31b-base", "local-128b-solo",
                            "local-31b-creative", "local-31b-instruct", "local-31b-literary",
                            "local-31b-voice", "remote-gpu", "remote-27b",
                            "remote-24b-base", "remote-24b-dialogue",
                            "or-llama-405b-base", "or-hermes-405b", "or-r1-zero"]),
        ],
        textOptions: [
            .init(id: "loom", flag: "--loom", label: "Loom", placeholder: "4",
                  summary: "Parallel Loom continuations per turn (1-8)"),
            .init(id: "temp", flag: "--temp", label: "Temperature", placeholder: "0.95",
                  summary: "Sampling temperature"),
        ]
    )

    // Verified against installed claude 2.1.328 (`claude --help`).
    static let claude = HolyHarnessDescriptor(
        kind: .claude,
        displayName: HolyRuntimeRegistry.spec(for: .claude).fullDisplayName,
        executable: HolyRuntimeRegistry.spec(for: .claude).primaryExecutable,
        toggles: [
            .init(
                id: "continue",
                flag: "--continue",
                label: "Continue latest conversation",
                summary: "Resume the most recent conversation in this directory"
            ),
            .init(
                id: "skip_permissions",
                flag: "--dangerously-skip-permissions",
                label: "Skip permission prompts",
                summary: "Bypass tool permission checks"
            ),
            .init(
                id: "chrome",
                flag: "--chrome",
                label: "Chrome integration",
                summary: "Turn on Claude in Chrome"
            ),
        ],
        choices: [],
        textOptions: [
            .init(
                id: "model",
                flag: "--model",
                label: "Model",
                placeholder: "sonnet, opus, or model ID",
                summary: "Optional model override for this session"
            ),
        ]
    )

    // Verified against installed codex-cli 0.157.1 (`codex --help`).
    static let codex = HolyHarnessDescriptor(
        kind: .codex,
        displayName: HolyRuntimeRegistry.spec(for: .codex).fullDisplayName,
        executable: HolyRuntimeRegistry.spec(for: .codex).primaryExecutable,
        toggles: [
            .init(
                id: "approve_for_me",
                flag: "--approve-for-me",
                label: "Auto-review approvals",
                summary: "Route approval requests through automatic review in workspace-write sandbox"
            ),
            .init(
                id: "search",
                flag: "--search",
                label: "Live web search",
                summary: "Enable the native web_search tool"
            ),
            .init(
                id: "bypass_sandbox",
                flag: "--dangerously-bypass-approvals-and-sandbox",
                label: "Bypass approvals & sandbox",
                summary: "Skip confirmation prompts and execute commands without sandboxing"
            ),
        ],
        choices: [
            .init(
                id: "sandbox",
                flag: "--sandbox",
                label: "Sandbox",
                summary: "Sandbox policy for shell commands",
                choices: ["read-only", "workspace-write", "danger-full-access"]
            ),
        ],
        textOptions: [
            .init(
                id: "model",
                flag: "--model",
                label: "Model",
                placeholder: "gpt-5.1, o3, or model ID",
                summary: "Optional model override"
            ),
        ]
    )

    // Verified against installed agy 1.5.12 (`agy --help`).
    static let antigravity = HolyHarnessDescriptor(
        kind: .antigravity,
        displayName: HolyRuntimeRegistry.spec(for: .antigravity).fullDisplayName,
        executable: HolyRuntimeRegistry.spec(for: .antigravity).primaryExecutable,
        toggles: [
            .init(
                id: "skip_permissions",
                flag: "--dangerously-skip-permissions",
                label: "Skip permission prompts",
                summary: "Auto-approve all tool permission requests"
            ),
        ],
        choices: [
            .init(
                id: "mode",
                flag: "--mode",
                label: "Mode",
                summary: "Agent execution mode for this session",
                choices: ["accept-edits", "plan"]
            ),
            .init(
                id: "effort",
                flag: "--effort",
                label: "Reasoning effort",
                summary: "Reasoning effort level",
                choices: ["low", "medium", "high", "xhigh", "max"]
            ),
        ],
        textOptions: [
            .init(
                id: "model",
                flag: "--model",
                label: "Model",
                placeholder: "Model ID",
                summary: "Optional model override"
            ),
        ]
    )

    // Verified against installed opencode v2.5.1 (`opencode --help`, `opencode debug config`).
    // The root TUI has no model flag; the model travels in OPENCODE_CONFIG_CONTENT.
    static let opencode = HolyHarnessDescriptor(
        kind: .opencode,
        displayName: HolyRuntimeRegistry.spec(for: .opencode).fullDisplayName,
        executable: HolyRuntimeRegistry.spec(for: .opencode).primaryExecutable,
        toggles: [
            .init(
                id: "continue",
                flag: "--continue",
                label: "Continue last session",
                summary: "Resume the previous session"
            ),
            .init(
                id: "auto",
                flag: "--auto",
                label: "Auto-approve permissions",
                summary: "Approve permissions that are not explicitly denied"
            ),
        ],
        choices: [],
        textOptions: [
            .init(
                id: "model",
                flag: openCodeConfigurationVariable,
                label: "Model",
                placeholder: "provider/model#variant",
                summary: "Optional model override, with an optional #variant for reasoning effort"
            ),
            .init(
                id: "session",
                flag: "--session",
                label: "Session ID",
                placeholder: "ses_...",
                summary: "Optional session ID to continue or create"
            ),
        ]
    )
}

enum HolyLaunchSheetMode: Equatable, Sendable {
    case shell
    case harness(HolyHarnessKind)

    var sheetTitle: String {
        switch self {
        case .shell:
            return "New Shell Session"
        case .harness(let kind):
            return kind.descriptor.sheetTitle
        }
    }

    var harnessDescriptor: HolyHarnessDescriptor? {
        switch self {
        case .shell:
            return nil
        case .harness(let kind):
            return kind.descriptor
        }
    }
}

struct HolyHarnessLaunchDraft: Equatable, Sendable {
    var mode: HolyLaunchSheetMode
    var selectedProfileID: UUID?
    var workingDirectory: String
    var enabledToggleIDs: Set<String> = []
    var selectedChoices: [String: String] = [:]
    var textValues: [String: String] = [:]
    var additionalFlags: String = ""

    func launchSpec(profile: HolyLaunchProfile, directory: String, title: String) -> HolySessionLaunchSpec {
        var spec = profile.launchSpecForNewSession(fallbackTitle: title)
        spec.title = title
        let runtime = mode.harnessDescriptor.flatMap { HolySessionRuntime(rawValue: $0.kind.rawValue) } ?? .shell
        spec.runtime = HolyRuntimeRegistry.spec(for: runtime).launchesDirectly ? runtime : .shell
        spec.command = nil
        spec.workingDirectory = directory
        spec.workspace = nil
        if HolyRuntimeRegistry.spec(for: spec.runtime).launchesDirectly {
            spec.tmux = spec.tmux ?? .holyManagedDefault
            let searchPaths = HolyRuntimeRegistry.spec(for: spec.runtime).extraSearchPaths.map { "$HOME/\($0)" }
            spec.command = commandLine().map {
                searchPaths.isEmpty ? $0 : "PATH=\"\(searchPaths.joined(separator: ":")):$PATH\" " + $0
            }
            spec.initialInput = nil
        } else if let command = commandLine() {
            spec.initialInput = "cd \(Self.shellArgument(directory)) && \(command)\n"
        } else {
            spec.initialInput = "cd \(Self.shellArgument(directory))\n"
        }
        return spec
    }

    var hasNewlineInOptions: Bool {
        if additionalFlags.contains(where: \.isNewline) { return true }
        return textValues.values.contains { $0.contains(where: \.isNewline) }
    }

    var nonDefaultOptionCount: Int {
        guard let descriptor = mode.harnessDescriptor else { return 0 }
        let toggleCount = descriptor.toggles.filter { enabledToggleIDs.contains($0.id) }.count
        let choiceCount = descriptor.choices.filter {
            !(selectedChoices[$0.id]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }.count
        let textCount = descriptor.textOptions.filter {
            !(textValues[$0.id]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }.count
        let extraCount = additionalFlags.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1
        return toggleCount + choiceCount + textCount + extraCount
    }

    func commandLine() -> String? {
        guard let descriptor = mode.harnessDescriptor else { return nil }
        var tokens: [String] = [descriptor.executable]

        // Ordinary Codex sessions retain their own process and native hooks.
        if descriptor.kind == .codex { tokens.append("--no-daemon") }
        // OpenCode's shared service knows neither the pane nor its process.
        if descriptor.kind == .opencode { tokens.append("--standalone") }

        for toggle in descriptor.toggles where enabledToggleIDs.contains(toggle.id) {
            if !tokens.contains(toggle.flag) { tokens.append(toggle.flag) }
        }

        for choice in descriptor.choices {
            let value = (selectedChoices[choice.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, choice.choices.contains(value) else { continue }
            tokens.append(choice.flag)
            tokens.append(Self.shellArgument(value))
        }

        for option in descriptor.textOptions {
            let value = (textValues[option.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if option.flag == HolyHarnessCatalog.openCodeConfigurationVariable {
                tokens.insert("\(option.flag)=\(Self.shellArgument(Self.openCodeConfiguration(model: value)))", at: 0)
                continue
            }
            tokens.append(option.flag)
            tokens.append(Self.shellArgument(value))
        }

        let base = tokens.joined(separator: " ")
        let extra = additionalFlags.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !extra.isEmpty else { return base }
        return "\(base) \(extra)"
    }

    /// OpenCode v2 reads this JSON in memory. A `#variant` (reasoning effort) belongs to the
    /// primary `build` agent; the default model takes only `provider/model`.
    static func openCodeConfiguration(model: String) -> String {
        struct Configuration: Encodable {
            struct Agent: Encodable { let model: String }
            let model: String
            let agents: [String: Agent]?
        }
        let parts = model.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let variant = parts.count == 2 && !parts[1].isEmpty
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try? encoder.encode(Configuration(
            model: String(parts[0]), agents: variant ? ["build": .init(model: model)] : nil))
        return data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}"
    }

    static func shellArgument(_ value: String) -> String {
        let safeScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@+="))
        let isBareSafe = !value.isEmpty && value.unicodeScalars.allSatisfy { safeScalars.contains($0) }
        if isBareSafe {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - Holy Shoggoth Rich Selection Guide

enum HolyShoggothBackendGroup: String, CaseIterable, Sendable {
    case pureBase = "Pure Base · Untuned"
    case localTuned = "Local Reasoning & Tuned"
    case cloud = "Cloud Frontier"
}

struct HolyShoggothModeSpec: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let badge: String
    let tagline: String
    let explanation: String
    let whenToUse: String
}

struct HolyShoggothFrameSpec: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let shortTemp: String
    let badge: String
    let tagline: String
    let explanation: String
    let whenToUse: String
}

struct HolyShoggothBackendSpec: Identifiable, Equatable, Sendable {
    let id: String
    let group: HolyShoggothBackendGroup
    let title: String
    let shortSubtitle: String
    let kindBadge: String
    let speed: String
    let memory: String
    let probeURL: String?
    let tagline: String
    let whyPick: String
}

struct HolyShoggothPresetSpec: Identifiable, Equatable, Sendable {
    let id: String
    let symbol: String
    let title: String
    let recipeBadge: String
    let mode: String
    let frame: String
    let backend: String
    let summary: String
}

enum HolyShoggothGuide {
    static let presets: [HolyShoggothPresetSpec] = [
        .init(
            id: "theory_invention",
            symbol: "sparkles",
            title: "Theory & Invention",
            recipeBadge: "Ratchet · Thoth · 70B",
            mode: "ratchet",
            frame: "thoth",
            backend: "local-70b-base",
            summary: "3-branch wild Loom → razor on 70B Pure Base with Trap → Wait → Invert → Weave rigor."
        ),
        .init(
            id: "pressure_test",
            symbol: "scale.3d",
            title: "Pressure-Test Bet",
            recipeBadge: "Triad · Blindseer · 70B",
            mode: "triad",
            frame: "blindseer",
            backend: "local-70b-base",
            summary: "70B vs 31B spar with zero buzzwords while Remote GPU pins surviving bedrock."
        ),
        .init(
            id: "wild_brainstorm",
            symbol: "bolt.fill",
            title: "Wild Brainstorm",
            recipeBadge: "Geiger · DMT · 31B",
            mode: "geiger",
            frame: "dmt",
            backend: "local-31b-base",
            summary: "~18 tok/s sideways leaps one sentence at a time (Space = keep, Tab = mutate)."
        ),
        .init(
            id: "longform_planning",
            symbol: "doc.text",
            title: "Longform Planning",
            recipeBadge: "Slate · Salon · Remote GPU",
            mode: "slate",
            frame: "salon",
            backend: "remote-gpu",
            summary: "~40 tok/s 1-page spec morphing cleanly in place over 50+ turns with zero scroll bloat."
        ),
        .init(
            id: "gut_hunch",
            symbol: "questionmark.diamond",
            title: "Gut Hunch",
            recipeBadge: "Socratic · Collider · 70B",
            mode: "socratic",
            frame: "collider",
            backend: "local-70b-base",
            summary: "Model asks [A] vs [B] forks across 3 domains while Remote GPU crystallizes your answers."
        ),
        .init(
            id: "red_team",
            symbol: "shield.lefthalf.filled",
            title: "Ruthless Red-Team",
            recipeBadge: "Triad · Adversary · 70B",
            mode: "triad",
            frame: "adversary",
            backend: "local-70b-base",
            summary: "Two-model cut-room teardown hunting broken incentives and hidden failure seams."
        ),
    ]

    static let modes: [HolyShoggothModeSpec] = [
        .init(
            id: "dialogue",
            title: "Dialogue",
            badge: "Default",
            tagline: "Direct turn-by-turn & /loom",
            explanation: "Turn-by-turn steering on an unmasked Base transcript with @file and /loom.",
            whenToUse: "Freeform riffing, repo context, or 4-way Loom splits."
        ),
        .init(
            id: "triad",
            title: "Triad Arena",
            badge: "2-in + 1-out",
            tagline: "Two spar; third keeps board",
            explanation: "Two inner models ([proposer] × [skeptic]) spar while Remote GPU keeps the board.",
            whenToUse: "Kill sycophancy and watch two distinct models test an idea."
        ),
        .init(
            id: "slate",
            title: "Living Slate",
            badge: "O(1) Page",
            tagline: "Single page morphs in place",
            explanation: "Replaces scrolling chat with one 1-page spec that morphs in place (+ /undo).",
            whenToUse: "Specs, axioms, or plans over 50+ turns without scroll bloat."
        ),
        .init(
            id: "geiger",
            title: "Geiger Surf",
            badge: "Space / Tab",
            tagline: "Steer one sentence at a time",
            explanation: "Streams one sentence at a time: Space locks it in, Tab mutates, s splices text.",
            whenToUse: "10× steering speed on Pure Base without typing paragraphs."
        ),
        .init(
            id: "ratchet",
            title: "Ratchet",
            badge: "Loom → Razor",
            tagline: "Wild 3-way loom cut to 2 lines",
            explanation: "Explodes 3 wild Base branches from a 2-line seed; Remote GPU keeps the sharpest.",
            whenToUse: "Mine breakthroughs from a rough hunch at constant context."
        ),
        .init(
            id: "socratic",
            title: "Socratic",
            badge: "A/B Fork",
            tagline: "Model asks forks; you decide",
            explanation: "No lecturing: asks one [A] vs [B] fork + boundary test to build a SPEC CRYSTAL.",
            whenToUse: "Draw a gut intuition out into crisp formal constraints."
        ),
    ]

    static let frames: [HolyShoggothFrameSpec] = [
        .init(
            id: "salon",
            title: "Salon",
            shortTemp: "0.95",
            badge: "temp 0.95 · 280 tok",
            tagline: "Candid craft & sharp taste",
            explanation: "Late-night craft channel: concrete detail, direct pushback, zero pleasantries.",
            whenToUse: "Everyday brainstorming, essays, taste, and sharp critique."
        ),
        .init(
            id: "thoth",
            title: "Thoth (Logos)",
            shortTemp: "1.00",
            badge: "temp 1.00 · 520 tok",
            tagline: "Trap → Wait → Invert → Weave",
            explanation: "Seminar blackboard rail ([logos]): cuts naive takes and derives exact operators.",
            whenToUse: "Inventing formalisms, invert functions, or invariants."
        ),
        .init(
            id: "dmt",
            title: "DMT Foundry",
            shortTemp: "1.12",
            badge: "temp 1.12 · 280 tok",
            tagline: "High-temp sideways leaps",
            explanation: "High-temperature sideways leaps across strange mechanisms and symmetries.",
            whenToUse: "Breaking out of safe, stale incremental answers."
        ),
        .init(
            id: "collider",
            title: "Collider",
            shortTemp: "1.00",
            badge: "temp 1.00 · 480 tok",
            tagline: "3 domains → 1 governing law",
            explanation: "Collides 3 unrelated domains to isolate one shared formal law (no metaphors).",
            whenToUse: "Research and development, novel algorithms, and cross-field synthesis."
        ),
        .init(
            id: "marginalia",
            title: "Marginalia",
            shortTemp: "0.92",
            badge: "temp 0.92 · 520 tok",
            tagline: "IAS night-desk proof folio",
            explanation: "Recovered working notebook showing crossed-out dead ends before the real proof.",
            whenToUse: "Working through raw derivations and subtle proof seams."
        ),
        .init(
            id: "blindseer",
            title: "Blindseer",
            shortTemp: "0.98",
            badge: "temp 0.98 · 440 tok",
            tagline: "Zero-jargon causal geometry",
            explanation: "Bans buzzwords; maps pure pressures, bottlenecks, and load-bearing geometry.",
            whenToUse: "Feeling where an architecture or market actually buckles."
        ),
        .init(
            id: "retrospect",
            title: "Retrospect",
            shortTemp: "0.94",
            badge: "temp 0.94 · 440 tok",
            tagline: "2036 ten-year hindsight",
            explanation: "2036 oral history looking back at what 2026 got backwards and what won instead.",
            whenToUse: "Strategy bets, roadmaps, and spotting fake bottlenecks."
        ),
        .init(
            id: "adversary",
            title: "Adversary",
            shortTemp: "0.95",
            badge: "temp 0.95 · 280 tok",
            tagline: "Ruthless red-team teardown",
            explanation: "Zero-flattery teardown hunting broken incentives, failure seams, and lies.",
            whenToUse: "Stress-testing a pitch, paper, or system before shipping."
        ),
        .init(
            id: "council",
            title: "War Council",
            shortTemp: "0.95",
            badge: "temp 0.95 · 280 tok",
            tagline: "Single-turn architect vs heretic",
            explanation: "Inside one turn, [architect] pitches the build and [heretic] tries to break it.",
            whenToUse: "Quick 1-model pro/con (use Triad Arena for 2 live models)."
        ),
        .init(
            id: "raw",
            title: "Raw Base",
            shortTemp: "Pure",
            badge: "XTC=0 · Pure Base",
            tagline: "Unframed raw continuation",
            explanation: "Zero scene wrapper and XTC/DRY=0: pure next-token continuation on text.",
            whenToUse: "Verbatim book, code, or custom raw prompt engineering."
        ),
    ]

    /// The CLI consumes the same explicit base URL. Invalid configuration disables probing.
    static func remoteProbeURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let configured = (environment["HOLY_SHOGGOTH_REMOTE_URL"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let value = configured.isEmpty ? "http://127.0.0.1:5003" : configured
        guard let components = URLComponents(string: value),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return value.replacingOccurrences(of: "/+$", with: "", options: .regularExpression) + "/api/extra/version"
    }

    static var backends: [HolyShoggothBackendSpec] { [
        .init(
            id: "auto",
            group: .pureBase,
            title: "Auto (Smart Default)",
            shortSubtitle: "70B → 31B → Remote GPU",
            kindBadge: "Pure Base",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5001/v1/models",
            tagline: "Wakes untuned 70.6B Base (:5001) first; yields to an available 31B or remote server when the local server is busy.",
            whyPick: "Best default for nearly every interactive session."
        ),
        .init(
            id: "local-70b-base",
            group: .pureBase,
            title: "Local 70B Base",
            shortSubtitle: "Local model server",
            kindBadge: "Pure Base",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5001/v1/models",
            tagline: "70B base model on local port 5001 for synthesis and exploration.",
            whyPick: "70B base model on local port 5001 for synthesis and exploration."
        ),
        .init(
            id: "local-31b-base",
            group: .pureBase,
            title: "Local 31B Base",
            shortSubtitle: "Local model server",
            kindBadge: "Pure Base",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5006/v1/models",
            tagline: "31B base model on local port 5006 for interactive generation.",
            whyPick: "31B base model on local port 5006 for interactive generation."
        ),
        .init(
            id: "remote-24b-base",
            group: .pureBase,
            title: "Remote 24B Base",
            shortSubtitle: "Configured remote endpoint",
            kindBadge: "Pure Base",
            speed: "Server-dependent",
            memory: "Remote server",
            probeURL: nil,
            tagline: "Pin the 24B base model on the configured remote GPU endpoint.",
            whyPick: "Pin the 24B base model on the configured remote GPU endpoint."
        ),
        .init(
            id: "remote-gpu",
            group: .localTuned,
            title: "Remote GPU",
            shortSubtitle: "Configured remote endpoint",
            kindBadge: "Instruct",
            speed: "Server-dependent",
            memory: "Remote server",
            probeURL: remoteProbeURL(),
            tagline: "Discover the loaded model on the configured remote GPU endpoint.",
            whyPick: "Discover the loaded model on the configured remote GPU endpoint."
        ),
        .init(
            id: "local-128b-solo",
            group: .localTuned,
            title: "Local 128B Solo",
            shortSubtitle: "Local model server",
            kindBadge: "Tuned 128B",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5002/api/extra/version",
            tagline: "128B model on local port 5002; solo lease protects shared memory.",
            whyPick: "128B model on local port 5002; solo lease protects shared memory."
        ),
        .init(
            id: "local-31b-literary",
            group: .localTuned,
            title: "Local 31B Literary",
            shortSubtitle: "Local model server",
            kindBadge: "Tuned",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5007/api/extra/version",
            tagline: "Literary 31B model on local port 5007.",
            whyPick: "Literary 31B model on local port 5007."
        ),
        .init(
            id: "local-31b-creative",
            group: .localTuned,
            title: "Local 31B Creative",
            shortSubtitle: "Local model server",
            kindBadge: "Tuned",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5005/api/extra/version",
            tagline: "Creative 31B model on local port 5005.",
            whyPick: "Creative 31B model on local port 5005."
        ),
        .init(
            id: "remote-24b-dialogue",
            group: .localTuned,
            title: "Remote 24B Dialogue",
            shortSubtitle: "Configured remote endpoint",
            kindBadge: "Tuned",
            speed: "Server-dependent",
            memory: "Remote server",
            probeURL: nil,
            tagline: "Pin the 24B dialogue model on the configured remote GPU endpoint.",
            whyPick: "Pin the 24B dialogue model on the configured remote GPU endpoint."
        ),
        .init(
            id: "local-31b-instruct",
            group: .localTuned,
            title: "Local 31B Instruct",
            shortSubtitle: "Local model server",
            kindBadge: "Instruct",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5004/api/extra/version",
            tagline: "Instruction-following 31B model on local port 5004.",
            whyPick: "Instruction-following 31B model on local port 5004."
        ),
        .init(
            id: "local-31b-voice",
            group: .localTuned,
            title: "Local 31B Voice",
            shortSubtitle: "Local model server",
            kindBadge: "Base + LoRA",
            speed: "Server-dependent",
            memory: "Local server",
            probeURL: "http://127.0.0.1:5008/v1/models",
            tagline: "31B model with a voice adapter on local port 5008.",
            whyPick: "31B model with a voice adapter on local port 5008."
        ),
        .init(
            id: "remote-27b",
            group: .localTuned,
            title: "Remote 27B",
            shortSubtitle: "Configured remote endpoint",
            kindBadge: "Instruct",
            speed: "Server-dependent",
            memory: "Remote server",
            probeURL: remoteProbeURL(),
            tagline: "Pin the 27B instruct model on the configured remote GPU endpoint.",
            whyPick: "Pin the 27B instruct model on the configured remote GPU endpoint."
        ),
        .init(
            id: "or-llama-405b-base",
            group: .cloud,
            title: "Llama 3.1 405B Base",
            shortSubtitle: "OpenRouter · Frontier Pure Base",
            kindBadge: "Pure Base",
            speed: "~28 tok/s",
            memory: "Cloud",
            probeURL: nil,
            tagline: "Untuned frontier 405B Base over HTTPS (requires OPENROUTER_API_KEY).",
            whyPick: "Maximum 405B pure-base scale beyond local 70B/128B."
        ),
        .init(
            id: "or-r1-zero",
            group: .cloud,
            title: "DeepSeek R1-Zero",
            shortSubtitle: "OpenRouter · Pure-RL math CoT",
            kindBadge: "Pure RL",
            speed: "~35 tok/s",
            memory: "Cloud",
            probeURL: nil,
            tagline: "671B MoE pure-RL chain-of-thought reasoner without chat SFT polish.",
            whyPick: "Raw emergent math and formal proof derivations in cloud."
        ),
        .init(
            id: "or-hermes-405b",
            group: .cloud,
            title: "Hermes 3 405B",
            shortSubtitle: "OpenRouter · Steerable 405B",
            kindBadge: "Tuned",
            speed: "~30 tok/s",
            memory: "Cloud",
            probeURL: nil,
            tagline: "Nous Hermes 3 405B uncensored steerable frontier model over HTTPS.",
            whyPick: "Frontier-scale cloud sparring when local GPUs are busy."
        ),
    ] }

    static func backends(in group: HolyShoggothBackendGroup) -> [HolyShoggothBackendSpec] {
        backends.filter { $0.group == group }
    }

    static func modeSpec(for id: String) -> HolyShoggothModeSpec {
        let key = id.isEmpty ? "dialogue" : id
        return modes.first { $0.id == key } ?? modes[0]
    }

    static func frameSpec(for id: String) -> HolyShoggothFrameSpec {
        let key = id.isEmpty ? "salon" : id
        return frames.first { $0.id == key } ?? frames[0]
    }

    static func backendSpec(for id: String) -> HolyShoggothBackendSpec {
        let key = id.isEmpty ? "auto" : id
        return backends.first { $0.id == key } ?? backends[0]
    }

    static func applyPreset(_ preset: HolyShoggothPresetSpec, to draft: inout HolyHarnessLaunchDraft) {
        draft.selectedChoices["mode"] = (preset.mode == "dialogue") ? "" : preset.mode
        draft.selectedChoices["frame"] = (preset.frame == "salon") ? "" : preset.frame
        draft.selectedChoices["backend"] = (preset.backend == "auto") ? "" : preset.backend
    }
}
