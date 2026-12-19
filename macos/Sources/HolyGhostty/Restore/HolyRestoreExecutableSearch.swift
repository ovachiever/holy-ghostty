import Foundation

/// Where a provider executable was found, and therefore whether the restored
/// pane may invoke it by bare name.
///
/// The distinction is the whole point. Only the tmux server's own PATH is the
/// PATH the restored command actually runs under; every other layer proves the
/// binary exists somewhere the runtime may not look, so those hits must be
/// pinned into argv as an absolute path. A preflight pass can then never
/// precede a runtime "command not found".
enum HolyRestoreExecutableDiscovery: Equatable, Sendable {
    /// Found on the live tmux server's global PATH. That PATH *is* the
    /// runtime's PATH, so the bare name resolves in the pane.
    case tmuxServerPath(String)
    /// Found in a known tool directory (a version manager, a self-installer)
    /// that the runtime's PATH may not carry. argv must pin the path.
    case wellKnownDirectory(String)
    /// Found by a login-shell `command -v`, whose PATH is the app's, not the
    /// pane's; `.zshrc` never ran for either. argv must pin the path.
    case loginShell(String)
    /// Every layer missed.
    case missing

    /// The absolute path discovery settled on, or nil when nothing was found.
    var absolutePath: String? {
        switch self {
        case let .tmuxServerPath(path), let .wellKnownDirectory(path), let .loginShell(path):
            return path
        case .missing:
            return nil
        }
    }

    var isFound: Bool { absolutePath != nil }

    /// The argv[0] override the command builder must use, or nil when the bare
    /// name is safe. Nil for `.tmuxServerPath` (the runtime PATH already
    /// resolves it) and for `.missing` (there is nothing to pin).
    var pinnedArgvPath: String? {
        switch self {
        case .tmuxServerPath, .missing:
            return nil
        case let .wellKnownDirectory(path), let .loginShell(path):
            return path
        }
    }
}

/// The pure half of executable discovery: candidate construction, PATH
/// splitting, and nvm version ordering, all free of the filesystem so the
/// layering law can be tested exactly.
enum HolyRestoreExecutableSearch {
    /// A generic `agent` on PATH is not enough to identify Cursor. Its resolved
    /// installer path must belong to Cursor before Restore may pin the alias.
    static func isCursorAlias(resolvedPath: String, home: String) -> Bool {
        resolvedPath.hasPrefix("\(home)/.local/share/cursor-agent/")
            && ["agent", "cursor-agent"].contains((resolvedPath as NSString).lastPathComponent)
    }
    /// Names come from `HolySessionRuntime` raw values, but this string lands
    /// inside a login-shell command line, so stay defensive.
    static func isSafeExecutableName(_ name: String) -> Bool {
        name.range(of: "^[a-z0-9-]{1,32}$", options: .regularExpression) != nil
    }

    /// The first directory of a colon-separated PATH that holds an executable
    /// `name`, rendered as an absolute path. Empty entries mean "the current
    /// directory" to a POSIX shell. Restore refuses to honor that: a relative
    /// hit is never worth baking into a restored command.
    static func resolve(
        name: String,
        inSearchPath searchPath: String,
        isExecutable: (String) -> Bool
    ) -> String? {
        guard isSafeExecutableName(name) else { return nil }
        for directory in searchPath.split(separator: ":", omittingEmptySubsequences: true) {
            let directory = String(directory)
            guard directory.hasPrefix("/") else { continue }
            let candidate = directory.hasSuffix("/")
                ? "\(directory)\(name)"
                : "\(directory)/\(name)"
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }

    /// Install locations of the managers that only initialize in `.zshrc`,
    /// which no login shell and no Dock launch ever sources; listed before
    /// the system directories, because a name still missing from the tmux
    /// server's PATH by this point is precisely the kind these managers own.
    /// Each entry names the real installer that produces it; extend only with
    /// a concrete sighting.
    static func wellKnownCandidates(
        name: String,
        home: String,
        nvmVersionDirectoryNames: [String],
        cursorVersionDirectoryNames: [String] = []
    ) -> [String] {
        var candidates = nvmVersionDirectoriesNewestFirst(nvmVersionDirectoryNames).map {
            "\(home)/.nvm/versions/node/\($0)/bin/\(name)"  // nvm, newest version first
        }
        candidates += [
            "\(home)/.volta/bin/\(name)",       // volta shims
            "\(home)/.bun/bin/\(name)",         // bun global installs
            "\(home)/.opencode/bin/\(name)",    // opencode self-installer
            "\(home)/.pyenv/shims/\(name)",     // pyenv
            "\(home)/.local/bin/\(name)",       // pipx / uv / user installs
            "/opt/homebrew/bin/\(name)",        // homebrew (Apple Silicon)
            "/usr/local/bin/\(name)",           // homebrew (Intel) / manual
            "\(home)/.npm-global/bin/\(name)",  // npm custom prefix
            "\(home)/.npm/bin/\(name)",         // npm user prefix
        ]
        if let spec = HolyRuntimeRegistry.all.first(where: { $0.primaryExecutable == name }) {
            candidates.insert(contentsOf: spec.extraSearchPaths.map { "\(home)/\($0)/\(name)" }, at: 0)
        }
        if name == "cursor-agent" {
            let versions = cursorVersionDirectoryNames.filter {
                $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
            }.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            candidates.insert(contentsOf: versions.flatMap {
                ["\(home)/.local/share/cursor-agent/versions/\($0)/cursor-agent",
                 "\(home)/.local/share/cursor-agent/versions/\($0)/agent"]
            }, at: 0)
        }
        if name == "holy-shoggoth" {
            if let resources = Bundle.main.resourceURL {
                candidates.append(resources.appendingPathComponent("holy-shoggoth.py").path)
            }
            candidates.append("/Applications/Holy Ghostty.app/Contents/Resources/holy-shoggoth.py")
        }
        return candidates
    }

    /// nvm keeps one bin directory per node version and chooses between them
    /// in `.zshrc`. Every version is searched, newest first: a tool installed
    /// under an older node stays invisible if only the newest is probed, which
    /// is exactly how `codex` under v22.16.0 hid behind an empty v24.19.0.
    /// Newest wins only among versions that actually carry the binary.
    static func nvmVersionDirectoriesNewestFirst(_ entries: [String]) -> [String] {
        entries
            .compactMap { entry -> (components: [Int], name: String)? in
                guard entry.hasPrefix("v") else { return nil }
                let numbers = entry.dropFirst().split(separator: ".").compactMap { Int($0) }
                guard !numbers.isEmpty else { return nil }
                return (numbers, entry)
            }
            .sorted { $1.components.lexicographicallyPrecedes($0.components) }
            .map(\.name)
    }
}

/// One local host discovery contract for Setup, Settings, Board and dispatch.
/// Run inside a zsh login shell. Every hit is an executable absolute file path.
enum HolyHostToolchain {
    static func resolutionScript(name: String) -> String {
        guard HolyRestoreExecutableSearch.isSafeExecutableName(name) else { return "false" }
        let candidates = HolyRestoreExecutableSearch.wellKnownCandidates(
            name: name, home: "$HOME", nvmVersionDirectoryNames: []
        ).map { candidate in
            if candidate.hasPrefix("$HOME/") {
                return "\"$HOME\"" + quote(String(candidate.dropFirst(5)))
            }
            return quote(candidate)
        }.joined(separator: " ")
        let breadcrumb = name == "agent-do" ? #"""
          if [[ -r "$HOME/.agent-do/install-path" ]]; then
            holy_tool_dir=$(<"$HOME/.agent-do/install-path")
            holy_tool_dir="${holy_tool_dir#"${holy_tool_dir%%[![:space:]]*}"}"
            holy_tool_dir="${holy_tool_dir%"${holy_tool_dir##*[![:space:]]}"}"
            holy_tool_path="$holy_tool_dir/agent-do"
            if [[ "$holy_tool_dir" == /* && -f "$holy_tool_path" && -x "$holy_tool_path" ]]; then
              printf '%s\n' "$holy_tool_path"
              return 0
            fi
          fi
        """# : ""
        let cursorCandidates = name == "cursor-agent"
            ? #""$HOME"/.local/share/cursor-agent/versions/*/cursor-agent(NnOn) "$HOME"/.local/share/cursor-agent/versions/*/agent(NnOn)"#
            : ""
        let cursorAlias = name == "cursor-agent" ? #"""
          holy_tool_path=$(command -v agent 2>/dev/null)
          if [[ "$holy_tool_path" == /* && -f "$holy_tool_path" && -x "$holy_tool_path" && "${holy_tool_path:A}" == "$HOME"/.local/share/cursor-agent/* ]]; then
            printf '%s\n' "$holy_tool_path"
            return 0
          fi
          holy_tool_path="$HOME/.local/bin/agent"
          if [[ -f "$holy_tool_path" && -x "$holy_tool_path" && "${holy_tool_path:A}" == "$HOME"/.local/share/cursor-agent/* ]]; then
            printf '%s\n' "$holy_tool_path"
            return 0
          fi
        """# : ""
        return """
        holy_resolve_tool() {
          local holy_tool_path holy_tool_dir
          holy_tool_path=$(command -v \(name) 2>/dev/null)
          if [[ "$holy_tool_path" == /* && -f "$holy_tool_path" && -x "$holy_tool_path" ]]; then
            printf '%s\\n' "$holy_tool_path"
            return 0
          fi
        \(breadcrumb)
        \(cursorAlias)
          for holy_tool_path in "$HOME"/.nvm/versions/node/v*/bin/\(name)(NnOn) \(cursorCandidates) \(candidates); do
            if [[ -f "$holy_tool_path" && -x "$holy_tool_path" ]]; then
              printf '%s\\n' "$holy_tool_path"
              return 0
            fi
          done
          return 1
        }
        holy_resolve_tool
        """
    }

    static func probeScript(name: String, outputPrefix: String) -> String {
        """
        holy_tool_result=$(\(resolutionScript(name: name))) || exit 1
        printf '%s%s\\n' \(quote(outputPrefix)) "$holy_tool_result"
        """
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
