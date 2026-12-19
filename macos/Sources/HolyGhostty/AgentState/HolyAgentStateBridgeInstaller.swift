import Foundation

enum HolyAgentStateBridgeInstallationState: Equatable {
    case notInstalled
    case installed
    case needsRepair(String)
    case blocked(String)
}

enum HolyAgentStateBridgeInstallOutcome: Equatable {
    case installed
    case alreadyInstalled
}

enum HolyAgentStateBridgeInstallerError: Error, LocalizedError {
    case foreignHelper
    case foreignShoggothWrapper
    case foreignOpenCodePlugin
    case foreignAmpPlugin
    case foreignAntigravityAdapter
    case foreignCodexNotifyAdapter
    case invalidJSONObject(URL)

    var errorDescription: String? {
        switch self {
        case .foreignShoggothWrapper:
            "Holy Shoggoth wrapper path already contains a different file"
        case .foreignHelper:
            "Holy's agent-state helper path already contains a different file"
        case .foreignOpenCodePlugin:
            "OpenCode's Holy agent-state plugin path already contains a different file"
        case .foreignAmpPlugin:
            "Amp's Holy agent-state plugin path already contains a different file"
        case .foreignAntigravityAdapter:
            "Antigravity’s Holy state adapter path already contains a different file"
        case .foreignCodexNotifyAdapter:
            "Codex's Holy turn-complete adapter path already contains a different file"
        case let .invalidJSONObject(url):
            "\(url.path) is not a valid JSON object"
        }
    }
}

struct HolyAgentStateBridgePaths {
    let helperURL: URL
    let claudeSettingsURL: URL
    let codexHooksURL: URL
    let codexConfigURL: URL
    let codexNotifyAdapterURL: URL
    let openCodePluginURL: URL

    private var homeURL: URL { claudeSettingsURL.deletingLastPathComponent().deletingLastPathComponent() }
    var droidSettingsURL: URL { homeURL.appendingPathComponent(".factory/settings.json") }
    var cursorHooksURL: URL { homeURL.appendingPathComponent(".cursor/hooks.json") }
    var ampPluginURL: URL { homeURL.appendingPathComponent(".config/amp/plugins/holy-agent-state.ts") }

    var antigravityHooksURL: URL {
        claudeSettingsURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".gemini/config/hooks.json")
    }

    var antigravityAdapterURL: URL {
        HolyAgentStateBridge.antigravityAdapterURL(helperURL: helperURL)
    }
}

/// Explicit, ownership-safe installation of Holy's harness adapters.
///
/// This mutates only exact Holy-owned handlers/files, preserves unrelated JSON
/// and symlinks, and rolls each installation transaction back if a write fails.
/// A Codex notify conflict leaves independently installed runtimes enabled. Codex's
/// hook trust store is deliberately outside this installer; Codex must ask the
/// user to trust the exact commands through `/hooks`.
enum HolyAgentStateBridgeInstaller {
    /// Idempotently installs or upgrades Holy-owned lifecycle hooks for runtimes
    /// that require no native command-hash approval.
    /// Any foreign user-modified helper or hook file is left untouched without throwing.
    static func ensureAutoInstalledRuntimes(paths: HolyAgentStateBridgePaths = currentUserPaths()) {
        for runtime in ["antigravity", "claude", "opencode", "droid", "cursor", "amp"] {
            try? install(runtime: runtime, paths: paths)
        }
        upgradeExistingAlternateOwnedFiles(paths: paths)
    }

    private static func upgradeExistingAlternateOwnedFiles(
        paths: HolyAgentStateBridgePaths,
        fileManager: FileManager = .default
    ) {
        guard let altHelper = HolyAgentStateBridge.alternateHelperURL(for: paths.helperURL) else {
            return
        }
        if let existingHelper = try? contentsIfPresent(at: altHelper, fileManager: fileManager),
           HolyAgentStateBridge.isOwnedHelperScript(existingHelper) {
            upgradeOwnedExecutableIfNeeded(
                at: altHelper,
                desiredData: Data(HolyAgentStateBridge.helperScript.utf8),
                fileManager: fileManager
            )
        }
        let altAdapter = HolyAgentStateBridge.antigravityAdapterURL(helperURL: altHelper)
        if let existingAdapter = try? contentsIfPresent(at: altAdapter, fileManager: fileManager),
           HolyAgentStateBridge.isOwnedAntigravityAdapter(existingAdapter, helperURL: altHelper) {
            upgradeOwnedExecutableIfNeeded(
                at: altAdapter,
                desiredData: Data(HolyAgentStateBridge.antigravityAdapter(helperURL: altHelper).utf8),
                fileManager: fileManager
            )
        }
    }

    private static func upgradeOwnedExecutableIfNeeded(
        at url: URL,
        desiredData: Data,
        fileManager: FileManager
    ) {
        let resolved = resolvedWriteURL(url, fileManager: fileManager)
        guard fileManager.fileExists(atPath: resolved.path) else { return }
        let currentData = try? Data(contentsOf: resolved)
        let currentMode = try? fileManager.attributesOfItem(atPath: resolved.path)[.posixPermissions] as? Int
        let needsWrite = currentData != desiredData
        let needsMode = currentMode != 0o700
        guard needsWrite || needsMode else { return }
        if needsWrite {
            try? write(desiredData, to: url, permissions: 0o700, fileManager: fileManager)
        }
        if (try? fileManager.attributesOfItem(atPath: resolved.path)[.posixPermissions] as? Int) != 0o700 {
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: resolved.path)
        }
    }

    /// Repair exactly one runtime through the existing transaction and ownership
    /// checks. Shared helper bytes are common; other runtime config is not read.
    static func install(runtime: String, paths: HolyAgentStateBridgePaths) throws {
        let runtime = runtime == "gemini" ? "antigravity" : runtime
        guard ["claude", "codex", "opencode", "shoggoth", "antigravity", "droid", "cursor", "amp"].contains(runtime) else {
            throw HolyAgentStateBridgeError.malformedHookGroups("Unsupported runtime repair")
        }
        let manager = FileManager.default
        if let helper = try contentsIfPresent(at: paths.helperURL, fileManager: manager),
           !HolyAgentStateBridge.isOwnedHelperScript(helper) {
            throw HolyAgentStateBridgeInstallerError.foreignHelper
        }
        var writes: [(URL, Data, Int)] = [(paths.helperURL, Data(HolyAgentStateBridge.helperScript.utf8), 0o700)]
        if runtime == "claude" {
            let settings = try loadJSONObject(at: paths.claudeSettingsURL, fileManager: manager)
            let merged = try HolyAgentStateBridge.mergingClaudeSettings(settings, helperURL: paths.helperURL)
            writes.append((paths.claudeSettingsURL, try canonicalJSON(merged) + Data("\n".utf8), 0o600))
        } else if runtime == "codex" {
            if let adapter = try contentsIfPresent(at: paths.codexNotifyAdapterURL, fileManager: manager),
               !HolyAgentStateBridge.isOwnedCodexNotifyAdapter(adapter, helperURL: paths.helperURL) {
                throw HolyAgentStateBridgeInstallerError.foreignCodexNotifyAdapter
            }
            let hooks = try loadJSONObject(at: paths.codexHooksURL, fileManager: manager)
            let merged = try HolyAgentStateBridge.mergingCodexHooks(hooks, helperURL: paths.helperURL)
            let config = try contentsIfPresent(at: paths.codexConfigURL, fileManager: manager) ?? ""
            let mergedConfig = try HolyAgentStateBridge.mergingCodexConfiguration(config, adapterURL: paths.codexNotifyAdapterURL)
            writes += [(paths.codexHooksURL, try canonicalJSON(merged) + Data("\n".utf8), 0o600),
                       (paths.codexConfigURL, Data(mergedConfig.utf8), 0o600),
                       (paths.codexNotifyAdapterURL, Data(HolyAgentStateBridge.codexNotifyAdapter(helperURL: paths.helperURL).utf8), 0o700)]
        } else if ["droid", "cursor", "amp"].contains(runtime) {
            writes += try observerWrites(runtime: runtime, paths: paths, fileManager: manager)
        } else if runtime == "antigravity" {
            writes += try antigravityWrites(paths: paths, fileManager: manager)
        } else if runtime == "opencode" {
            if let plugin = try contentsIfPresent(at: paths.openCodePluginURL, fileManager: manager),
               !HolyAgentStateBridge.isOwnedOpenCodePlugin(plugin, helperURL: paths.helperURL) {
                throw HolyAgentStateBridgeInstallerError.foreignOpenCodePlugin
            }
            writes.append((paths.openCodePluginURL, Data(HolyAgentStateBridge.openCodePlugin(helperURL: paths.helperURL).utf8), 0o600))
        }
        if runtime == "shoggoth" {
            writes += try shoggothWrites(paths: paths, fileManager: manager)
        }
        let allCurrent = writes.allSatisfy { url, data, mode in
            let resolved = resolvedWriteURL(url, fileManager: manager)
            guard (try? Data(contentsOf: resolved)) == data else { return false }
            if mode & 0o100 != 0 {
                guard manager.isExecutableFile(atPath: resolved.path) else { return false }
                if runtime == "shoggoth" || url == paths.antigravityAdapterURL {
                    guard (try? manager.attributesOfItem(atPath: resolved.path)[.posixPermissions] as? Int) == mode else {
                        return false
                    }
                }
            }
            return true
        }
        if allCurrent { return }
        let snapshots = try writes.map { try FileSnapshot(url: resolvedWriteURL($0.0, fileManager: manager), fileManager: manager) }
        do {
            for (url, data, mode) in writes {
                let resolved = resolvedWriteURL(url, fileManager: manager)
                let needsPermissions = (mode & 0o100 != 0) && (!manager.isExecutableFile(atPath: resolved.path)
                    || ((runtime == "shoggoth" || url == paths.antigravityAdapterURL)
                        && (try? manager.attributesOfItem(atPath: resolved.path)[.posixPermissions] as? Int) != mode))
                if (try? Data(contentsOf: resolved)) != data {
                    try write(data, to: url, permissions: mode, fileManager: manager)
                }
                if needsPermissions || ((try? Data(contentsOf: resolved)) == data
                    && (runtime == "shoggoth" || url == paths.antigravityAdapterURL)
                    && (try? manager.attributesOfItem(atPath: resolved.path)[.posixPermissions] as? Int) != mode) {
                    try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: resolved.path)
                }
            }
            let helper = resolvedWriteURL(paths.helperURL, fileManager: manager)
            if !manager.isExecutableFile(atPath: helper.path) {
                let mode = (try manager.attributesOfItem(atPath: helper.path)[.posixPermissions] as? Int) ?? 0o700
                try manager.setAttributes([.posixPermissions: mode | 0o100], ofItemAtPath: helper.path)
            }
        } catch {
            for snapshot in snapshots.reversed() { try? snapshot.restore(fileManager: manager) }
            throw error
        }
    }

    /// Preserve disable/setup for existing adapters without removing the common
    /// helper or another runtime's configuration.
    static func remove(runtime: String, paths: HolyAgentStateBridgePaths) throws {
        let manager = FileManager.default
        var writes: [(URL, Data?)] = []
        switch runtime {
        case "droid", "cursor", "amp":
            writes += try observerRemovals(runtime: runtime, paths: paths, fileManager: manager)
        case "claude", "codex":
            let url = runtime == "claude" ? paths.claudeSettingsURL : paths.codexHooksURL
            var object = try loadJSONObject(at: url, fileManager: manager)
            removeOwnedHooks(from: &object, helperURL: paths.helperURL, source: runtime)
            if manager.fileExists(atPath: url.path) { writes.append((url, try canonicalJSON(object) + Data("\n".utf8))) }
            if runtime == "codex" {
                let config = try contentsIfPresent(at: paths.codexConfigURL, fileManager: manager) ?? ""
                let removed = try HolyAgentStateBridge.removingCodexConfiguration(config, adapterURL: paths.codexNotifyAdapterURL)
                if removed != config { writes.append((paths.codexConfigURL, Data(removed.utf8))) }
                if let adapter = try contentsIfPresent(at: paths.codexNotifyAdapterURL, fileManager: manager),
                   HolyAgentStateBridge.isOwnedCodexNotifyAdapter(adapter, helperURL: paths.helperURL) {
                    writes.append((paths.codexNotifyAdapterURL, nil))
                }
            }
        case "antigravity", "gemini":
            writes += try antigravityRemovals(paths: paths, fileManager: manager)
        case "shoggoth":
            writes += try shoggothWrites(paths: paths, fileManager: manager).compactMap { url, _, _ in
                manager.fileExists(atPath: url.path) ? (url, nil) : nil
            }
        case "opencode":
            if let plugin = try contentsIfPresent(at: paths.openCodePluginURL, fileManager: manager),
               HolyAgentStateBridge.isOwnedOpenCodePlugin(plugin, helperURL: paths.helperURL) {
                writes.append((paths.openCodePluginURL, nil))
            }
        default:
            throw HolyAgentStateBridgeError.malformedHookGroups("Unsupported runtime removal")
        }
        let snapshots = try writes.map { try FileSnapshot(url: resolvedWriteURL($0.0, fileManager: manager), fileManager: manager) }
        do {
            for (url, data) in writes {
                if let data { try write(data, to: url, permissions: 0o600, fileManager: manager) } else {
                    try manager.removeItem(at: resolvedWriteURL(url, fileManager: manager))
                }
            }
        } catch {
            for snapshot in snapshots.reversed() { try? snapshot.restore(fileManager: manager) }
            throw error
        }
    }

    private static let observerRuntimes = ["droid", "cursor", "amp"]

    private static func observerWrites(runtime: String, paths: HolyAgentStateBridgePaths,
                                       fileManager: FileManager) throws -> [(URL, Data, Int)] {
        if runtime == "amp" {
            if let plugin = try contentsIfPresent(at: paths.ampPluginURL, fileManager: fileManager),
               !HolyAgentStateBridge.isOwnedAmpPlugin(plugin, helperURL: paths.helperURL) {
                throw HolyAgentStateBridgeInstallerError.foreignAmpPlugin
            }
            return [(paths.ampPluginURL, Data(HolyAgentStateBridge.ampPlugin(helperURL: paths.helperURL).utf8), 0o600)]
        }
        let url = runtime == "droid" ? paths.droidSettingsURL : paths.cursorHooksURL
        let existing = try loadJSONObject(at: url, fileManager: fileManager)
        let merged = try runtime == "droid"
            ? HolyAgentStateBridge.mergingDroidSettings(existing, helperURL: paths.helperURL)
            : HolyAgentStateBridge.mergingCursorHooks(existing, helperURL: paths.helperURL)
        return [(url, try canonicalJSON(merged) + Data("\n".utf8), 0o600)]
    }

    private static func observerRemovals(runtime: String, paths: HolyAgentStateBridgePaths,
                                         fileManager: FileManager) throws -> [(URL, Data?)] {
        if runtime == "amp" {
            guard let plugin = try contentsIfPresent(at: paths.ampPluginURL, fileManager: fileManager) else { return [] }
            guard HolyAgentStateBridge.isOwnedAmpPlugin(plugin, helperURL: paths.helperURL) else {
                throw HolyAgentStateBridgeInstallerError.foreignAmpPlugin
            }
            return [(paths.ampPluginURL, nil)]
        }
        let url = runtime == "droid" ? paths.droidSettingsURL : paths.cursorHooksURL
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        let existing = try loadJSONObject(at: url, fileManager: fileManager)
        let removed = try runtime == "droid"
            ? HolyAgentStateBridge.mergingDroidSettings(existing, helperURL: paths.helperURL, removing: true)
            : HolyAgentStateBridge.mergingCursorHooks(existing, helperURL: paths.helperURL, removing: true)
        return [(url, try canonicalJSON(removed) + Data("\n".utf8))]
    }

    private static func antigravityWrites(
        paths: HolyAgentStateBridgePaths, fileManager: FileManager
    ) throws -> [(URL, Data, Int)] {
        if let adapter = try contentsIfPresent(at: paths.antigravityAdapterURL, fileManager: fileManager),
           !HolyAgentStateBridge.isOwnedAntigravityAdapter(adapter, helperURL: paths.helperURL) {
            throw HolyAgentStateBridgeInstallerError.foreignAntigravityAdapter
        }
        let hooks = try loadJSONObject(at: paths.antigravityHooksURL, fileManager: fileManager)
        let merged = try HolyAgentStateBridge.mergingAntigravityHooks(hooks, helperURL: paths.helperURL)
        return [(paths.antigravityHooksURL, try canonicalJSON(merged) + Data("\n".utf8), 0o600),
                (paths.antigravityAdapterURL, Data(HolyAgentStateBridge.antigravityAdapter(helperURL: paths.helperURL).utf8), 0o700)]
    }

    private static func antigravityRemovals(
        paths: HolyAgentStateBridgePaths, fileManager: FileManager
    ) throws -> [(URL, Data?)] {
        var writes: [(URL, Data?)] = []
        if fileManager.fileExists(atPath: paths.antigravityHooksURL.path) {
            let hooks = try loadJSONObject(at: paths.antigravityHooksURL, fileManager: fileManager)
            let removed = try HolyAgentStateBridge.mergingAntigravityHooks(hooks, helperURL: paths.helperURL, removing: true)
            writes.append((paths.antigravityHooksURL, try canonicalJSON(removed) + Data("\n".utf8)))
        }
        if let adapter = try contentsIfPresent(at: paths.antigravityAdapterURL, fileManager: fileManager),
           HolyAgentStateBridge.isOwnedAntigravityAdapter(adapter, helperURL: paths.helperURL) {
            writes.append((paths.antigravityAdapterURL, nil))
        }
        return writes
    }

    private static func shoggothWrites(
        paths: HolyAgentStateBridgePaths, fileManager: FileManager
    ) throws -> [(URL, Data, Int)] {
        let home = paths.claudeSettingsURL.deletingLastPathComponent().deletingLastPathComponent()
        return try HolyAgentStateBridge.shoggothFiles(helperURL: paths.helperURL,
            resourceDirectory: Bundle.main.resourceURL?.path).sorted { $0.key < $1.key }.map { path, content in
            let url = home.appendingPathComponent(path)
            if let existing = try contentsIfPresent(at: url, fileManager: fileManager), existing != content {
                let lines = existing.split(separator: "\n", omittingEmptySubsequences: false)
                guard lines.count > 1, lines[0] == "#!/bin/sh",
                      lines[1].hasPrefix(HolyAgentStateBridge.shoggothOwnershipMarkerPrefix),
                      let generation = Int(lines[1].dropFirst(HolyAgentStateBridge.shoggothOwnershipMarkerPrefix.count)),
                      (1..<HolyAgentStateBridge.generationVersion).contains(generation) else {
                    throw HolyAgentStateBridgeInstallerError.foreignShoggothWrapper
                }
            }
            return (url, Data(content.utf8), 0o700)
        }
    }

    static func currentUserInstallationState() -> HolyAgentStateBridgeInstallationState {
        do {
            return try installationState(paths: currentUserPaths())
        } catch {
            return .blocked(error.localizedDescription)
        }
    }

    @discardableResult
    static func installForCurrentUser() -> HolyAgentStateBridgeInstallOutcome? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return nil
        }
        do {
            return try install(paths: currentUserPaths())
        } catch {
            AppDelegate.logger.error(
                "Holy agent-state bridge installation failed: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    @discardableResult
    static func removeForCurrentUser() -> Bool {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return false
        }
        do {
            try remove(paths: currentUserPaths())
            return true
        } catch {
            AppDelegate.logger.error(
                "Holy agent-state bridge removal failed: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    static func installationState(
        paths: HolyAgentStateBridgePaths,
        fileManager: FileManager = .default
    ) throws -> HolyAgentStateBridgeInstallationState {
        let helper = try contentsIfPresent(at: paths.helperURL, fileManager: fileManager)
        let plugin = try contentsIfPresent(at: paths.openCodePluginURL, fileManager: fileManager)
        let adapter = try contentsIfPresent(at: paths.codexNotifyAdapterURL, fileManager: fileManager)

        if let helper,
           !HolyAgentStateBridge.isOwnedHelperScript(helper) {
            return .blocked(HolyAgentStateBridgeInstallerError.foreignHelper.localizedDescription)
        }
        if let plugin,
           !HolyAgentStateBridge.isOwnedOpenCodePlugin(plugin, helperURL: paths.helperURL) {
            return .blocked(HolyAgentStateBridgeInstallerError.foreignOpenCodePlugin.localizedDescription)
        }
        if let adapter,
            !HolyAgentStateBridge.isOwnedCodexNotifyAdapter(adapter, helperURL: paths.helperURL) {
            return .blocked(HolyAgentStateBridgeInstallerError.foreignCodexNotifyAdapter.localizedDescription)
        }

        let codexConfig = try contentsIfPresent(at: paths.codexConfigURL, fileManager: fileManager) ?? ""
        let desiredCodexConfig: String
        do {
            desiredCodexConfig = try HolyAgentStateBridge.mergingCodexConfiguration(
                codexConfig,
                adapterURL: paths.codexNotifyAdapterURL
            )
        } catch {
            return .blocked(error.localizedDescription)
        }

        let claude = try loadJSONObject(at: paths.claudeSettingsURL, fileManager: fileManager)
        let codex = try loadJSONObject(at: paths.codexHooksURL, fileManager: fileManager)
        let desiredClaude = try HolyAgentStateBridge.mergingClaudeSettings(
            claude,
            helperURL: paths.helperURL
        )
        let desiredCodex = try HolyAgentStateBridge.mergingCodexHooks(
            codex,
            helperURL: paths.helperURL
        )
        let shoggoth = try shoggothWrites(paths: paths, fileManager: fileManager)
        let shoggothCurrent = shoggoth.allSatisfy { url, data, _ in
            (try? Data(contentsOf: url)) == data && fileManager.isExecutableFile(atPath: url.path)
        }
        let antigravity: [(URL, Data, Int)]
        do {
            antigravity = try antigravityWrites(paths: paths, fileManager: fileManager)
        } catch {
            return .blocked(error.localizedDescription)
        }
        let antigravityCurrent = antigravity.allSatisfy { url, data, mode in
            (try? Data(contentsOf: url)) == data && (url != paths.antigravityAdapterURL
                || (try? fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) == mode)
        }
        let observers: [(URL, Data, Int)]
        do {
            observers = try observerRuntimes.flatMap { try observerWrites(runtime: $0, paths: paths, fileManager: fileManager) }
        } catch {
            return .blocked(error.localizedDescription)
        }
        let observersCurrent = observers.allSatisfy { url, data, _ in
            if url == paths.ampPluginURL { return (try? Data(contentsOf: url)) == data }
            // Python and Foundation format JSON differently. Configuration
            // equality is structural; generated executable/plugin bytes are exact.
            guard let current = try? loadJSONObject(at: url, fileManager: fileManager),
                  let canonical = try? canonicalJSON(current) else { return false }
            return canonical + Data("\n".utf8) == data
        }
        let filesAreCurrent = observersCurrent && antigravityCurrent && shoggothCurrent && helper == HolyAgentStateBridge.helperScript
            && plugin == HolyAgentStateBridge.openCodePlugin(helperURL: paths.helperURL)
            && adapter == HolyAgentStateBridge.codexNotifyAdapter(helperURL: paths.helperURL)
        let claudeHooksAreCurrent = try canonicalJSON(claude) == canonicalJSON(desiredClaude)
        let codexHooksAreCurrent = try canonicalJSON(codex) == canonicalJSON(desiredCodex)
        if filesAreCurrent,
           claudeHooksAreCurrent,
           codexHooksAreCurrent,
           codexConfig == desiredCodexConfig {
            return .installed
        }

        let antigravityHooks = try loadJSONObject(at: paths.antigravityHooksURL, fileManager: fileManager)
        let hasOwnedFootprint = fileManager.fileExists(atPath: paths.antigravityAdapterURL.path)
            || antigravityHooks["holy-ghostty"] != nil
            || helper != nil
            || plugin != nil
            || adapter != nil
            || containsOwnedHooks(
                in: claude,
                helperURL: paths.helperURL,
                source: HolyAgentStateSource.claude
            )
            || containsOwnedHooks(
                in: codex,
                helperURL: paths.helperURL,
                source: HolyAgentStateSource.codex
            )
        if hasOwnedFootprint {
            return .needsRepair("Holy's agent-state bridge files or hooks are out of date")
        }
        return .notInstalled
    }

    static func install(
        paths: HolyAgentStateBridgePaths,
        fileManager: FileManager = .default
    ) throws -> HolyAgentStateBridgeInstallOutcome {
        if try installationState(paths: paths, fileManager: fileManager) == .installed {
            return .alreadyInstalled
        }
        if let helper = try contentsIfPresent(at: paths.helperURL, fileManager: fileManager),
           !HolyAgentStateBridge.isOwnedHelperScript(helper) {
            throw HolyAgentStateBridgeInstallerError.foreignHelper
        }
        if let plugin = try contentsIfPresent(at: paths.openCodePluginURL, fileManager: fileManager),
           !HolyAgentStateBridge.isOwnedOpenCodePlugin(plugin, helperURL: paths.helperURL) {
            throw HolyAgentStateBridgeInstallerError.foreignOpenCodePlugin
        }
        if let adapter = try contentsIfPresent(at: paths.codexNotifyAdapterURL, fileManager: fileManager),
           !HolyAgentStateBridge.isOwnedCodexNotifyAdapter(adapter, helperURL: paths.helperURL) {
            throw HolyAgentStateBridgeInstallerError.foreignCodexNotifyAdapter
        }

        let codexConfig = try contentsIfPresent(at: paths.codexConfigURL, fileManager: fileManager) ?? ""
        let desiredCodexConfig: String
        do {
            desiredCodexConfig = try HolyAgentStateBridge.mergingCodexConfiguration(
                codexConfig,
                adapterURL: paths.codexNotifyAdapterURL
            )
        } catch let conflict as HolyCodexNotifyConfigurationError {
            // The all-runtime setup action must finish independent installations
            // before reporting the notify conflict. Each runtime retains its own
            // ownership checks and rollback; Codex's native trust is never edited.
            ensureAutoInstalledRuntimes(paths: paths)
            try? install(runtime: "shoggoth", paths: paths)
            if let codex = try? loadJSONObject(at: paths.codexHooksURL, fileManager: fileManager),
               let desiredCodex = try? HolyAgentStateBridge.mergingCodexHooks(codex, helperURL: paths.helperURL) {
                let snapshot = try FileSnapshot(
                    url: resolvedWriteURL(paths.codexHooksURL, fileManager: fileManager), fileManager: fileManager
                )
                do {
                    try writeJSON(desiredCodex, to: paths.codexHooksURL, fileManager: fileManager)
                } catch {
                    try? snapshot.restore(fileManager: fileManager)
                    throw error
                }
            }
            throw conflict
        }

        let claude = try loadJSONObject(at: paths.claudeSettingsURL, fileManager: fileManager)
        let codex = try loadJSONObject(at: paths.codexHooksURL, fileManager: fileManager)
        let desiredClaude = try HolyAgentStateBridge.mergingClaudeSettings(
            claude,
            helperURL: paths.helperURL
        )
        let desiredCodex = try HolyAgentStateBridge.mergingCodexHooks(
            codex,
            helperURL: paths.helperURL
        )
        let shoggoth = try shoggothWrites(paths: paths, fileManager: fileManager)
        let antigravity = try antigravityWrites(paths: paths, fileManager: fileManager)
        let observers = try observerRuntimes.flatMap { try observerWrites(runtime: $0, paths: paths, fileManager: fileManager) }
        let writeURLs = [
            paths.helperURL,
            paths.claudeSettingsURL,
            paths.codexHooksURL,
            paths.codexConfigURL,
            paths.codexNotifyAdapterURL,
            paths.openCodePluginURL,
        ] + shoggoth.map { $0.0 } + antigravity.map { $0.0 } + observers.map { $0.0 }
        let snapshots = try writeURLs.map {
            try FileSnapshot(url: resolvedWriteURL($0, fileManager: fileManager), fileManager: fileManager)
        }

        do {
            for (url, data, mode) in shoggoth + antigravity + observers {
                try write(data, to: url, permissions: mode, fileManager: fileManager)
                if url != paths.antigravityHooksURL {
                    try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: resolvedWriteURL(url, fileManager: fileManager).path)
                }
            }
            try write(
                Data(HolyAgentStateBridge.helperScript.utf8),
                to: paths.helperURL,
                permissions: 0o700,
                fileManager: fileManager
            )
            try writeJSON(desiredClaude, to: paths.claudeSettingsURL, fileManager: fileManager)
            try writeJSON(desiredCodex, to: paths.codexHooksURL, fileManager: fileManager)
            try write(
                Data(desiredCodexConfig.utf8),
                to: paths.codexConfigURL,
                permissions: 0o600,
                fileManager: fileManager
            )
            try write(
                Data(HolyAgentStateBridge.codexNotifyAdapter(helperURL: paths.helperURL).utf8),
                to: paths.codexNotifyAdapterURL,
                permissions: 0o700,
                fileManager: fileManager
            )
            try write(
                Data(HolyAgentStateBridge.openCodePlugin(helperURL: paths.helperURL).utf8),
                to: paths.openCodePluginURL,
                permissions: 0o600,
                fileManager: fileManager
            )
        } catch {
            for snapshot in snapshots.reversed() {
                try? snapshot.restore(fileManager: fileManager)
            }
            throw error
        }
        return .installed
    }

    static func remove(
        paths: HolyAgentStateBridgePaths,
        fileManager: FileManager = .default
    ) throws {
        let shoggoth = try shoggothWrites(paths: paths, fileManager: fileManager)
        let antigravity = try antigravityRemovals(paths: paths, fileManager: fileManager)
        let observers = try observerRuntimes.flatMap { try observerRemovals(runtime: $0, paths: paths, fileManager: fileManager) }
        let touchedURLs = [
            paths.helperURL,
            paths.claudeSettingsURL,
            paths.codexHooksURL,
            paths.codexConfigURL,
            paths.codexNotifyAdapterURL,
            paths.openCodePluginURL,
        ] + shoggoth.map { $0.0 } + antigravity.map { $0.0 } + observers.map { $0.0 }
        let snapshots = try touchedURLs.map {
            try FileSnapshot(url: resolvedWriteURL($0, fileManager: fileManager), fileManager: fileManager)
        }
        var claude = try loadJSONObject(at: paths.claudeSettingsURL, fileManager: fileManager)
        var codex = try loadJSONObject(at: paths.codexHooksURL, fileManager: fileManager)
        let codexConfig = try contentsIfPresent(at: paths.codexConfigURL, fileManager: fileManager) ?? ""
        let desiredCodexConfig = try HolyAgentStateBridge.removingCodexConfiguration(
            codexConfig,
            adapterURL: paths.codexNotifyAdapterURL
        )
        removeOwnedHooks(
            from: &claude,
            helperURL: paths.helperURL,
            source: HolyAgentStateSource.claude
        )
        removeOwnedHooks(
            from: &codex,
            helperURL: paths.helperURL,
            source: HolyAgentStateSource.codex
        )
        do {
            for (url, data) in antigravity + observers {
                if let data { try write(data, to: url, permissions: 0o600, fileManager: fileManager) } else {
                    try fileManager.removeItem(at: resolvedWriteURL(url, fileManager: fileManager))
                }
            }
            for (url, _, _) in shoggoth where fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: resolvedWriteURL(url, fileManager: fileManager))
            }
            try writeJSON(claude, to: paths.claudeSettingsURL, fileManager: fileManager)
            try writeJSON(codex, to: paths.codexHooksURL, fileManager: fileManager)
            if codexConfig != desiredCodexConfig {
                if desiredCodexConfig.isEmpty {
                    let resolved = resolvedWriteURL(paths.codexConfigURL, fileManager: fileManager)
                    if fileManager.fileExists(atPath: resolved.path) {
                        try fileManager.removeItem(at: resolved)
                    }
                } else {
                    try write(
                        Data(desiredCodexConfig.utf8),
                        to: paths.codexConfigURL,
                        permissions: 0o600,
                        fileManager: fileManager
                    )
                }
            }

            if let adapter = try contentsIfPresent(at: paths.codexNotifyAdapterURL, fileManager: fileManager),
               HolyAgentStateBridge.isOwnedCodexNotifyAdapter(adapter, helperURL: paths.helperURL) {
                try fileManager.removeItem(
                    at: resolvedWriteURL(paths.codexNotifyAdapterURL, fileManager: fileManager)
                )
            }

            if let plugin = try contentsIfPresent(at: paths.openCodePluginURL, fileManager: fileManager),
               HolyAgentStateBridge.isOwnedOpenCodePlugin(plugin, helperURL: paths.helperURL) {
                try fileManager.removeItem(at: resolvedWriteURL(paths.openCodePluginURL, fileManager: fileManager))
            }
            if let helper = try contentsIfPresent(at: paths.helperURL, fileManager: fileManager),
               HolyAgentStateBridge.isOwnedHelperScript(helper) {
                try fileManager.removeItem(at: resolvedWriteURL(paths.helperURL, fileManager: fileManager))
            }
        } catch {
            for snapshot in snapshots.reversed() {
                try? snapshot.restore(fileManager: fileManager)
            }
            throw error
        }
    }

    private static func removeOwnedHooks(
        from root: inout [String: Any],
        helperURL: URL,
        source: String
    ) {
        guard var hooks = root["hooks"] as? [String: Any] else { return }
        for event in hooks.keys {
            guard let groups = hooks[event] as? [[String: Any]] else { continue }
            let retainedGroups = groups.compactMap { group -> [String: Any]? in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return group }
                let retainedHandlers = handlers.filter { handler in
                    guard let command = handler["command"] as? String else { return true }
                    return !HolyAgentStateBridge.isOwnedHookCommand(
                        command,
                        helperURL: helperURL,
                        source: source
                    ) && !HolyAgentStateBridge.isOwnedWatcherHookCommand(command)
                }
                guard !retainedHandlers.isEmpty else { return nil }
                var retained = group
                retained["hooks"] = retainedHandlers
                return retained
            }
            if retainedGroups.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = retainedGroups
            }
        }
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }
    }

    private static func containsOwnedHooks(
        in root: [String: Any],
        helperURL: URL,
        source: String
    ) -> Bool {
        guard let hooks = root["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { value in
            guard let groups = value as? [[String: Any]] else { return false }
            return groups.contains { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
                return handlers.contains { handler in
                    guard let command = handler["command"] as? String else { return false }
                    return HolyAgentStateBridge.isOwnedHookCommand(
                        command,
                        helperURL: helperURL,
                        source: source
                    ) || HolyAgentStateBridge.isOwnedWatcherHookCommand(command)
                }
            }
        }
    }

    static func currentUserPaths(fileManager: FileManager = .default) -> HolyAgentStateBridgePaths {
        let home = fileManager.homeDirectoryForCurrentUser
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let helper = support
            .appendingPathComponent("Holy Ghostty", isDirectory: true)
            .appendingPathComponent("agent-state-hook.sh")
        return .init(
            helperURL: helper,
            claudeSettingsURL: home
                .appendingPathComponent(".claude", isDirectory: true)
                .appendingPathComponent("settings.json"),
            codexHooksURL: home
                .appendingPathComponent(".codex", isDirectory: true)
                .appendingPathComponent("hooks.json"),
            codexConfigURL: home
                .appendingPathComponent(".codex", isDirectory: true)
                .appendingPathComponent("config.toml"),
            codexNotifyAdapterURL: support
                .appendingPathComponent("Holy Ghostty", isDirectory: true)
                .appendingPathComponent(HolyAgentStateBridge.codexNotifyAdapterFileName),
            openCodePluginURL: home
                .appendingPathComponent(".config/opencode/plugins", isDirectory: true)
                .appendingPathComponent(HolyAgentStateBridge.openCodePluginFileName)
        )
    }

    private static func loadJSONObject(
        at url: URL,
        fileManager: FileManager
    ) throws -> [String: Any] {
        let readURL = resolvedWriteURL(url, fileManager: fileManager)
        guard fileManager.fileExists(atPath: readURL.path) else { return [:] }
        let data = try Data(contentsOf: readURL)
        guard !data.isEmpty else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HolyAgentStateBridgeInstallerError.invalidJSONObject(url)
        }
        return object
    }

    private static func contentsIfPresent(
        at url: URL,
        fileManager: FileManager
    ) throws -> String? {
        let readURL = resolvedWriteURL(url, fileManager: fileManager)
        guard fileManager.fileExists(atPath: readURL.path) else { return nil }
        return try String(contentsOf: readURL, encoding: .utf8)
    }

    private static func writeJSON(
        _ value: [String: Any],
        to url: URL,
        fileManager: FileManager
    ) throws {
        let data = try canonicalJSON(value) + Data("\n".utf8)
        try write(data, to: url, permissions: 0o600, fileManager: fileManager)
    }

    private static func canonicalJSON(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    }

    private static func write(
        _ data: Data,
        to url: URL,
        permissions: Int,
        fileManager: FileManager
    ) throws {
        let writeURL = resolvedWriteURL(url, fileManager: fileManager)
        let existingPermissions = try? fileManager.attributesOfItem(atPath: writeURL.path)[.posixPermissions]
        try fileManager.createDirectory(
            at: writeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: writeURL, options: .atomic)
        try fileManager.setAttributes(
            [.posixPermissions: existingPermissions ?? permissions],
            ofItemAtPath: writeURL.path
        )
    }

    private static func resolvedWriteURL(_ url: URL, fileManager: FileManager) -> URL {
        if let destination = try? fileManager.destinationOfSymbolicLink(atPath: url.path) {
            return URL(
                fileURLWithPath: destination,
                relativeTo: url.deletingLastPathComponent()
            )
            .standardizedFileURL
            .resolvingSymlinksInPath()
        }
        return url.resolvingSymlinksInPath()
    }

    private struct FileSnapshot {
        let url: URL
        let data: Data?
        let permissions: Any?

        init(url: URL, fileManager: FileManager) throws {
            self.url = url
            if fileManager.fileExists(atPath: url.path) {
                data = try Data(contentsOf: url)
                permissions = try? fileManager.attributesOfItem(atPath: url.path)[.posixPermissions]
            } else {
                data = nil
                permissions = nil
            }
        }

        func restore(fileManager: FileManager) throws {
            if let data {
                try fileManager.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: url, options: .atomic)
                if let permissions {
                    try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
                }
            } else if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
    }
}
