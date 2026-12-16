import Foundation
import Testing
@testable import Ghostty

struct HolyRemoteAgentStateBridgeServiceTests {
    @Test func readinessRequestCarriesSelectedHostSocket() throws {
        for socket in ["default", "holy", "custom-gui"] {
            let data = try HolyRemoteAgentStateBridgeService.requestData(
                action: .inspect, expectedHome: "/fixture/home", manifest: Data("{}".utf8),
                readiness: true, directory: "/fixture/project", readinessSocket: socket)
            let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(request["readinessSocket"] as? String == socket)
            #expect(request["readiness"] as? Bool == true)
            #expect(request["directory"] as? String == "/fixture/project")
        }
    }

    @Test func selectedRemoteRepairAndRemovalPreserveOtherRuntimesAndSharedHelper() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("{\"foreign\":true}", to: fixture.claudeURL)
        try fixture.write("foreign OpenCode plugin", to: fixture.openCodeURL)
        let trust = "# native trust\n[hooks.state.owned]\ntrusted_hash = \"keep\"\n"
        try fixture.write(trust, to: fixture.codexConfigURL)
        let installed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install, home: fixture.home, runtime: "codex")
        #expect(installed.result.state == .installed)
        #expect(installed.result.manualTrustHarnesses == ["codex"])
        #expect(try String(contentsOf: fixture.claudeURL, encoding: .utf8) == "{\"foreign\":true}")
        #expect(try String(contentsOf: fixture.openCodeURL, encoding: .utf8) == "foreign OpenCode plugin")
        #expect(try String(contentsOf: fixture.codexConfigURL, encoding: .utf8).hasSuffix(trust))
        let helper = try Data(contentsOf: fixture.helperURL)
        let removed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .remove, home: fixture.home, runtime: "codex")
        #expect(removed.result.state == .notInstalled)
        #expect(try Data(contentsOf: fixture.helperURL) == helper)
        #expect(try String(contentsOf: fixture.codexConfigURL, encoding: .utf8) == trust)
        #expect(try String(contentsOf: fixture.claudeURL, encoding: .utf8) == "{\"foreign\":true}")
        #expect(try String(contentsOf: fixture.openCodeURL, encoding: .utf8) == "foreign OpenCode plugin")
    }

    @Test func remoteOwnedHookRecognizerCarriesTheExactSessionIDCaptureArgument() throws {
        // The remote Python strips the lifecycle session-capture suffix
        // byte-exactly before field-splitting ownership checks. Any drift
        // from the Swift constant would make remote upgrades stack a second
        // handler beside the old one instead of replacing it.
        let escaped = HolyAgentStateBridge.hookSessionIDCaptureArgument
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        #expect(
            try HolyRemoteAgentStateBridgeService.transactionProgramForTesting
                .contains("capture = \" \(escaped)\"")
        )
    }

    @Test func typedBridgeKeepsDestinationOutOfTheFixedProgram() throws {
        let destination = "builder@[2001:db8::1]"
        #expect(try HolyRemoteAgentStateBridgeService.validatedDestinationForTesting(destination) == destination)
        #expect(!(try HolyRemoteAgentStateBridgeService.transactionProgramForTesting).contains(destination))
        for invalid in ["-oProxyCommand=touch-owned", "builder; echo bad"] {
            #expect(throws: HolyRemoteAgentStateBridgeServiceError.invalidDestination) {
                _ = try HolyRemoteAgentStateBridgeService.validatedDestinationForTesting(invalid)
            }
        }
    }

    @Test func remoteTransactionPreservesUnrelatedSettingsWithoutReturningThem() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let secret = "TOP-SECRET-REMOTE-VALUE"
        try fixture.writeJSON([
            "model": "opus",
            "env": ["PRIVATE_TOKEN": secret],
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "keep-claude-hook"]]]],
            ],
        ], to: fixture.claudeURL)
        try fixture.writeJSON([
            "trust": ["external": true],
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "keep-codex-hook"]]]],
            ],
        ], to: fixture.codexURL)
        let originalCodexConfig = "# \(secret) stays remote\nmodel = \"gpt-5.4\"\n\n[tui]\nnotifications = true\n"
        try fixture.write(originalCodexConfig, to: fixture.codexConfigURL)

        let before = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .inspect,
            home: fixture.home
        )
        #expect(before.result.state == .notInstalled)

        let installed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )
        #expect(installed.result.state == .installed)
        #expect(installed.result.manualTrustHarnesses == ["codex"])
        let responseText = try #require(String(bytes: installed.stdout, encoding: .utf8))
        #expect(!responseText.contains(secret))
        #expect(!responseText.contains("keep-claude-hook"))

        let claude = try fixture.readJSON(fixture.claudeURL)
        let codex = try fixture.readJSON(fixture.codexURL)
        #expect((claude["env"] as? [String: String])?["PRIVATE_TOKEN"] == secret)
        #expect(fixture.commands(in: claude).contains("keep-claude-hook"))
        #expect(fixture.commands(in: codex).contains("keep-codex-hook"))
        #expect((codex["trust"] as? [String: Bool])?["external"] == true)
        #expect(FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(FileManager.default.fileExists(atPath: fixture.openCodeURL.path))
        #expect(FileManager.default.fileExists(atPath: fixture.codexNotifyAdapterURL.path))
        let installedCodexConfig = try String(contentsOf: fixture.codexConfigURL, encoding: .utf8)
        #expect(installedCodexConfig.hasSuffix(originalCodexConfig))
        #expect(installedCodexConfig.contains(HolyAgentStateBridge.codexNotifyConfigurationMarker))

        let repeated = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )
        #expect(repeated.result.state == .installed)
        let inspected = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .inspect,
            home: fixture.home
        )
        #expect(inspected.result.state == .installed)

        let removed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .remove,
            home: fixture.home
        )
        #expect(removed.result.state == .notInstalled)
        let remainingClaude = try fixture.readJSON(fixture.claudeURL)
        let remainingCodex = try fixture.readJSON(fixture.codexURL)
        #expect(fixture.commands(in: remainingClaude) == ["keep-claude-hook"])
        #expect(fixture.commands(in: remainingCodex) == ["keep-codex-hook"])
        #expect((remainingClaude["env"] as? [String: String])?["PRIVATE_TOKEN"] == secret)
        #expect(try String(contentsOf: fixture.codexConfigURL, encoding: .utf8) == originalCodexConfig)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.openCodeURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.codexNotifyAdapterURL.path))
    }

    @Test func malformedRemoteJSONFailsClosedBeforeWritingOwnedFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("not-json\n", to: fixture.claudeURL)
        try fixture.writeJSON(["keep": true], to: fixture.codexURL)
        let claudeBefore = try Data(contentsOf: fixture.claudeURL)
        let codexBefore = try Data(contentsOf: fixture.codexURL)

        let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )

        guard case .blocked = result.result.state else {
            Issue.record("Malformed remote JSON must block installation")
            return
        }
        #expect(try Data(contentsOf: fixture.claudeURL) == claudeBefore)
        #expect(try Data(contentsOf: fixture.codexURL) == codexBefore)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.openCodeURL.path))
    }

    @Test func removalFromEmptyHostDoesNotCreateConfigurationFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .remove,
            home: fixture.home
        )

        #expect(result.result.state == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: fixture.claudeURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.codexURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.codexConfigURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.openCodeURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.codexNotifyAdapterURL.path))
    }

    @Test func installThenRemoveOnEmptyHostLeavesNoOwnedArtifacts() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let installed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )
        #expect(installed.result.state == .installed)

        let removed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .remove,
            home: fixture.home
        )
        #expect(removed.result.state == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: fixture.codexConfigURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.openCodeURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.codexNotifyAdapterURL.path))
    }

    @Test func foreignRemoteCodexNotifyFailsClosedWithoutLeakingOrMutating() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let secret = "REMOTE-NOTIFIER-SECRET"
        let config = "notify = [\"/usr/local/bin/\(secret)\"]\n\n[tui]\nnotifications = true\n"
        try fixture.write(config, to: fixture.codexConfigURL)

        let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )

        guard case let .blocked(message) = result.result.state else {
            Issue.record("A foreign remote Codex notifier must block installation")
            return
        }
        #expect(message.contains("already has a different value"))
        let response = try #require(String(bytes: result.stdout, encoding: .utf8))
        #expect(!response.contains(secret))
        #expect(try String(contentsOf: fixture.codexConfigURL, encoding: .utf8) == config)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.codexNotifyAdapterURL.path))
    }

    @Test func multilineRemoteCodexNotifyFailsClosedWithoutMutation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let config = "notify = [\n  \"terminal-notifier\",\n]\n"
        try fixture.write(config, to: fixture.codexConfigURL)

        let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )

        guard case .blocked = result.result.state else {
            Issue.record("A multiline remote Codex notifier must block installation")
            return
        }
        #expect(try String(contentsOf: fixture.codexConfigURL, encoding: .utf8) == config)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
    }

    @Test func foreignExactFileBlocksBeforeAnyRemoteMutation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeJSON(["model": "keep"], to: fixture.claudeURL)
        try fixture.write("// user-owned plugin\n", to: fixture.openCodeURL)
        let claudeBefore = try Data(contentsOf: fixture.claudeURL)
        let pluginBefore = try Data(contentsOf: fixture.openCodeURL)

        let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )

        guard case .blocked = result.result.state else {
            Issue.record("A foreign exact-file target must block installation")
            return
        }
        #expect(try Data(contentsOf: fixture.claudeURL) == claudeBefore)
        #expect(try Data(contentsOf: fixture.openCodeURL) == pluginBefore)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
    }

    @Test func failedMultiFileWriteRollsBackEveryCompletedMutation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeJSON(["claude": "original"], to: fixture.claudeURL)
        try fixture.writeJSON(["codex": "original"], to: fixture.codexURL)
        let claudeBefore = try Data(contentsOf: fixture.claudeURL)
        let codexBefore = try Data(contentsOf: fixture.codexURL)

        let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home,
            failAt: 3
        )

        guard case .blocked = result.result.state else {
            Issue.record("Injected write failure must be reported as blocked")
            return
        }
        #expect(try Data(contentsOf: fixture.claudeURL) == claudeBefore)
        #expect(try Data(contentsOf: fixture.codexURL) == codexBefore)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.openCodeURL.path))
    }

    // mn-81584f: the new helper has to reach hosts that already run
    // generation 7. The Codex notify block and adapter both carry the
    // generation in their marker, and the transaction recognized only the
    // current one, so every such host read "blocked" and could not upgrade.
    @Test func aHostOnThePreviousGenerationUpgradesInPlaceAndKeepsItsOwnSettings() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeJSON([
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "keep-claude-hook"]]]]],
        ], to: fixture.claudeURL)
        try fixture.writeJSON([
            "trust": ["external": true],
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "keep-codex-hook"]]]]],
        ], to: fixture.codexURL)
        let originalCodexConfig = "# keep this comment\nmodel = \"gpt-5.4\"\n\n[tui]\nnotifications = true\n"
        try fixture.write(originalCodexConfig, to: fixture.codexConfigURL)

        let current = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install, home: fixture.home
        )
        #expect(current.result.state == .installed)
        let currentClaude = try Data(contentsOf: fixture.claudeURL)
        let currentCodex = try Data(contentsOf: fixture.codexURL)
        let currentConfig = try String(contentsOf: fixture.codexConfigURL, encoding: .utf8)

        try fixture.rewindToPreviousGeneration()
        #expect(try String(contentsOf: fixture.helperURL, encoding: .utf8) != HolyAgentStateBridge.helperScript)

        let inspected = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .inspect, home: fixture.home
        )
        #expect(inspected.result.state == .partial)

        let upgraded = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install, home: fixture.home
        )
        #expect(upgraded.result.state == .installed)
        #expect(try String(contentsOf: fixture.helperURL, encoding: .utf8) == HolyAgentStateBridge.helperScript)
        #expect(
            try String(contentsOf: fixture.codexNotifyAdapterURL, encoding: .utf8)
                == HolyAgentStateBridge.codexNotifyAdapter(helperURL: fixture.resolvedHelperURL)
        )
        #expect(
            try String(contentsOf: fixture.openCodeURL, encoding: .utf8)
                == HolyAgentStateBridge.openCodePlugin(helperURL: fixture.resolvedHelperURL)
        )
        // The upgrade changes no hook command and no byte of user content.
        #expect(try Data(contentsOf: fixture.claudeURL) == currentClaude)
        #expect(try Data(contentsOf: fixture.codexURL) == currentCodex)
        #expect(try String(contentsOf: fixture.codexConfigURL, encoding: .utf8) == currentConfig)
        #expect(currentConfig.hasSuffix(originalCodexConfig))

        let settled = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .inspect, home: fixture.home
        )
        #expect(settled.result.state == .installed)
    }

    @Test func aHostOnThePreviousGenerationCanBeRemovedWithoutUpgradingFirst() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let originalCodexConfig = "model = \"gpt-5.4\"\n"
        try fixture.write(originalCodexConfig, to: fixture.codexConfigURL)
        _ = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(action: .install, home: fixture.home)
        try fixture.rewindToPreviousGeneration()

        let removed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .remove, home: fixture.home
        )
        #expect(removed.result.state == .notInstalled)
        #expect(try String(contentsOf: fixture.codexConfigURL, encoding: .utf8) == originalCodexConfig)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.codexNotifyAdapterURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.openCodeURL.path))
    }

    // Recognizing an older Holy marker must not become a way to overwrite
    // someone else's file: the adapter is executed, so its body has to match
    // byte for byte, and the notify line has to be Holy's own.
    @Test func anOlderMarkerOverForeignContentStillFailsClosed() async throws {
        for tamper in [Fixture.Tamper.adapterBody, .notifyLine, .futureGeneration] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            _ = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
                action: .install, home: fixture.home
            )
            try fixture.rewindToPreviousGeneration()
            try fixture.apply(tamper)
            let helperBefore = try Data(contentsOf: fixture.helperURL)
            let adapterBefore = try Data(contentsOf: fixture.codexNotifyAdapterURL)
            let configBefore = try Data(contentsOf: fixture.codexConfigURL)

            let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
                action: .install, home: fixture.home
            )
            guard case .blocked = result.result.state else {
                Issue.record("\(tamper) must block the upgrade, got \(result.result.state)")
                continue
            }
            #expect(try Data(contentsOf: fixture.helperURL) == helperBefore)
            #expect(try Data(contentsOf: fixture.codexNotifyAdapterURL) == adapterBefore)
            #expect(try Data(contentsOf: fixture.codexConfigURL) == configBefore)
        }
    }

    @Test func symlinkOutsideRemoteHomeFailsClosed() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outside = fixture.root.appendingPathComponent("outside.json")
        try Data("{\"outside\":true}\n".utf8).write(to: outside)
        try FileManager.default.createDirectory(
            at: fixture.claudeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: fixture.claudeURL,
            withDestinationURL: outside
        )
        let outsideBefore = try Data(contentsOf: outside)

        let result = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install,
            home: fixture.home
        )

        guard case .blocked = result.result.state else {
            Issue.record("A symlink escaping the remote home must block installation")
            return
        }
        #expect(try Data(contentsOf: outside) == outsideBefore)
        #expect(!FileManager.default.fileExists(atPath: fixture.helperURL.path))
    }
}

private final class Fixture {
    let root: URL
    let home: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-remote-agent-state-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    var claudeURL: URL {
        home.appendingPathComponent(".claude/settings.json")
    }

    var codexURL: URL {
        home.appendingPathComponent(".codex/hooks.json")
    }

    var codexConfigURL: URL {
        home.appendingPathComponent(".codex/config.toml")
    }

    var helperURL: URL {
        home.appendingPathComponent(".local/share/holy-ghostty/agent-state-hook.sh")
    }

    var openCodeURL: URL {
        home.appendingPathComponent(".config/opencode/plugins/holy-agent-state.ts")
    }

    var codexNotifyAdapterURL: URL {
        home.appendingPathComponent(
            ".local/share/holy-ghostty/\(HolyAgentStateBridge.codexNotifyAdapterFileName)"
        )
    }

    /// The helper path as the transaction resolves it: `realpath` of home,
    /// which keeps the `/private` prefix Foundation's resolver drops.
    var resolvedHelperURL: URL {
        let resolved = realpath(home.path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? home.path
        return URL(fileURLWithPath: resolved, isDirectory: true)
            .appendingPathComponent(".local/share/holy-ghostty/agent-state-hook.sh")
    }

    enum Tamper {
        case adapterBody
        case notifyLine
        case futureGeneration
    }

    /// The generation hosts run today, read from the installed helper's
    /// marker on 2026-11-06. It is two behind the current one: generation 8
    /// did not pass independent review.
    static let installedGeneration = 7

    /// Rewrites every Holy-owned artifact as that generation left it: the
    /// same files under the older marker, and a helper whose body differs.
    func rewindToPreviousGeneration() throws {
        let previous = Self.installedGeneration
        try restamp(helperURL, prefix: HolyAgentStateBridge.helperOwnershipMarkerPrefix, generation: previous)
        try write(
            try String(contentsOf: helperURL, encoding: .utf8) + "# body as generation \(previous) wrote it\n",
            to: helperURL
        )
        try restamp(openCodeURL, prefix: HolyAgentStateBridge.openCodePluginOwnershipMarkerPrefix, generation: previous)
        try restamp(
            codexNotifyAdapterURL,
            prefix: HolyAgentStateBridge.codexNotifyAdapterOwnershipMarkerPrefix,
            generation: previous
        )
        try restamp(
            codexConfigURL,
            prefix: HolyAgentStateBridge.codexNotifyConfigurationMarkerPrefix,
            generation: previous
        )
    }

    func apply(_ tamper: Tamper) throws {
        switch tamper {
        case .adapterBody:
            try write(
                try String(contentsOf: codexNotifyAdapterURL, encoding: .utf8) + "import os  # not Holy's line\n",
                to: codexNotifyAdapterURL
            )
        case .notifyLine:
            var lines = try String(contentsOf: codexConfigURL, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            lines[1] = "notify = [\"/usr/local/bin/someone-elses-notifier\"]"
            try write(lines.joined(separator: "\n"), to: codexConfigURL)
        case .futureGeneration:
            try restamp(
                helperURL,
                prefix: HolyAgentStateBridge.helperOwnershipMarkerPrefix,
                generation: HolyAgentStateBridge.generationVersion + 1,
                from: Self.installedGeneration
            )
        }
    }

    private func restamp(
        _ url: URL,
        prefix: String,
        generation: Int,
        from current: Int = HolyAgentStateBridge.generationVersion
    ) throws {
        let contents = try String(contentsOf: url, encoding: .utf8)
        let marker = "\(prefix)\(current)\n"
        try #require(contents.components(separatedBy: marker).count == 2, "\(url.lastPathComponent) has one marker line")
        try write(contents.replacingOccurrences(of: marker, with: "\(prefix)\(generation)\n"), to: url)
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
        return hooks.keys.sorted().flatMap { event -> [String] in
            guard let groups = hooks[event] as? [[String: Any]] else { return [] }
            return groups.flatMap { group in
                (group["hooks"] as? [[String: Any]] ?? []).compactMap {
                    $0["command"] as? String
                }
            }
        }
    }
}
