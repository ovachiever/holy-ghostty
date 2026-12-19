import Foundation

/// Runtime facts shared by launch, discovery, restore and presentation.
/// A declared executable is not evidence that hooks or wake delivery exist.
struct HolyRuntimeSpec {
    enum WakeChannel { case none, inbox, reload }
    enum Tint { case halo, accent, success, muted }

    let runtime: HolySessionRuntime
    let displayName: String
    let fullDisplayName: String
    let primaryExecutable: String
    let executableAliases: [String]
    var extraSearchPaths: [String] = []
    var resumePrefix: [String]?
    var requiresUUIDForResume = false
    var launchesDirectly = false
    var wakeChannel: WakeChannel = .none
    var symbolName = "sparkle"
    var tint: Tint = .accent

    var isAgent: Bool { runtime != .shell }

    func resumeArguments(providerSessionID: String, executablePath: String?) -> [String]? {
        guard let resumePrefix,
              HolyRestoreCommandBuilder.isSafeProviderSessionID(providerSessionID),
              !requiresUUIDForResume || UUID(uuidString: providerSessionID) != nil else { return nil }
        return [executablePath ?? primaryExecutable] + resumePrefix + [providerSessionID]
    }
}

enum HolyRuntimeRegistry {
    static let all: [HolyRuntimeSpec] = [
        .init(runtime: .antigravity, displayName: "Antigravity", fullDisplayName: "Antigravity",
              primaryExecutable: "agy", executableAliases: ["agy"], resumePrefix: ["--conversation"],
              requiresUUIDForResume: true, launchesDirectly: true, wakeChannel: .reload),
        .init(runtime: .claude, displayName: "Claude", fullDisplayName: "Claude Code",
              primaryExecutable: "claude", executableAliases: ["claude"], resumePrefix: ["--resume"],
              wakeChannel: .inbox, symbolName: "sparkles", tint: .halo),
        .init(runtime: .codex, displayName: "Codex", fullDisplayName: "Codex",
              primaryExecutable: "codex", executableAliases: ["codex"],
              resumePrefix: HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides + ["resume"],
              wakeChannel: .reload, symbolName: "arrow.triangle.2.circlepath"),
        .init(runtime: .droid, displayName: "Droid", fullDisplayName: "Factory Droid",
              primaryExecutable: "droid", executableAliases: ["droid"],
              extraSearchPaths: [".factory/bin", ".local/bin"], resumePrefix: ["--resume"],
              launchesDirectly: true, symbolName: "cpu"),
        .init(runtime: .cursor, displayName: "Cursor", fullDisplayName: "Cursor Agent",
              primaryExecutable: "cursor-agent", executableAliases: ["cursor-agent", "agent"],
              extraSearchPaths: [".local/share/cursor-agent", ".local/bin"], resumePrefix: ["--resume"],
              launchesDirectly: true, symbolName: "cursorarrow"),
        .init(runtime: .amp, displayName: "Amp", fullDisplayName: "Amp",
              primaryExecutable: "amp", executableAliases: ["amp"],
              extraSearchPaths: [".amp/bin", ".local/bin"], resumePrefix: ["--no-ide", "threads", "continue"],
              launchesDirectly: true, symbolName: "bolt"),
        .init(runtime: .shoggoth, displayName: "Holy Shoggoth", fullDisplayName: "Holy Shoggoth",
              primaryExecutable: "holy-shoggoth", executableAliases: ["holy-shoggoth", "holy-shoggoth.py", "shoggoth"],
              extraSearchPaths: [".local/bin"], resumePrefix: ["--session"], launchesDirectly: true),
        .init(runtime: .opencode, displayName: "OpenCode", fullDisplayName: "OpenCode",
              primaryExecutable: "opencode", executableAliases: ["opencode"],
              resumePrefix: ["--standalone", "--session"], wakeChannel: .reload,
              symbolName: "curlybraces", tint: .success),
        .init(runtime: .shell, displayName: "Shell", fullDisplayName: "Shell",
              primaryExecutable: "shell", executableAliases: [], symbolName: "terminal", tint: .muted),
    ]

    private static let byRuntime = Dictionary(uniqueKeysWithValues: all.map { ($0.runtime, $0) })

    static func spec(for runtime: HolySessionRuntime) -> HolyRuntimeSpec {
        // Every enum case must have exactly one descriptor; covered by registry tests.
        byRuntime[runtime]!
    }

    static let sessionIdentityEnvironmentKeys = [
        "DROID_SESSION_ID", "FACTORY_SESSION_ID", "CURSOR_SESSION_ID", "AMP_THREAD_ID", "AMP_CURRENT_THREAD_ID",
    ]

    static func isGeneratedTitle(_ title: String) -> Bool {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.contains {
            [$0.runtime.rawValue, $0.displayName.lowercased(), $0.fullDisplayName.lowercased()]
                .contains(value) || $0.executableAliases.filter { $0 != "agent" }.contains(value)
        }
    }

    /// Only the invoked executable identifies a runtime. A generic `agent`
    /// needs Cursor's installation path; prompt arguments and prose never count.
    static func runtime(invokedCommand command: String) -> HolySessionRuntime? {
        let pattern = #"^\s*(?:exec\s+)?(?:'([^']+)'|"([^"]+)"|([^\s]+))(?:\s|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
              let range = (1...3).compactMap({ Range(match.range(at: $0), in: command) }).first else { return nil }
        let path = String(command[range])
        let executable = (path as NSString).lastPathComponent
        if executable == "agent" {
            return path.contains("/.local/share/cursor-agent/") ? .cursor : nil
        }
        return all.first { $0.executableAliases.contains(executable) }?.runtime
    }
}
