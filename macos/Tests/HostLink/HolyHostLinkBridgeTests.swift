import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyHostLinkBridgeTests {
    @Test(arguments: ["droid", "cursor", "amp", "opencode"])
    func nativeMetadataAdmitsNewSourcesAndBoundedModelSyntax(source: String) throws {
        let conversation = "T-019b1234-5678-7abc-9def-0123456789ab"
        let owner = "v1|\(source)|123|1|456|789|" + String(repeating: "a", count: 24) + "|" + conversation
        var row = ["socket_id": "fixture", "server_epoch": String(repeating: "a", count: 64),
                   "session_id": "$0", "session_created": "1", "window_id": "@0", "pane_id": "%0",
                   "socket_path": "/fixture", "socket_owner": String(getuid()), "session_name": "fixture",
                   "session_attached": "0", "session_windows": "1",
                   "pid": "123", "start_time": "1", "pane_pid": "456", "pane_dead": "0",
                   "@holy_hook_owner_v1": owner]
        func decode(_ model: String) throws -> HolyHarnessMetadata? {
            let metadata: [String: Any] = ["version": 1, "source": source, "conversation": conversation,
                "owner": owner, "observed_ms": 200, "model_observed_ms": 100, "model": model]
            row["@holy_harness_metadata_v1"] = try JSONSerialization.data(withJSONObject: metadata).base64EncodedString()
            return HolyHarnessMetadata(pane: try HolyHostLinkPane(JSONEncoder().encode(row)))
        }
        for model in ["gpt-6-astra[effort=high]", "provider/model", "model[effort=high,speed=fast]"] {
            #expect(try decode(model)?.model == model)
        }
        for model in ["model|forged", "model\nforged", String(repeating: "x", count: 129)] {
            #expect(try decode(model) == nil)
        }
        #expect(HolyHarnessSessionIdentity.matches(conversation, "amp-019b123456787abc"))
        #expect(!HolyHarnessSessionIdentity.matches(conversation, "amp-0123456789ab"))
    }

    @Test func newObserversRoundTripThroughTheRealManifestAndHostLink() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        do {
            _ = try await fixture.read(registry, owner: "observer-test", journal: false)
            let home = try await registry.perform(route: fixture.route,
                operation: .init(kind: .bridgeHome, arguments: [:], budgetMilliseconds: 10_000))
            let path = try home.require("home")
            let helper = URL(fileURLWithPath: path).appendingPathComponent(".local/share/holy-ghostty/agent-state-hook.sh")
            let args = ["expected_home": path, "uid": try home.require("uid"), "host_boot_id": try home.require("host_boot_id")]
            var order: UInt64 = 0
            func transaction(_ runtime: String, _ action: String) async throws -> [String: Any] {
                let manifest = try JSONSerialization.jsonObject(with: HolyAgentStateBridge.remoteInstallationManifest(helperURL: helper, runtime: runtime))
                var arguments = args
                let mutate = action != "inspect"
                if mutate { order += 1; arguments["action_id"] = UUID().uuidString }
                let kind: HolyHostLinkOperation.Kind = action == "install" ? .bridgeInstall : action == "remove" ? .bridgeRemove : .bridgeProbe
                let body = try JSONSerialization.data(withJSONObject: ["action": action, "expectedHome": path, "manifest": manifest])
                let result = try await registry.perform(route: fixture.route, operation: .init(kind: kind,
                    arguments: arguments, budgetMilliseconds: 20_000,
                    operationID: mutate ? UUID() : nil, operationOrder: mutate ? order : nil, body: body))
                let stdout = try result.require("stdout")
                #expect(!stdout.contains("PRIVATE"))
                return try #require(JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any])
            }
            for runtime in ["droid", "cursor", "amp"] {
                let relative = runtime == "droid" ? ".factory/settings.json" : runtime == "cursor" ? ".cursor/hooks.json" : ".config/amp/plugins/holy-agent-state.ts"
                let target = fixture.folder.appendingPathComponent(relative)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                var original: [String: Any] = ["private": "PRIVATE-setting"]
                if runtime == "droid" {
                    original["hooks"] = [
                        "SessionStart": [["hooks": [["type": "command", "command": "agent-do keep PRIVATE"]]]],
                        "PostToolUse": [["matcher": "Write|Edit", "hooks": [["type": "command"]]]],
                        "claudeHooksImported": true,
                        "importedClaudeHooks": ["echo PRIVATE"],
                    ]
                } else if runtime == "cursor" {
                    original["version"] = 1
                    original["hooks"] = ["sessionStart": [["command": "agent-do keep PRIVATE", "timeout": 9]]]
                }
                if runtime != "amp" {
                    try JSONSerialization.data(withJSONObject: original).write(to: target)
                } else {
                    try "// foreign PRIVATE plugin\n".write(to: target, atomically: true, encoding: .utf8)
                    #expect(try await transaction(runtime, "install")["ok"] as? Bool == false)
                    #expect(try String(contentsOf: target, encoding: .utf8) == "// foreign PRIVATE plugin\n")
                    // A prior owned generation is the supported upgrade path.
                    try "\(HolyAgentStateBridge.ampPluginOwnershipMarkerPrefix)20\n// prior owned plugin\n"
                        .write(to: target, atomically: true, encoding: .utf8)
                }
                #expect(try await transaction(runtime, "install")["state"] as? String == "installed")
                #expect(try await transaction(runtime, "inspect")["state"] as? String == "installed")
                let installed = try Data(contentsOf: target)
                if runtime == "amp" {
                    #expect(installed == Data(HolyAgentStateBridge.ampPlugin(helperURL: helper).utf8))
                } else {
                    let local = try runtime == "droid"
                        ? HolyAgentStateBridge.mergingDroidSettings(original, helperURL: helper)
                        : HolyAgentStateBridge.mergingCursorHooks(original, helperURL: helper)
                    #expect(try JSONSerialization.jsonObject(with: installed) as? NSDictionary == local as NSDictionary)
                }
                #expect(try await transaction(runtime, "install")["state"] as? String == "installed")
                #expect(try Data(contentsOf: target) == installed)
                #expect(try await transaction(runtime, "remove")["state"] as? String == "not-installed")
                #expect(try await transaction(runtime, "inspect")["state"] as? String == "not-installed")
                if runtime == "amp" {
                    #expect(!FileManager.default.fileExists(atPath: target.path))
                } else {
                    #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? NSDictionary == original as NSDictionary)
                }
                // Reinstallation is byte-identical, not an accumulation of handlers.
                #expect(try await transaction(runtime, "install")["state"] as? String == "installed")
                #expect(try Data(contentsOf: target) == installed)
            }
            await registry.remove(route: fixture.route)
            try await fixture.close()
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
    }

    @Test func observerGeneratorsRejectForeignShapesAndQuoteAbsolutePaths() throws {
        let helper = URL(fileURLWithPath: "/fixture/a 'quoted' home/agent-state-hook.sh")
        let cursor = try HolyAgentStateBridge.mergingCursorHooks([:], helperURL: helper)
        let hooks = try #require(cursor["hooks"] as? [String: [[String: Any]]])
        #expect(Set(hooks.keys) == ["sessionStart", "beforeSubmitPrompt", "preToolUse", "afterFileEdit", "afterShellExecution", "stop"])
        for handlers in hooks.values {
            let command = try #require(handlers.first?["command"] as? String)
            #expect(command.hasPrefix(HolyHostStateMirror.quote(helper.path)))
            #expect(command.hasSuffix(" --native --observer"))
            #expect(HolyAgentStateBridge.isOwnedHookCommand(command, helperURL: helper, source: "cursor"))
            #expect(!HolyAgentStateBridge.isOwnedHookCommand(command + " && echo foreign", helperURL: helper, source: "cursor"))
        }
        #expect(throws: (any Error).self) { try HolyAgentStateBridge.mergingCursorHooks(["version": true], helperURL: helper) }
        #expect(throws: (any Error).self) { try HolyAgentStateBridge.mergingCursorHooks(["version": 2], helperURL: helper) }
        #expect(!HolyAgentStateBridge.isOwnedAmpPlugin("// user plugin", helperURL: helper))
        let plugin = HolyAgentStateBridge.ampPlugin(helperURL: helper)
        #expect(HolyAgentStateBridge.isOwnedAmpPlugin(plugin, helperURL: helper))
        #expect(!HolyAgentStateBridge.isOwnedAmpPlugin(plugin + "// user change", helperURL: helper))
        #expect(plugin.contains("timeout: 2000"))
        #expect(plugin.contains("stdio: 'ignore'"))
    }

    @Test func ampPluginExecutesSilentlyWithoutChangingToolOrTurnResults() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("holy-amp-plugin-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("observer helper.sh")
        let calls = folder.appendingPathComponent("calls")
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \(HolyHostStateMirror.quote(calls.path))\necho PRIVATE\necho PRIVATE >&2\n"
            .write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        try HolyAgentStateBridge.ampPlugin(helperURL: helper)
            .write(to: folder.appendingPathComponent("plugin.ts"), atomically: true, encoding: .utf8)
        let runner = folder.appendingPathComponent("runner.mjs")
        try """
        import assert from 'node:assert/strict'
        import plugin from './plugin.ts'
        const handlers = new Map()
        plugin({on: (event, handler) => handlers.set(event, handler)})
        const thread = {id: 'T-019b1234-5678-7abc-9def-0123456789ab'}
        handlers.get('session.start')({thread})
        assert.deepEqual(handlers.get('agent.start')({thread}), {})
        assert.deepEqual(handlers.get('tool.call')({thread}), {action: 'allow'})
        assert.equal(handlers.get('tool.result')({thread, status: 'error', output: 'PRIVATE'}), undefined)
        assert.equal(handlers.get('agent.end')({thread, status: 'done'}), undefined)
        assert.equal(handlers.get('agent.end')({thread, status: 'error'}), undefined)
        assert.equal(handlers.get('agent.end')({thread, status: 'cancelled'}), undefined)
        handlers.get('tool.call')({thread: {id: 'T-unrelated-subagent'}})
        """.write(to: runner, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", "--experimental-strip-types", runner.path]
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(stdout.fileHandleForReading.readDataToEndOfFile().isEmpty)
        #expect(stderr.fileHandleForReading.readDataToEndOfFile().isEmpty)
        let rows = try String(contentsOf: calls, encoding: .utf8).split(separator: "\n")
        #expect(rows.count == 7)
        #expect(rows.allSatisfy { $0.hasSuffix(" --observer") && !$0.contains("PRIVATE") && !$0.contains("unrelated") })
        #expect(rows.contains { $0.contains("amp finished turn-finished") })
        #expect(rows.contains { $0.contains("amp failed turn-failed") })
        #expect(rows.contains { $0.contains("amp idle interrupted") })
    }

    // mn-54c1ae: run the original settings-preservation invariant through the
    // real Swift manifest and Host Link transaction without an app test host.
    @Test func remoteTransactionPreservesUnrelatedSettingsWithoutReturningThem() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let settings = fixture.folder.appendingPathComponent(".claude/settings.json")
        let hooks = fixture.folder.appendingPathComponent(".codex/hooks.json")
        let config = fixture.folder.appendingPathComponent(".codex/config.toml")
        let secret = "TOP-SECRET-REMOTE-VALUE"
        let originalClaude: [String: Any] = [
            "model": "opus", "env": ["PRIVATE_TOKEN": secret],
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "keep-claude-hook"]]]]],
        ]
        let originalCodex: [String: Any] = [
            "trust": ["external": true],
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "keep-codex-hook"]]]]],
        ]
        let originalConfig = "# \(secret) stays remote\nmodel = \"gpt-5.4\"\n\n[tui]\nnotifications = true\n"
        do {
            for (url, value) in [(settings, originalClaude), (hooks, originalCodex)] {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: url)
            }
            try Data(originalConfig.utf8).write(to: config)
            _ = try await fixture.read(registry, owner: "bridge-test", journal: false)
            let home = try await registry.perform(route: fixture.route,
                operation: .init(kind: .bridgeHome, arguments: [:], budgetMilliseconds: 10_000))
            let path = try home.require("home")
            let helper = URL(fileURLWithPath: path).appendingPathComponent(".local/share/holy-ghostty/agent-state-hook.sh")
            let manifest = try #require(JSONSerialization.jsonObject(
                with: HolyAgentStateBridge.remoteInstallationManifest(helperURL: helper)) as? [String: Any])
            let args = ["expected_home": path, "uid": try home.require("uid"),
                        "host_boot_id": try home.require("host_boot_id")]
            func transaction(_ kind: HolyHostLinkOperation.Kind, action: String, state: String, order: UInt64? = nil) async throws {
                var arguments = args
                if order != nil { arguments["action_id"] = UUID().uuidString }
                let body = try JSONSerialization.data(withJSONObject: ["action": action, "expectedHome": path, "manifest": manifest], options: [.sortedKeys])
                let result = try await registry.perform(route: fixture.route, operation: .init(kind: kind,
                    arguments: arguments, budgetMilliseconds: 20_000,
                    operationID: order.map { _ in UUID() }, operationOrder: order, body: body))
                #expect(try result.require("exit_code") == "0")
                let stdout = try result.require("stdout")
                let stderr = try result.require("stderr")
                for privateValue in [secret, "keep-claude-hook", "keep-codex-hook"] {
                    #expect(!stdout.contains(privateValue))
                    #expect(!stderr.contains(privateValue))
                }
                let response = try #require(JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any])
                #expect(response["ok"] as? Bool == true)
                #expect(response["state"] as? String == state)
                #expect(response["manualTrust"] as? [String] == (state == "installed" ? ["codex"] : []))
            }
            try await transaction(.bridgeProbe, action: "inspect", state: "not-installed")
            try await transaction(.bridgeInstall, action: "install", state: "installed", order: 1)
            #expect(FileManager.default.isExecutableFile(atPath: helper.path))
            let installedClaude = try String(contentsOf: settings, encoding: .utf8)
            #expect(installedClaude.contains(secret) && installedClaude.contains("keep-claude-hook"))
            // The historical failure stacked and orphaned this generated hook.
            #expect(installedClaude.contains(HolyAgentStateBridge.watcherHookCommandMarker))
            #expect(try String(contentsOf: hooks, encoding: .utf8).contains("keep-codex-hook"))
            #expect(try String(contentsOf: config, encoding: .utf8).hasSuffix(originalConfig))
            let installedFiles = try [settings, hooks, config].map { try Data(contentsOf: $0) }
            try await transaction(.bridgeInstall, action: "install", state: "installed", order: 2)
            #expect(try [settings, hooks, config].map { try Data(contentsOf: $0) } == installedFiles)
            try await transaction(.bridgeProbe, action: "inspect", state: "installed")
            try await transaction(.bridgeRemove, action: "remove", state: "not-installed", order: 3)
            try await transaction(.bridgeProbe, action: "inspect", state: "not-installed")
            for (url, original) in [(settings, originalClaude), (hooks, originalCodex)] {
                let remaining = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary)
                #expect(remaining == original as NSDictionary)
            }
            #expect(try String(contentsOf: config, encoding: .utf8) == originalConfig)
            #expect(!FileManager.default.fileExists(atPath: helper.path))
            for declaration in try #require(manifest["exactFiles"] as? [[String: Any]]) {
                let relativePath = try #require(declaration["relativePath"] as? String)
                #expect(!FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent(relativePath).path))
            }
            #expect(try fixture.sshSessionCount() == 1)
            let ended = try #require(await registry.remove(route: fixture.route))
            #expect(ended.started == ended.reaped && ended.openDescriptors == 0)
            #expect(try fixture.tmux(["display-message", "-p", "-t", "preserved", "#{session_id}"]) == "$0")
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }
}
