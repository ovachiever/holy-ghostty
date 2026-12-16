import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyHostLinkBridgeTests {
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
