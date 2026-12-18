import Foundation
import Testing
@testable import Ghostty

struct HolyAgentStateBridgeInstallerTests {
    @Test func antigravityInstallUpgradeAndRemovalPreserveOtherGroups() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let foreign: [String: Any] = ["agent-do": ["Stop": [["command": "keep-agent-do"]]],
            "personal-hooks": ["enabled": false, "PreInvocation": [["command": "keep-personal"]]]]
        var original = foreign
        original["holy-and-agent-do"] = ["enabled": false, "SessionStart": [["command": "python3 /old/gemini-hook-bridge.py"]]]
        try fixture.writeJSON(original, to: fixture.paths.antigravityHooksURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: fixture.paths.antigravityHooksURL.path)
        try HolyAgentStateBridgeInstaller.install(runtime: "antigravity", paths: fixture.paths)
        let installed = try fixture.readJSON(fixture.paths.antigravityHooksURL)
        #expect(installed["holy-and-agent-do"] == nil)
        #expect(installed["holy-ghostty"] != nil)
        for key in foreign.keys {
            #expect(try JSONSerialization.data(withJSONObject: installed[key] as Any, options: [.sortedKeys]) ==
                JSONSerialization.data(withJSONObject: foreign[key] as Any, options: [.sortedKeys]))
        }
        let adapter = HolyAgentStateBridge.antigravityAdapter(helperURL: fixture.paths.helperURL)
        let old = adapter.replacingOccurrences(of: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix +
            String(HolyAgentStateBridge.generationVersion), with: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix + "12")
        try fixture.write(old, to: fixture.paths.antigravityAdapterURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.paths.antigravityAdapterURL.path)
        try HolyAgentStateBridgeInstaller.install(runtime: "gemini", paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.antigravityAdapterURL, encoding: .utf8) == adapter)
        #expect(try FileManager.default.attributesOfItem(atPath: fixture.paths.antigravityAdapterURL.path)[.posixPermissions] as? Int == 0o700)
        _ = try HolyAgentStateBridgeInstaller.install(paths: fixture.paths)
        #expect(try FileManager.default.attributesOfItem(atPath: fixture.paths.antigravityHooksURL.path)[.posixPermissions] as? Int == 0o640)
        let unchanged = try Data(contentsOf: fixture.paths.antigravityHooksURL)
        try HolyAgentStateBridgeInstaller.install(runtime: "antigravity", paths: fixture.paths)
        #expect(try Data(contentsOf: fixture.paths.antigravityHooksURL) == unchanged)
        try HolyAgentStateBridgeInstaller.remove(runtime: "antigravity", paths: fixture.paths)
        #expect(try JSONSerialization.data(withJSONObject: fixture.readJSON(fixture.paths.antigravityHooksURL), options: [.sortedKeys]) ==
            JSONSerialization.data(withJSONObject: foreign, options: [.sortedKeys]))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.antigravityAdapterURL.path))
    }

    @Test func antigravityForeignAdapterBlocksBeforeAnyWrite() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let foreign = HolyAgentStateBridge.antigravityAdapter(helperURL: fixture.paths.helperURL) + "# edited\n"
        try fixture.write(foreign, to: fixture.paths.antigravityAdapterURL)
        #expect(throws: HolyAgentStateBridgeInstallerError.self) {
            try HolyAgentStateBridgeInstaller.install(runtime: "antigravity", paths: fixture.paths)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.antigravityHooksURL.path))
        #expect(try String(contentsOf: fixture.paths.antigravityAdapterURL, encoding: .utf8) == foreign)
    }

    @Test func ensureAutoInstalledRuntimesInstallsUpgradesIdempotentlyWithoutTouchingCodexOrForeignFiles() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        // 1. Fresh empty HOME auto-installs antigravity + claude + opencode without touching codex.
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: fixture.paths)
        #expect(FileManager.default.isExecutableFile(atPath: fixture.paths.helperURL.path))
        #expect(FileManager.default.isExecutableFile(atPath: fixture.paths.antigravityAdapterURL.path))
        #expect(try String(contentsOf: fixture.paths.helperURL, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        #expect(
            try String(contentsOf: fixture.paths.antigravityAdapterURL, encoding: .utf8)
                == HolyAgentStateBridge.antigravityAdapter(helperURL: fixture.paths.helperURL)
        )
        let agyHooks = try fixture.readJSON(fixture.paths.antigravityHooksURL)
        #expect(agyHooks["holy-ghostty"] != nil)
        let claudeSettings = try fixture.readJSON(fixture.paths.claudeSettingsURL)
        #expect(!fixture.commands(in: claudeSettings).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexHooksURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexConfigURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexNotifyAdapterURL.path))
        #expect(try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8)
            == HolyAgentStateBridge.openCodePlugin(helperURL: fixture.paths.helperURL))

        // 2. Older v13 helper and adapter upgrade automatically to v14.
        let currentGen = String(HolyAgentStateBridge.generationVersion)
        let v13Helper = HolyAgentStateBridge.helperScript.replacingOccurrences(
            of: HolyAgentStateBridge.helperOwnershipMarkerPrefix + currentGen,
            with: HolyAgentStateBridge.helperOwnershipMarkerPrefix + "13"
        ) + "# older v13 body\n"
        let v13Adapter = HolyAgentStateBridge.antigravityAdapter(helperURL: fixture.paths.helperURL).replacingOccurrences(
            of: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix + currentGen,
            with: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix + "13"
        )
        try fixture.write(v13Helper, to: fixture.paths.helperURL)
        try fixture.write(v13Adapter, to: fixture.paths.antigravityAdapterURL)
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.helperURL, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        #expect(
            try String(contentsOf: fixture.paths.antigravityAdapterURL, encoding: .utf8)
                == HolyAgentStateBridge.antigravityAdapter(helperURL: fixture.paths.helperURL)
        )

        // 3. Second call is a zero-write idempotent no-op (modification timestamps unchanged).
        let backdated = Date(timeIntervalSince1970: 1_700_000_000)
        let trackedURLs = [
            fixture.paths.helperURL,
            fixture.paths.antigravityHooksURL,
            fixture.paths.antigravityAdapterURL,
            fixture.paths.claudeSettingsURL,
            fixture.paths.openCodePluginURL,
        ]
        for url in trackedURLs {
            try FileManager.default.setAttributes([.modificationDate: backdated], ofItemAtPath: url.path)
        }
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: fixture.paths)
        for url in trackedURLs {
            let mtime = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            #expect(mtime == backdated)
        }

        // 4. Foreign helper or foreign adapter is left untouched without throwing.
        let foreignAdapter = "#!/usr/bin/python3\n# user custom adapter\n"
        try fixture.write(foreignAdapter, to: fixture.paths.antigravityAdapterURL)
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.antigravityAdapterURL, encoding: .utf8) == foreignAdapter)

        let foreignHelper = "#!/bin/sh\n# user custom helper\nexit 0\n"
        try fixture.write(foreignHelper, to: fixture.paths.helperURL)
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.helperURL, encoding: .utf8) == foreignHelper)
    }

    @Test func ensureAutoInstalledRuntimesMigratesSiblingHooksAndUpgradesExistingSiblingFilesOnly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-dual-role-installer-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let appSupportDir = home.appendingPathComponent("Library/Application Support/Holy Ghostty", isDirectory: true)
        let localShareDir = home.appendingPathComponent(".local/share/holy-ghostty", isDirectory: true)
        let paths = HolyAgentStateBridgePaths(
            helperURL: appSupportDir.appendingPathComponent("agent-state-hook.sh"),
            claudeSettingsURL: home.appendingPathComponent(".claude/settings.json"),
            codexHooksURL: home.appendingPathComponent(".codex/hooks.json"),
            codexConfigURL: home.appendingPathComponent(".codex/config.toml"),
            codexNotifyAdapterURL: appSupportDir.appendingPathComponent(HolyAgentStateBridge.codexNotifyAdapterFileName),
            openCodePluginURL: home.appendingPathComponent(".config/opencode/plugins/holy-agent-state.ts")
        )
        let altHelper = localShareDir.appendingPathComponent("agent-state-hook.sh")
        let altAdapter = HolyAgentStateBridge.antigravityAdapterURL(helperURL: altHelper)

        // 1. Non-existent alternate .local/share directory is never created by local auto-install.
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: paths)
        #expect(FileManager.default.fileExists(atPath: paths.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: localShareDir.path))

        // 2. Simulate Mac Studio previously configured over SSH (.local/share v13 files + hooks pointing to .local/share).
        let currentGen = String(HolyAgentStateBridge.generationVersion)
        let v13Helper = HolyAgentStateBridge.helperScript.replacingOccurrences(
            of: HolyAgentStateBridge.helperOwnershipMarkerPrefix + currentGen,
            with: HolyAgentStateBridge.helperOwnershipMarkerPrefix + "13"
        ) + "# v13 sibling body\n"
        let v13AltAdapter = HolyAgentStateBridge.antigravityAdapter(helperURL: altHelper).replacingOccurrences(
            of: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix + currentGen,
            with: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix + "13"
        )
        try FileManager.default.createDirectory(at: localShareDir, withIntermediateDirectories: true)
        try Data(v13Helper.utf8).write(to: altHelper)
        try Data(v13AltAdapter.utf8).write(to: altAdapter)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: altHelper.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: altAdapter.path)

        let remoteAgyHooks = try HolyAgentStateBridge.mergingAntigravityHooks(
            ["agent-do": ["Stop": [["command": "keep-agent-do"]]]],
            helperURL: altHelper
        )
        try JSONSerialization.data(withJSONObject: remoteAgyHooks, options: [.prettyPrinted, .sortedKeys])
            .write(to: paths.antigravityHooksURL)
        let remoteClaudeSettings = try HolyAgentStateBridge.mergingClaudeSettings(
            ["hooks": ["Stop": [["hooks": [["type": "command", "command": "keep-claude-stop"]]]]]],
            helperURL: altHelper
        )
        try JSONSerialization.data(withJSONObject: remoteClaudeSettings, options: [.prettyPrinted, .sortedKeys])
            .write(to: paths.claudeSettingsURL)

        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: paths)

        // Hook configs migrate cleanly to Application Support without stacking duplicate handlers.
        let migratedAgy = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: paths.antigravityHooksURL)) as? [String: Any]
        )
        let migratedAgyStop = (((migratedAgy["holy-ghostty"] as? [String: Any])?["Stop"] as? [[String: Any]])?
            .first?["command"] as? String)
        #expect(migratedAgyStop?.contains(paths.antigravityAdapterURL.path) == true)
        #expect(migratedAgyStop?.contains(altAdapter.path) == false)
        let migratedClaude = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: paths.claudeSettingsURL)) as? [String: Any]
        )
        let claudeFixture = try Fixture()
        defer { claudeFixture.remove() }
        let migratedClaudeCommands = claudeFixture.commands(in: migratedClaude)
        #expect(migratedClaudeCommands.filter { $0.contains(paths.helperURL.path) }.count == 10)
        #expect(!migratedClaudeCommands.contains(where: { $0.contains(altHelper.path) }))
        #expect(migratedClaudeCommands.contains("keep-claude-stop"))

        // Existing Holy-owned sibling .local/share v13 scripts upgrade in place to v14 with 0o700 permissions.
        #expect(try String(contentsOf: altHelper, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        #expect(
            try String(contentsOf: altAdapter, encoding: .utf8)
                == HolyAgentStateBridge.antigravityAdapter(helperURL: altHelper)
        )
        #expect(try FileManager.default.attributesOfItem(atPath: altHelper.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: altAdapter.path)[.posixPermissions] as? Int == 0o700)

        // 3. Re-running is zero-churn idempotent on sibling files too.
        let backdated = Date(timeIntervalSince1970: 1_700_000_000)
        for url in [altHelper, altAdapter] {
            try FileManager.default.setAttributes([.modificationDate: backdated], ofItemAtPath: url.path)
        }
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: paths)
        for url in [altHelper, altAdapter] {
            let mtime = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            #expect(mtime == backdated)
        }

        // 4. Foreign sibling files are never overwritten.
        let foreignSiblingHelper = "#!/bin/sh\n# custom sibling helper\n"
        let foreignSiblingAdapter = "#!/usr/bin/python3\n# custom sibling adapter\n"
        try Data(foreignSiblingHelper.utf8).write(to: altHelper)
        try Data(foreignSiblingAdapter.utf8).write(to: altAdapter)
        HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes(paths: paths)
        #expect(try String(contentsOf: altHelper, encoding: .utf8) == foreignSiblingHelper)
        #expect(try String(contentsOf: altAdapter, encoding: .utf8) == foreignSiblingAdapter)
    }

    @Test func shoggothSetupRepairsWrappersRunsBundledHelpAndPreservesOtherRuntimes() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let home = fixture.paths.claudeSettingsURL.deletingLastPathComponent().deletingLastPathComponent()
        try fixture.write("foreign codex", to: fixture.paths.codexConfigURL)
        try HolyAgentStateBridgeInstaller.install(runtime: "shoggoth", paths: fixture.paths)
        let launcher = home.appendingPathComponent(".local/bin/holy-shoggoth")
        let alias = home.appendingPathComponent(".local/bin/shoggoth")
        let helper = home.appendingPathComponent(".local/share/holy-ghostty/holy-agent-state")
        for url in [launcher, alias, helper] { #expect(FileManager.default.isExecutableFile(atPath: url.path)) }
        #expect(try Data(contentsOf: launcher) == Data(contentsOf: alias))
        let process = Process(), output = Pipe()
        process.executableURL = launcher
        process.arguments = ["--help"]
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment.removeValue(forKey: "HOLY_SHOGGOTH_SCRIPT")
        process.environment = environment
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = try #require(String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8))
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(text)")
        #expect(text.contains("--session") && text.contains("--loom"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: launcher.path)
        try HolyAgentStateBridgeInstaller.install(runtime: "shoggoth", paths: fixture.paths)
        #expect(FileManager.default.isExecutableFile(atPath: launcher.path))
        try HolyAgentStateBridgeInstaller.remove(runtime: "shoggoth", paths: fixture.paths)
        #expect(!FileManager.default.fileExists(atPath: launcher.path))
        #expect(FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == "foreign codex")
    }

    @Test(arguments: [false, true])
    func shoggothSetupRefusesForeignWrapperBeforeWritingAnything(modifiedCurrent: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let home = fixture.paths.claudeSettingsURL.deletingLastPathComponent().deletingLastPathComponent()
        let foreign = home.appendingPathComponent(".local/bin/shoggoth")
        let original = modifiedCurrent
            ? (HolyAgentStateBridge.shoggothFiles(helperURL: fixture.paths.helperURL,
                resourceDirectory: Bundle.main.resourceURL?.path)[".local/bin/shoggoth"] ?? "") + "# changed\n"
            : "foreign"
        try fixture.write(original, to: foreign)
        #expect(throws: HolyAgentStateBridgeInstallerError.self) {
            try HolyAgentStateBridgeInstaller.install(runtime: "shoggoth", paths: fixture.paths)
        }
        #expect(try String(contentsOf: foreign, encoding: .utf8) == original)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/bin/holy-shoggoth").path))
    }

    @Test func selectedRuntimeRepairPreservesOtherRuntimeBytesAndNativeTrust() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let codex = "# native trust stays exact\n[hooks.state.owned]\ntrusted_hash = \"sha256:keep\"\n"
        try fixture.write(codex, to: fixture.paths.codexConfigURL)
        try fixture.write("{\"foreign\":true}", to: fixture.paths.codexHooksURL)
        try fixture.write("foreign plugin", to: fixture.paths.openCodePluginURL)
        try HolyAgentStateBridgeInstaller.install(runtime: "claude", paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == codex)
        #expect(try String(contentsOf: fixture.paths.codexHooksURL, encoding: .utf8) == "{\"foreign\":true}")
        let claude = try Data(contentsOf: fixture.paths.claudeSettingsURL)
        try HolyAgentStateBridgeInstaller.install(runtime: "codex", paths: fixture.paths)
        #expect(try Data(contentsOf: fixture.paths.claudeSettingsURL) == claude)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8).hasSuffix(codex))
        #expect(try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8) == "foreign plugin")
        let helper = try Data(contentsOf: fixture.paths.helperURL)
        try HolyAgentStateBridgeInstaller.remove(runtime: "codex", paths: fixture.paths)
        #expect(try Data(contentsOf: fixture.paths.claudeSettingsURL) == claude)
        #expect(try Data(contentsOf: fixture.paths.helperURL) == helper)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == codex)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexNotifyAdapterURL.path))
        #expect(try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8) == "foreign plugin")
    }

    @Test func selectedRepairRestoresHelperExecutablePermission() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try HolyAgentStateBridgeInstaller.install(runtime: "claude", paths: fixture.paths)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.paths.helperURL.path)
        try HolyAgentStateBridgeInstaller.install(runtime: "claude", paths: fixture.paths)
        #expect(FileManager.default.isExecutableFile(atPath: fixture.paths.helperURL.path))
    }

    @Test func installIsIdempotentAndRemovalPreservesUnrelatedConfiguration() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeJSON([
            "theme": "dark",
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "keep-claude-hook"]]]],
            ],
        ], to: fixture.paths.claudeSettingsURL)
        try fixture.writeJSON([
            "trust": ["external": true],
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "keep-codex-hook"]]]],
            ],
        ], to: fixture.paths.codexHooksURL)
        let originalCodexConfig = "# keep this comment\nmodel = \"gpt-5.4\"\n\n[tui]\nnotifications = true\n"
        try fixture.write(originalCodexConfig, to: fixture.paths.codexConfigURL)

        #expect(try HolyAgentStateBridgeInstaller.install(paths: fixture.paths) == .installed)
        #expect(try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths) == .installed)
        #expect(try HolyAgentStateBridgeInstaller.install(paths: fixture.paths) == .alreadyInstalled)
        #expect(try String(contentsOf: fixture.paths.helperURL, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        #expect(
            try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8)
                == HolyAgentStateBridge.openCodePlugin(helperURL: fixture.paths.helperURL)
        )
        #expect(
            try String(contentsOf: fixture.paths.codexNotifyAdapterURL, encoding: .utf8)
                == HolyAgentStateBridge.codexNotifyAdapter(helperURL: fixture.paths.helperURL)
        )
        #expect(
            try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8)
                == HolyAgentStateBridge.mergingCodexConfiguration(
                    originalCodexConfig,
                    adapterURL: fixture.paths.codexNotifyAdapterURL
                )
        )

        var claude = try fixture.readJSON(fixture.paths.claudeSettingsURL)
        var codex = try fixture.readJSON(fixture.paths.codexHooksURL)
        #expect(fixture.commands(in: claude).contains("keep-claude-hook"))
        #expect(fixture.commands(in: codex).contains("keep-codex-hook"))
        #expect((codex["trust"] as? [String: Bool])?["external"] == true)

        try HolyAgentStateBridgeInstaller.remove(paths: fixture.paths)

        claude = try fixture.readJSON(fixture.paths.claudeSettingsURL)
        codex = try fixture.readJSON(fixture.paths.codexHooksURL)
        #expect(fixture.commands(in: claude) == ["keep-claude-hook"])
        #expect(fixture.commands(in: codex) == ["keep-codex-hook"])
        #expect((codex["trust"] as? [String: Bool])?["external"] == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.openCodePluginURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexNotifyAdapterURL.path))
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == originalCodexConfig)
    }

    @Test func computerUseFirstInstallationChainsAndRemovalRestoresItsNotifier() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = "# Computer Use\n"
            + #"notify = ["/Applications/Codex Computer Use/SkyComputerUseClient", "turn-ended"]"#
            + "\n[hooks.state.keep]\ntrusted_hash = \"sha256:unchanged\"\n"
        try fixture.write(original, to: fixture.paths.codexConfigURL)

        #expect(try HolyAgentStateBridgeInstaller.install(paths: fixture.paths) == .installed)
        let installed = try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8)
        #expect(installed.contains("--previous-notify"))
        #expect(installed.contains("com.holyghostty.codex-notify-delegation.v1"))
        #expect(try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths) == .installed)
        #expect(try HolyAgentStateBridgeInstaller.install(paths: fixture.paths) == .alreadyInstalled)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == installed)

        try HolyAgentStateBridgeInstaller.remove(paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == original)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexNotifyAdapterURL.path))
    }

    @Test(arguments: [false, true])
    func foreignCodexNotifyReportsConflictAfterInstallingIndependentRuntimes(invalidHooks: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let foreign = "# user notifier\nnotify = [42]\n[hooks.state.keep]\ntrusted_hash = \"sha256:unchanged\"\n"
        try fixture.write(foreign, to: fixture.paths.codexConfigURL)
        try fixture.writeJSON(["theme": "dark"], to: fixture.paths.claudeSettingsURL)
        try fixture.writeJSON(["agent-do": ["Stop": [["command": "keep"]]]], to: fixture.paths.antigravityHooksURL)
        if invalidHooks {
            try fixture.write("{invalid", to: fixture.paths.codexHooksURL)
        } else {
            try fixture.writeJSON(["trust": ["external": true]], to: fixture.paths.codexHooksURL)
        }

        #expect(try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
            == .blocked(HolyCodexNotifyConfigurationError.foreignNotify.localizedDescription))
        for _ in 0..<2 {
            #expect(throws: HolyCodexNotifyConfigurationError.foreignNotify) {
                try HolyAgentStateBridgeInstaller.install(paths: fixture.paths)
            }
        }
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == foreign)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexNotifyAdapterURL.path))
        #expect(try String(contentsOf: fixture.paths.helperURL, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        let claude = try fixture.readJSON(fixture.paths.claudeSettingsURL)
        #expect(claude["theme"] as? String == "dark")
        #expect(fixture.commands(in: claude).contains { $0.contains(" claude ") })
        let antigravity = try fixture.readJSON(fixture.paths.antigravityHooksURL)
        #expect(antigravity["agent-do"] != nil)
        #expect(antigravity["holy-ghostty"] != nil)
        #expect(try String(contentsOf: fixture.paths.antigravityAdapterURL, encoding: .utf8)
            == HolyAgentStateBridge.antigravityAdapter(helperURL: fixture.paths.helperURL))
        #expect(try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8)
            == HolyAgentStateBridge.openCodePlugin(helperURL: fixture.paths.helperURL))
        let home = fixture.paths.claudeSettingsURL.deletingLastPathComponent().deletingLastPathComponent()
        for (path, content) in HolyAgentStateBridge.shoggothFiles(
            helperURL: fixture.paths.helperURL, resourceDirectory: Bundle.main.resourceURL?.path
        ) {
            let url = home.appendingPathComponent(path)
            #expect(try String(contentsOf: url, encoding: .utf8) == content)
            #expect(FileManager.default.isExecutableFile(atPath: url.path))
        }
        if invalidHooks {
            #expect(try String(contentsOf: fixture.paths.codexHooksURL, encoding: .utf8) == "{invalid")
        } else {
            let codex = try fixture.readJSON(fixture.paths.codexHooksURL)
            #expect((codex["trust"] as? [String: Bool])?["external"] == true)
            #expect(fixture.commands(in: codex).contains { $0.contains(" codex ") })
        }
        #expect(try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
            == .blocked(HolyCodexNotifyConfigurationError.foreignNotify.localizedDescription))
    }

    @Test func customCodexNotifyInstallsAndUninstallsWithoutChangingOriginalBytes() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = "# user notifier\n  'notify' = ['terminal-notifier', 'arg', ] # keep\n[tui]\nnotifications = true\n"
        try fixture.write(original, to: fixture.paths.codexConfigURL)
        try HolyAgentStateBridgeInstaller.install(paths: fixture.paths)
        let installed = try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8)
        #expect(installed.contains("com.holyghostty.codex-notify-wrap.v1"))
        #expect(try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths) == .installed)
        try HolyAgentStateBridgeInstaller.install(paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == installed)
        try HolyAgentStateBridgeInstaller.remove(paths: fixture.paths)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == original)
    }

    @Test func foreignCodexNotifyAdapterBlocksBeforeAnyFileChanges() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("#!/bin/sh\n# mine\n", to: fixture.paths.codexNotifyAdapterURL)

        #expect(
            try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
                == .blocked(HolyAgentStateBridgeInstallerError.foreignCodexNotifyAdapter.localizedDescription)
        )
        #expect(throws: HolyAgentStateBridgeInstallerError.self) {
            _ = try HolyAgentStateBridgeInstaller.install(paths: fixture.paths)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(try String(contentsOf: fixture.paths.codexNotifyAdapterURL, encoding: .utf8) == "#!/bin/sh\n# mine\n")
    }

    @Test func foreignOpenCodePluginBlocksBeforeAnyFileChanges() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(
            at: fixture.paths.openCodePluginURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("// mine\n".utf8).write(to: fixture.paths.openCodePluginURL)

        #expect(
            try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
                == .blocked(HolyAgentStateBridgeInstallerError.foreignOpenCodePlugin.localizedDescription)
        )
        do {
            _ = try HolyAgentStateBridgeInstaller.install(paths: fixture.paths)
            Issue.record("Expected a foreign plugin to block installation")
        } catch is HolyAgentStateBridgeInstallerError {
            // Expected.
        }

        #expect(!FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.claudeSettingsURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexHooksURL.path))
        #expect(try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8) == "// mine\n")
    }

    @Test func priorHolyGenerationUpgradesAndCanBeRemoved() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let priorHelper = """
        #!/bin/sh
        # Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v1
        exit 0

        """
        let priorPlugin = """
        // Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v1
        // previous generated plugin

        """
        let priorAdapter = HolyAgentStateBridge.codexNotifyAdapter(
            helperURL: fixture.paths.helperURL
        ).replacingOccurrences(
            of: HolyAgentStateBridge.codexNotifyAdapterOwnershipMarker,
            with: "\(HolyAgentStateBridge.codexNotifyAdapterOwnershipMarkerPrefix)3"
        )
        try fixture.write(priorHelper, to: fixture.paths.helperURL)
        try fixture.write(priorPlugin, to: fixture.paths.openCodePluginURL)
        try fixture.write(priorAdapter, to: fixture.paths.codexNotifyAdapterURL)

        #expect(
            try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
                == .needsRepair("Holy's agent-state bridge files or hooks are out of date")
        )
        #expect(try HolyAgentStateBridgeInstaller.install(paths: fixture.paths) == .installed)
        #expect(try String(contentsOf: fixture.paths.helperURL, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        #expect(
            try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8)
                == HolyAgentStateBridge.openCodePlugin(helperURL: fixture.paths.helperURL)
        )
        #expect(
            try String(contentsOf: fixture.paths.codexNotifyAdapterURL, encoding: .utf8)
                == HolyAgentStateBridge.codexNotifyAdapter(helperURL: fixture.paths.helperURL)
        )

        try HolyAgentStateBridgeInstaller.remove(paths: fixture.paths)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.openCodePluginURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexNotifyAdapterURL.path))

        try fixture.write(priorHelper, to: fixture.paths.helperURL)
        try fixture.write(priorPlugin, to: fixture.paths.openCodePluginURL)
        try fixture.write(priorAdapter, to: fixture.paths.codexNotifyAdapterURL)
        try HolyAgentStateBridgeInstaller.remove(paths: fixture.paths)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.openCodePluginURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.codexNotifyAdapterURL.path))
    }

    // Both the older generation 7 footprint and the preceding OpenCode
    // generation upgrade through the owned repair path without changing hooks.
    @Test(arguments: [7, 18])
    func priorGenerationFootprintUpgradesInPlaceAndKeepsEveryForeignHook(generation: Int) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeJSON([
            "theme": "dark",
            "hooks": [
                "PostToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "keep-claude-post-tool"]]]],
                "Stop": [["hooks": [["type": "command", "command": "keep-claude-stop"]]]],
            ],
        ], to: fixture.paths.claudeSettingsURL)
        try fixture.writeJSON([
            "trust": ["external": true],
            "hooks": ["PostToolUse": [["hooks": [["type": "command", "command": "keep-codex-post-tool"]]]]],
        ], to: fixture.paths.codexHooksURL)
        let userConfig = "# keep this comment\nmodel = \"gpt-5.4\"\n"
        try fixture.write(userConfig, to: fixture.paths.codexConfigURL)
        #expect(try HolyAgentStateBridgeInstaller.install(paths: fixture.paths) == .installed)
        let claudeBefore = try Data(contentsOf: fixture.paths.claudeSettingsURL)
        let codexBefore = try Data(contentsOf: fixture.paths.codexHooksURL)
        let configBefore = try Data(contentsOf: fixture.paths.codexConfigURL)

        // Rewind the three generated files to a prior owned generation.
        let prior = { (current: String, prefix: String) in
            current.replacingOccurrences(
                of: "\(prefix)\(HolyAgentStateBridge.generationVersion)\n", with: "\(prefix)\(generation)\n"
            )
        }
        try fixture.write(
            prior(HolyAgentStateBridge.helperScript, HolyAgentStateBridge.helperOwnershipMarkerPrefix)
                + "# the previous generation body differed\n",
            to: fixture.paths.helperURL
        )
        try fixture.write(
            prior(
                HolyAgentStateBridge.openCodePlugin(helperURL: fixture.paths.helperURL),
                HolyAgentStateBridge.openCodePluginOwnershipMarkerPrefix
            ),
            to: fixture.paths.openCodePluginURL
        )
        try fixture.write(
            prior(
                HolyAgentStateBridge.codexNotifyAdapter(helperURL: fixture.paths.helperURL),
                HolyAgentStateBridge.codexNotifyAdapterOwnershipMarkerPrefix
            ),
            to: fixture.paths.codexNotifyAdapterURL
        )
        // The Codex notify block keeps the marker of the generation that
        // wrote it. Locally that older block already points at Holy's
        // adapter, so it stays exactly as it is and still counts as current.
        let priorConfig = prior(
            try #require(String(data: configBefore, encoding: .utf8)),
            HolyAgentStateBridge.codexNotifyConfigurationMarkerPrefix
        )
        #expect(priorConfig != String(data: configBefore, encoding: .utf8))
        try fixture.write(priorConfig, to: fixture.paths.codexConfigURL)

        #expect(
            try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
                == .needsRepair("Holy's agent-state bridge files or hooks are out of date")
        )
        #expect(try HolyAgentStateBridgeInstaller.install(paths: fixture.paths) == .installed)
        #expect(try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths) == .installed)
        #expect(try String(contentsOf: fixture.paths.helperURL, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        #expect(
            try String(contentsOf: fixture.paths.codexNotifyAdapterURL, encoding: .utf8)
                == HolyAgentStateBridge.codexNotifyAdapter(helperURL: fixture.paths.helperURL)
        )
        #expect(
            try String(contentsOf: fixture.paths.openCodePluginURL, encoding: .utf8)
                == HolyAgentStateBridge.openCodePlugin(helperURL: fixture.paths.helperURL)
        )
        // Hooks and Codex configuration come through byte for byte.
        #expect(try Data(contentsOf: fixture.paths.claudeSettingsURL) == claudeBefore)
        #expect(try Data(contentsOf: fixture.paths.codexHooksURL) == codexBefore)
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8) == priorConfig)
        let claude = try fixture.readJSON(fixture.paths.claudeSettingsURL)
        #expect(fixture.commands(in: claude).contains("keep-claude-post-tool"))
        #expect(fixture.commands(in: claude).contains("keep-claude-stop"))
        #expect(claude["theme"] as? String == "dark")
        #expect(fixture.commands(in: try fixture.readJSON(fixture.paths.codexHooksURL)).contains("keep-codex-post-tool"))
        #expect(try String(contentsOf: fixture.paths.codexConfigURL, encoding: .utf8).hasSuffix(userConfig))
    }

    @Test func emptyFootprintStillRequiresFirstTimeConsent() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        #expect(try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths) == .notInstalled)
    }

    @Test func modifiedCurrentAndFutureMarkersFailClosed() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let modifiedCurrentHelper = HolyAgentStateBridge.helperScript + "# user change\n"
        try fixture.write(modifiedCurrentHelper, to: fixture.paths.helperURL)

        #expect(
            try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
                == .blocked(HolyAgentStateBridgeInstallerError.foreignHelper.localizedDescription)
        )
        try FileManager.default.removeItem(at: fixture.paths.helperURL)
        let futurePlugin = """
        // Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v999
        // unknown future format

        """
        try fixture.write(futurePlugin, to: fixture.paths.openCodePluginURL)
        #expect(
            try HolyAgentStateBridgeInstaller.installationState(paths: fixture.paths)
                == .blocked(HolyAgentStateBridgeInstallerError.foreignOpenCodePlugin.localizedDescription)
        )
    }

    private final class Fixture {
        let root: URL
        let paths: HolyAgentStateBridgePaths

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("holy-agent-installer-tests-\(UUID().uuidString)", isDirectory: true)
            paths = .init(
                helperURL: root.appendingPathComponent("support/agent-state-hook.sh"),
                claudeSettingsURL: root.appendingPathComponent("home/.claude/settings.json"),
                codexHooksURL: root.appendingPathComponent("home/.codex/hooks.json"),
                codexConfigURL: root.appendingPathComponent("home/.codex/config.toml"),
                codexNotifyAdapterURL: root.appendingPathComponent("support/holy-codex-turn-complete.py"),
                openCodePluginURL: root.appendingPathComponent("home/.config/opencode/plugins/holy-agent-state.ts")
            )
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }

        func writeJSON(_ value: [String: Any], to url: URL) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url)
        }

        func write(_ value: String, to url: URL) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(value.utf8).write(to: url)
        }

        func readJSON(_ url: URL) throws -> [String: Any] {
            let data = try Data(contentsOf: url)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        func commands(in root: [String: Any]) -> [String] {
            guard let hooks = root["hooks"] as? [String: Any] else { return [] }
            return hooks.values.flatMap { value -> [String] in
                guard let groups = value as? [[String: Any]] else { return [] }
                return groups.flatMap { group in
                    (group["hooks"] as? [[String: Any]] ?? []).compactMap {
                        $0["command"] as? String
                    }
                }
            }
        }
    }
}
