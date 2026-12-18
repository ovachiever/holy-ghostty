import Foundation
import Testing
@testable import Ghostty

private let openCodePluginNodePath = "/opt/homebrew/bin/node"

private let holyAgentStateRealTmuxURL: URL? = {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", "command -v tmux"]
    process.standardOutput = output
    process.standardError = Pipe()
    do {
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let path = String(
                data: output.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
              )?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    } catch {
        return nil
    }
}()

struct HolyAgentStateBridgeTests {
    @Test func antigravityRemoteManifestInstallsUpgradesAndRemovesOnlyOwnedFiles() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("holy-agy-remote-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let hooks = home.appendingPathComponent(".gemini/config/hooks.json")
        try FileManager.default.createDirectory(at: hooks.deletingLastPathComponent(), withIntermediateDirectories: true)
        let foreign: [String: Any] = ["agent-do": ["Stop": [["command": "keep-agent-do"]]],
            "personal-hooks": ["PreInvocation": [["command": "keep-personal"]]]]
        var initial = foreign
        initial["holy-and-agent-do"] = ["enabled": false, "Stop": [["command": "python3 /old/gemini-hook-bridge.py"]]]
        try canonicalJSON(initial).write(to: hooks)
        let installed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install, home: home, runtime: "antigravity")
        #expect(installed.result.state == .installed)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: hooks)) as? [String: Any])
        #expect(object["holy-ghostty"] != nil)
        #expect(object["holy-and-agent-do"] == nil)
        for key in foreign.keys {
            #expect(try canonicalJSON(object[key] as? [String: Any] ?? [:]) == canonicalJSON(foreign[key] as? [String: Any] ?? [:]))
        }
        let helper = home.appendingPathComponent(".local/share/holy-ghostty/agent-state-hook.sh")
        let adapter = HolyAgentStateBridge.antigravityAdapterURL(helperURL: helper)
        let content = try String(contentsOf: adapter, encoding: .utf8)
        let old = content.replacingOccurrences(of: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix +
            String(HolyAgentStateBridge.generationVersion), with: HolyAgentStateBridge.antigravityAdapterOwnershipMarkerPrefix + "12")
        try old.write(to: adapter, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: adapter.path)
        let repaired = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .install, home: home, runtime: "antigravity")
        #expect(repaired.result.state == .installed)
        #expect(try String(contentsOf: adapter, encoding: .utf8) == content)
        #expect(try FileManager.default.attributesOfItem(atPath: adapter.path)[.posixPermissions] as? Int == 0o700)
        let removed = try await HolyRemoteAgentStateBridgeService.runTransactionForTesting(
            action: .remove, home: home, runtime: "antigravity")
        #expect(removed.result.state == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: adapter.path))
        let result = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: hooks)) as? [String: Any])
        #expect(try canonicalJSON(result) == canonicalJSON(foreign))
    }

    @Test func antigravityAdapterUsesVerifiedNativeLifecycleAndAllowReplies() throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: "gemini")
        defer { fixture.remove() }
        let helper = fixture.root.appendingPathComponent("agent-state-hook.sh")
        let adapter = HolyAgentStateBridge.antigravityAdapterURL(helperURL: helper)
        try HolyAgentStateBridge.antigravityAdapter(helperURL: helper).write(to: adapter, atomically: true, encoding: .utf8)
        let events = ["SessionStart", "Initialize", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"]
        for name in events {
            let isInitialize = name == "Initialize"
            let event = isInitialize ? "PreInvocation" : name
            let payload: [String: Any] = ["hookEventName": event, "conversationId": "antigravity-root",
                "modelName": "gemini-4-neon", "cwd": "/fixture/project", "fullyIdle": true,
                "lastUserInput": isInitialize ? "Initialize this terminal binding only; no assignment is admitted." : "SECRET PROMPT",
                "transcriptPath": "/never-open-this",
                "toolCall": ["name": "schedule", "args": ["delaySeconds": 30, "prompt": "SECRET SCHEDULE"]]]
            let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [adapter.path]
            process.environment = ["HOME": fixture.root.path, "PATH": "\(fixture.root.path)/bin:/usr/bin:/bin",
                "TMUX": "\(fixture.root.path)/socket,1,0", "TMUX_PANE": "%1",
                "HOLY_AGENT_STATE_TTY": fixture.root.appendingPathComponent("tty-capture").path,
                "HOLY_HOST_STATE_DATABASE": fixture.root.appendingPathComponent("host.sqlite3").path,
                "HOLY_FAKE_TMUX_STATE_DIR": fixture.root.appendingPathComponent("tmux-state").path,
                "HOLY_FAKE_TMUX_RUNTIME": "gemini"]
            process.standardInput = input; process.standardOutput = output; process.standardError = errors
            input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: payload))
            try input.fileHandleForWriting.close()
            try process.run()
            let reply = try #require(JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as? [String: String])
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            let expected = isInitialize ? ["terminationBehavior": "terminate"] : ["PreToolUse", "Stop"].contains(event) ? ["decision": "allow"] : [:]
            #expect(reply == expected)
            let latest = try fixture.latest()
            #expect(latest.source == "gemini")
            #expect(latest.sessionID == "antigravity-root")
            #expect(latest.lifecycle == (event == "SessionStart" || isInitialize ? .idle : event == "Stop" ? .finished : .working))
            #expect(fixture.register("@holy_hook_owner_v1")?.hasSuffix("|antigravity-root") == true)
            #expect(fixture.register("@holy_model_label") == "gemini-4-neon")
            if event == "PostToolUse" {
                #expect(fixture.register("@holy_watcher_v1")?.hasPrefix("v1|gemini|watching|") == true)
            }
        }
        #expect(try fixture.ttyBytes().range(of: Data("SECRET".utf8)) == nil)
    }

    @Test func antigravityManifestAndMergePreserveForeignGroupsAndRetireDisabledBridge() throws {
        let helper = URL(fileURLWithPath: "/fixture/.local/share/holy-ghostty/agent-state-hook.sh")
        let original: [String: Any] = ["agent-do": ["enabled": true], "personal-hooks": ["enabled": false],
            "holy-and-agent-do": ["enabled": false, "Stop": [["command": "python3 /old/gemini-hook-bridge.py"]]]]
        let merged = try HolyAgentStateBridge.mergingAntigravityHooks(original, helperURL: helper)
        #expect(merged["holy-and-agent-do"] == nil)
        #expect(try canonicalJSON(merged["agent-do"] as? [String: Any] ?? [:]) == canonicalJSON(original["agent-do"] as? [String: Any] ?? [:]))
        #expect(try canonicalJSON(merged) == canonicalJSON(HolyAgentStateBridge.mergingAntigravityHooks(merged, helperURL: helper)))
        for runtime in ["antigravity", "gemini"] {
            let manifest = try #require(JSONSerialization.jsonObject(with:
                HolyAgentStateBridge.remoteInstallationManifest(helperURL: helper, runtime: runtime)) as? [String: Any])
            let documents = try #require(manifest["hookDocuments"] as? [[String: Any]])
            #expect(documents.count == 1)
            #expect(documents[0]["relativePath"] as? String == ".gemini/config/hooks.json")
            let files = try #require(manifest["exactFiles"] as? [[String: Any]])
            #expect(files.count == 1)
            #expect(files[0]["mode"] as? Int == 0o700)
            #expect(files[0]["content"] as? String == HolyAgentStateBridge.antigravityAdapter(helperURL: helper))
        }
    }

    @Test func siblingHelperPathsMigrateCleanlyAcrossApplicationSupportAndLocalShareWhileRejectingForeignPaths() throws {
        let appSupportHelper = URL(fileURLWithPath: "/Users/studio/Library/Application Support/Holy Ghostty/agent-state-hook.sh")
        let localShareHelper = URL(fileURLWithPath: "/Users/studio/.local/share/holy-ghostty/agent-state-hook.sh")
        let nonStandardized = URL(fileURLWithPath: "/Users/studio/work/../.local/share/holy-ghostty/agent-state-hook.sh")

        #expect(HolyAgentStateBridge.alternateHelperURL(for: appSupportHelper)?.path == localShareHelper.path)
        #expect(HolyAgentStateBridge.alternateHelperURL(for: localShareHelper)?.path == appSupportHelper.path)
        #expect(HolyAgentStateBridge.alternateHelperURL(for: nonStandardized)?.path == appSupportHelper.path)
        #expect(HolyAgentStateBridge.alternateHelperURL(for: URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")) == nil)
        #expect(HolyAgentStateBridge.alternateHelperURL(for: URL(fileURLWithPath: "/.local/share/holy-ghostty/agent-state-hook.sh")) == nil)
        #expect(
            HolyAgentStateBridge.alternateHelperURL(
                for: URL(fileURLWithPath: "/Library/Application Support/Holy Ghostty/agent-state-hook.sh")
            ) == nil
        )

        // Antigravity hooks installed remotely (.local/share) upgrade cleanly to local (Application Support) and vice versa.
        let foreign: [String: Any] = ["agent-do": ["Stop": [["command": "keep-agent-do"]]]]
        let remoteAgy = try HolyAgentStateBridge.mergingAntigravityHooks(foreign, helperURL: localShareHelper)
        let upgradedLocalAgy = try HolyAgentStateBridge.mergingAntigravityHooks(remoteAgy, helperURL: appSupportHelper)
        let expectedLocalAgy = try HolyAgentStateBridge.mergingAntigravityHooks(foreign, helperURL: appSupportHelper)
        #expect(try canonicalJSON(upgradedLocalAgy) == canonicalJSON(expectedLocalAgy))
        let localStopCommand = (((upgradedLocalAgy["holy-ghostty"] as? [String: Any])?["Stop"] as? [[String: Any]])?
            .first?["command"] as? String)
        let expectedLocalAdapter = HolyAgentStateBridge.antigravityAdapterURL(helperURL: appSupportHelper).path
        let remoteAdapter = HolyAgentStateBridge.antigravityAdapterURL(helperURL: localShareHelper).path
        #expect(localStopCommand?.contains(expectedLocalAdapter) == true)
        #expect(localStopCommand?.contains(remoteAdapter) == false)

        let upgradedRemoteAgy = try HolyAgentStateBridge.mergingAntigravityHooks(upgradedLocalAgy, helperURL: localShareHelper)
        #expect(try canonicalJSON(upgradedRemoteAgy) == canonicalJSON(remoteAgy))

        let removedFromSibling = try HolyAgentStateBridge.mergingAntigravityHooks(
            remoteAgy,
            helperURL: appSupportHelper,
            removing: true
        )
        #expect(try canonicalJSON(removedFromSibling) == canonicalJSON(foreign))

        // Foreign or different-home commands inside holy-ghostty still fail closed.
        let otherUserHelper = URL(fileURLWithPath: "/Users/other/.local/share/holy-ghostty/agent-state-hook.sh")
        let otherUserAgy = try HolyAgentStateBridge.mergingAntigravityHooks([:], helperURL: otherUserHelper)
        #expect(throws: HolyAgentStateBridgeError.malformedHookHandlers("holy-ghostty")) {
            _ = try HolyAgentStateBridge.mergingAntigravityHooks(otherUserAgy, helperURL: appSupportHelper)
        }
        var mixedAgy = remoteAgy
        var mixedGroup = try #require(mixedAgy["holy-ghostty"] as? [String: Any])
        mixedGroup["Stop"] = [["type": "command", "command": "/usr/bin/python3 '/tmp/foreign.py'", "timeout": 15]]
        mixedAgy["holy-ghostty"] = mixedGroup
        #expect(throws: HolyAgentStateBridgeError.malformedHookHandlers("holy-ghostty")) {
            _ = try HolyAgentStateBridge.mergingAntigravityHooks(mixedAgy, helperURL: appSupportHelper)
        }

        // Claude and Codex hooks replace sibling-directory Holy commands in place without stacking duplicates.
        let initialClaude: [String: Any] = [
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "keep-foreign-stop"]]]]],
        ]
        let remoteClaude = try HolyAgentStateBridge.mergingClaudeSettings(initialClaude, helperURL: localShareHelper)
        let upgradedLocalClaude = try HolyAgentStateBridge.mergingClaudeSettings(remoteClaude, helperURL: appSupportHelper)
        let claudeCommands = hookCommands(in: upgradedLocalClaude)
        #expect(claudeCommands.contains("keep-foreign-stop"))
        #expect(!claudeCommands.contains(where: { $0.contains(localShareHelper.path) }))
        #expect(claudeCommands.filter { $0.contains(appSupportHelper.path) }.count == 10)
        #expect(
            !HolyAgentStateBridge.isOwnedHookCommand(
                "'\(otherUserHelper.path)' claude working user-prompt --native",
                helperURL: appSupportHelper,
                source: HolyAgentStateSource.claude
            )
        )
    }

    @Test func claudeMergePreservesUnrelatedSettingsHooksAndHandlers() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy Ghostty/agent-state-hook.sh")
        let settings: [String: Any] = [
            "model": "opus",
            "permissions": ["defaultMode": "acceptEdits"],
            "hooks": [
                "Stop": [
                    [
                        "matcher": "custom",
                        "hooks": [
                            ["type": "command", "command": "touch /tmp/keep-me"],
                            ["type": "prompt", "prompt": "keep this too"],
                        ],
                    ],
                ],
                "PreCompact": [
                    [
                        "hooks": [
                            ["type": "command", "command": "backup-context"],
                        ],
                    ],
                ],
            ],
        ]

        let merged = try HolyAgentStateBridge.mergingClaudeSettings(
            settings,
            helperURL: helperURL
        )

        #expect(merged["model"] as? String == "opus")
        #expect((merged["permissions"] as? [String: Any])?["defaultMode"] as? String == "acceptEdits")
        let commands = hookCommands(in: merged)
        #expect(commands.contains("touch /tmp/keep-me"))
        #expect(commands.contains("backup-context"))
        #expect(commands.contains(where: { $0.contains(" claude working user-prompt") }))
        #expect(commands.contains(where: { $0.contains(" claude needs-user permission") }))
        #expect(commands.contains(where: { $0.contains(" claude finished idle-finished") }))
        #expect(commands.contains(where: { $0.contains(" claude ended session-ended") }))
        #expect(commands.contains(where: { $0.contains(" claude finished turn-finished") }))
        #expect(promptHandlers(in: merged).contains("keep this too"))
    }

    @Test func mergeIsIdempotentAndReplacesOnlyExactOwnedCommands() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let customNearMatch = "echo '\(helperURL.path)' claude working user-prompt"
        let initial: [String: Any] = [
            "hooks": [
                "Stop": [
                    ["hooks": [["type": "command", "command": customNearMatch]]],
                ],
            ],
        ]

        let once = try HolyAgentStateBridge.mergingClaudeSettings(initial, helperURL: helperURL)
        let twice = try HolyAgentStateBridge.mergingClaudeSettings(once, helperURL: helperURL)

        #expect(try canonicalJSON(once) == canonicalJSON(twice))
        #expect(hookCommands(in: twice).contains(customNearMatch))
        let owned = hookCommands(in: twice).filter {
            HolyAgentStateBridge.isOwnedHookCommand(
                $0,
                helperURL: helperURL,
                source: HolyAgentStateSource.claude
            )
        }
        #expect(owned.count == 10)
    }

    @Test func generatedMappingsUseOnlyAuthoritativeHarnessEvents() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let claude = try HolyAgentStateBridge.mergingClaudeSettings([:], helperURL: helperURL)
        let claudeCommands = hookCommands(in: claude)
        let claudeHooks = try #require(claude["hooks"] as? [String: Any])
        let codex = try HolyAgentStateBridge.mergingCodexHooks([:], helperURL: helperURL)
        let codexCommands = hookCommands(in: codex)

        #expect(claudeHooks["PreToolUse"] == nil)
        #expect(claudeHooks["PermissionRequest"] == nil)
        #expect(claudeHooks["Stop"] != nil)
        #expect(claudeCommands.contains(where: { $0.contains(" claude needs-user permission") }))
        #expect(claudeCommands.contains(where: { $0.contains(" claude finished idle-finished") }))
        #expect(claudeCommands.contains(where: { $0.contains(" claude failed turn-failed") }))
        #expect(claudeCommands.contains(where: { $0.contains(" claude finished turn-finished") }))
        #expect(!claudeCommands.contains(where: { $0.contains(" claude needs-user question") }))
        #expect((codex["hooks"] as? [String: Any])?["Stop"] == nil)
        #expect((codex["hooks"] as? [String: Any])?["PreToolUse"] == nil)
        #expect((codex["hooks"] as? [String: Any])?["PermissionRequest"] == nil)
        #expect(!codexCommands.contains(where: { $0.contains(" codex finished ") }))
        #expect(!codexCommands.contains(where: { $0.contains(" codex needs-user ") }))
        #expect(codexCommands.contains(where: { $0.contains(" codex working tool-complete") }))
    }

    // Revised contract (2026-07-21): Stop publishes finished. A parallel
    // sibling hook can block the stop, but that transient false finished
    // self-corrects on the next working envelope; the old idle_prompt-only
    // design left focused sessions permanently stuck on working because the
    // idle notification never fires while the terminal is watched.
    @Test func claudeStopPublishesFinishedAndPreservesForeignStopHooks() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let customStop = "keep-my-blocking-stop-hook"
        let merged = try HolyAgentStateBridge.mergingClaudeSettings(
            [
                "hooks": [
                    "Stop": [["hooks": [["type": "command", "command": customStop]]]],
                ],
            ],
            helperURL: helperURL
        )
        let hooks = try #require(merged["hooks"] as? [String: Any])
        let stopGroups = try #require(hooks["Stop"] as? [[String: Any]])
        let notificationGroups = try #require(hooks["Notification"] as? [[String: Any]])

        let stopCommands = hookCommands(inGroups: stopGroups)
        #expect(stopCommands.contains(customStop))
        #expect(stopCommands.contains(where: { $0.contains(" claude finished turn-finished") }))
        // idle_prompt stays as the non-blocking confirmation path.
        let idleFinishGroups = notificationGroups.filter { $0["matcher"] as? String == "idle_prompt" }
        #expect(idleFinishGroups.count == 1)
        #expect(hookCommands(inGroups: idleFinishGroups).first?.contains(" claude finished idle-finished") == true)
    }

    // Watcher eye producer: a ScheduleWakeup-matched PostToolUse
    // hook maintains @holy_watcher_v1 inline, reading only delaySeconds and
    // stop from the tool input. Ownership keys on the embedded marker so the
    // merge stays idempotent and uninstall strips it.
    @Test func claudeWatcherHookArmsTheWatcherRegisterInline() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let merged = try HolyAgentStateBridge.mergingClaudeSettings([:], helperURL: helperURL)
        let hooks = try #require(merged["hooks"] as? [String: Any])
        let postToolGroups = try #require(hooks["PostToolUse"] as? [[String: Any]])

        let watcherGroups = postToolGroups.filter { $0["matcher"] as? String == "ScheduleWakeup" }
        #expect(watcherGroups.count == 1)
        let command = try #require(hookCommands(inGroups: watcherGroups).first)
        #expect(command.hasPrefix("/usr/bin/python3 -c "))
        #expect(command.contains("@holy_watcher_v1"))
        #expect(command.contains("delaySeconds"))
        #expect(HolyAgentStateBridge.isOwnedWatcherHookCommand(command))
        #expect(!HolyAgentStateBridge.isOwnedHookCommand(
            command,
            helperURL: helperURL,
            source: HolyAgentStateSource.claude
        ))

        // The inline program never reads the loop prompt.
        #expect(!command.contains("\"prompt\""))

        // Re-merging replaces rather than duplicates the watcher group.
        let twice = try HolyAgentStateBridge.mergingClaudeSettings(merged, helperURL: helperURL)
        let twiceGroups = try #require((twice["hooks"] as? [String: Any])?["PostToolUse"] as? [[String: Any]])
        #expect(twiceGroups.filter { $0["matcher"] as? String == "ScheduleWakeup" }.count == 1)
    }

    // Identity capture (field failure 2026-08-31): crash restore rotated
    // three same-cwd sessions onto each other's conversations because the
    // app never learned which conversation each pane was running. Claude
    // hook commands now hand the helper the session id — and nothing else.
    @Test func everyClaudeAndCodexLifecycleHookCapturesTheSessionID() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let claude = try HolyAgentStateBridge.mergingClaudeSettings([:], helperURL: helperURL)
        let owned = hookCommands(in: claude).filter {
            HolyAgentStateBridge.isOwnedHookCommand(
                $0,
                helperURL: helperURL,
                source: HolyAgentStateSource.claude
            )
        }
        #expect(owned.count == 10)
        for command in owned {
            #expect(command.hasSuffix(" --native"))
        }

        let codex = try HolyAgentStateBridge.mergingCodexHooks([:], helperURL: helperURL)
        let codexOwned = hookCommands(in: codex).filter {
            HolyAgentStateBridge.isOwnedHookCommand(
                $0,
                helperURL: helperURL,
                source: HolyAgentStateSource.codex
            )
        }
        #expect(codexOwned.count == 5)
        for command in codexOwned {
            #expect(command.hasSuffix(" --native"))
        }
    }

    @Test func priorGenerationBareCommandsAreOwnedAndUpgraded() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let legacy = "'\(helperURL.path)' claude working user-prompt"
        #expect(HolyAgentStateBridge.isOwnedHookCommand(
            legacy,
            helperURL: helperURL,
            source: HolyAgentStateSource.claude
        ))

        let merged = try HolyAgentStateBridge.mergingClaudeSettings(
            [
                "hooks": [
                    "UserPromptSubmit": [["hooks": [["type": "command", "command": legacy]]]],
                ],
            ],
            helperURL: helperURL
        )
        let commands = hookCommands(in: merged)
        #expect(!commands.contains(legacy))
        #expect(commands.contains("\(legacy) --native"))
    }

    @Test func sessionIDCaptureArgumentExtractsOnlyTheSessionID() throws {
        let stdout = try runSessionIDCaptureProbe(
            stdin: #"{"session_id":"abc-123","transcript_path":"TOP SECRET PATH","prompt":"TOP SECRET PROMPT"}"#
        )
        #expect(stdout == "abc-123")
    }

    @Test func sessionIDCaptureArgumentCollapsesToEmptyOnAnyFailure() throws {
        #expect(try runSessionIDCaptureProbe(stdin: "not json at all") == "")
        #expect(try runSessionIDCaptureProbe(stdin: "") == "")
        #expect(try runSessionIDCaptureProbe(stdin: #"{"other_key":true}"#) == "")
        #expect(try runSessionIDCaptureProbe(stdin: #"{"session_id":null}"#) == "")
    }

    /// Runs the capture argument exactly as a hook would: through `sh`, with
    /// the hook's stdin JSON on stdin, echoing the one argument it yields.
    private func runSessionIDCaptureProbe(stdin: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "printf '%s' \(HolyAgentStateBridge.hookSessionIDCaptureArgument)",
        ]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = Pipe()
        try process.run()
        stdinPipe.fileHandleForWriting.write(Data(stdin.utf8))
        try stdinPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        return try #require(String(bytes: data, encoding: .utf8))
    }

    @Test func codexMergeLeavesTrustAndExistingHookIndexesAlone() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let existingSessionStart: [[String: Any]] = [
            [
                "matcher": "startup|resume",
                "hooks": [
                    [
                        "type": "command",
                        "command": "existing-session-start",
                        "timeout": 10,
                    ],
                ],
            ],
        ]
        let root: [String: Any] = [
            "trust": ["must": "remain-external"],
            "hooks": ["SessionStart": existingSessionStart],
        ]

        let merged = try HolyAgentStateBridge.mergingCodexHooks(root, helperURL: helperURL)
        let hooks = try #require(merged["hooks"] as? [String: Any])
        let groups = try #require(hooks["SessionStart"] as? [[String: Any]])

        #expect((merged["trust"] as? [String: String])?["must"] == "remain-external")
        #expect(groups.count == 2)
        #expect(hookCommands(inGroups: [groups[0]]) == ["existing-session-start"])
        #expect(hookCommands(inGroups: [groups[1]]).first?.contains(" codex idle session-start") == true)
        #expect(merged["hookTrust"] == nil)
        #expect(!hookCommands(in: merged).contains(where: { $0.contains(" codex needs-user ") }))
    }

    @Test func codexMergeRemovesPriorOwnedStopButPreservesForeignStop() throws {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let previouslyInstalled = try HolyAgentStateBridge.mergingCodexHooks([:], helperURL: helperURL)
        var root = previouslyInstalled
        var hooks = try #require(root["hooks"] as? [String: Any])
        hooks["Stop"] = [
            [
                "hooks": [
                    [
                        "type": "command",
                        "command": "'\(helperURL.path)' codex finished turn-finished",
                    ],
                    ["type": "command", "command": "keep-foreign-stop"],
                ],
            ],
        ]
        root["hooks"] = hooks

        let merged = try HolyAgentStateBridge.mergingCodexHooks(root, helperURL: helperURL)
        let stop = ((merged["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]]) ?? []
        #expect(hookCommands(inGroups: stop) == ["keep-foreign-stop"])
    }

    @Test func codexNotifyConfigurationPreservesBytesAndFailsClosedOnForeignValues() throws {
        let adapterURL = URL(fileURLWithPath: "/Users/me/Library/Application Support/Holy Ghostty/holy-codex-turn-complete.py")
        let original = #"""
        model = "gpt-5.4"
        developer_instructions = """
        The word notify = ["not a setting"] is harmless here.
        """

        [tui]
        notifications = ["agent-turn-complete"]

        [example]
        notify = ["a table-local value"]
        """# + "\n"

        let installed = try HolyAgentStateBridge.mergingCodexConfiguration(
            original,
            adapterURL: adapterURL
        )
        #expect(installed.hasSuffix(original))
        #expect(installed.contains(HolyAgentStateBridge.codexNotifyConfigurationMarker))
        #expect(try HolyAgentStateBridge.mergingCodexConfiguration(installed, adapterURL: adapterURL) == installed)
        #expect(try HolyAgentStateBridge.removingCodexConfiguration(installed, adapterURL: adapterURL) == original)

        let ownedOnly = try HolyAgentStateBridge.mergingCodexConfiguration("", adapterURL: adapterURL)
        let duplicated = ownedOnly + "notify = [\"second-notifier\"]\n"
        #expect(throws: HolyCodexNotifyConfigurationError.foreignNotify) {
            _ = try HolyAgentStateBridge.mergingCodexConfiguration(
                duplicated,
                adapterURL: adapterURL
            )
        }

        do {
            let original = "notify = [\"terminal-notifier\"]\n"
            let wrapped = try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapterURL)
            #expect(try HolyAgentStateBridge.removingCodexConfiguration(wrapped, adapterURL: adapterURL) == original)
        }

        // A foreign notifier that chains Holy's adapter (Codex Computer Use
        // style --previous-notify) is a delegation: both merge and remove
        // leave the whole configuration untouched, even with a stale Holy
        // marker elsewhere in the file, and never block the install.
        let delegated = "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify-config.v1\n\n"
            + "approval_policy = \"never\"\n\n"
            + #"notify = ["/x/SkyComputerUseClient", "turn-ended", "--previous-notify", "[\"\\/x\\/holy-codex-turn-complete.py\"]"]"#
            + "\n"
        #expect(try HolyAgentStateBridge.mergingCodexConfiguration(
            delegated,
            adapterURL: adapterURL
        ) == delegated)
        #expect(try HolyAgentStateBridge.removingCodexConfiguration(
            delegated,
            adapterURL: adapterURL
        ) == delegated)
        do {
            let original = "\"notify\" = [\"terminal-notifier\"]\n"
            let wrapped = try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapterURL)
            #expect(try HolyAgentStateBridge.removingCodexConfiguration(wrapped, adapterURL: adapterURL) == original)
        }
        #expect(throws: HolyCodexNotifyConfigurationError.ambiguousNotify) {
            _ = try HolyAgentStateBridge.mergingCodexConfiguration(
                "notify = [\n  \"terminal-notifier\",\n]\n",
                adapterURL: adapterURL
            )
        }
        for namespace in ["notify.command = \"mine\"\n", "[notify.settings]\ncommand = \"mine\"\n"] {
            #expect(throws: HolyCodexNotifyConfigurationError.foreignNotify) {
                _ = try HolyAgentStateBridge.mergingCodexConfiguration(
                    namespace,
                    adapterURL: adapterURL
                )
            }
        }
    }

    @Test(arguments: [
        #"notify = ["/Applications/Codex Computer Use/SkyComputerUseClient", "turn-ended"]"#,
        #"  'notify' = [ '/Applications/Codex Computer Use/SkyComputerUseClient', 'turn-ended', ] # keep this"#,
        #""notify" = ["/x/\"quoted\"/SkyComputerUseClient", "turn-ended"] # keep \ and #"#,
        #"notify = ["/x/\u0041\U0001F31F/SkyComputerUseClient", "turn-ended"]"#,
    ])
    func computerUseFirstNotifyChainsIdempotentlyAndRestoresExactBytes(line: String) throws {
        let adapter = URL(fileURLWithPath: "/Users/me/Library/Application Support/\"Holy\"\\星/holy-codex-turn-complete.py")
        // Identical text in a multiline string or a table must not be rewritten.
        let prefix = "developer_instructions = \"\"\"\n\(line)\n\"\"\"\n# user setup\n"
        let suffix = "\n[tui]\n\(line)\n"
        let original = prefix + line + suffix
        let installed = try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapter)
        #expect(installed.hasPrefix(prefix))
        #expect(installed.hasSuffix(suffix))
        #expect(installed.contains("com.holyghostty.codex-notify-delegation.v1"))
        #expect(try HolyAgentStateBridge.mergingCodexConfiguration(installed, adapterURL: adapter) == installed)
        #expect(try HolyAgentStateBridge.removingCodexConfiguration(installed, adapterURL: adapter) == original)
    }

    @Test func computerUseDelegationUsesTomlEncodedJsonArgument() throws {
        let adapter = URL(fileURLWithPath: "/x/holy-codex-turn-complete.py")
        let original = #"notify = ["/x/SkyComputerUseClient", "turn-ended"]"#
        let installed = try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapter)
        let expected = #"notify = ["/x/SkyComputerUseClient", "turn-ended", "--previous-notify", "[\"/x/holy-codex-turn-complete.py\"]"]"#
        #expect(installed.split(separator: "\n").last == Substring(expected))
        #expect(try HolyAgentStateBridge.removingCodexConfiguration(installed, adapterURL: adapter) == original)
    }

    @Test func computerUseDelegationEscapesAdapterAtBothEncodingLayers() throws {
        let adapter = URL(fileURLWithPath: "/Users/me/Library/Application Support/\"Holy\"\\星/holy-codex-turn-complete.py")
        let original = #"notify = ["/x/SkyComputerUseClient", "turn-ended"]"#
        let installed = try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapter)
        let line = try #require(installed.split(separator: "\n").last)
        // The generated basic-string array is also valid JSON. Decode both
        // layers independently to verify the command receives the original path.
        let arguments = try #require(JSONSerialization.jsonObject(with: Data(line.dropFirst("notify = ".count).utf8)) as? [String])
        #expect(Array(arguments.prefix(3)) == ["/x/SkyComputerUseClient", "turn-ended", "--previous-notify"])
        let previous = try #require(JSONSerialization.jsonObject(with: Data(arguments[3].utf8)) as? [String])
        #expect(previous == [adapter.path])
    }

    @Test(arguments: [
        #"notify = ["/x/SkyComputerUseClient", "turn-ended", 42]"#,
        #"notify = ["/x/SkyComputerUseClient" "turn-ended"]"#,
        #"notify = ["/x/SkyComputerUseClient", "turn-ended"] junk"#,
        #"notify = ["/x/\q/SkyComputerUseClient", "turn-ended"]"#,
        #"notify.command = ["/x/SkyComputerUseClient", "turn-ended"]"#,
        #"notify = ["/x/OtherClient", "holy-codex-turn-complete.py"]"#,
    ])
    func computerUseRecognitionRejectsForeignAndMalformedCommands(line: String) {
        let adapter = URL(fileURLWithPath: "/x/holy-codex-turn-complete.py")
        #expect(throws: HolyCodexNotifyConfigurationError.foreignNotify) {
            try HolyAgentStateBridge.mergingCodexConfiguration(line, adapterURL: adapter)
        }
    }

    @Test(arguments: [
        #"notify = ["/x/OtherClient", "turn-ended"]"#,
        #"notify = ["/x/SkyComputerUseClient-extra", "turn-ended"]"#,
        #"notify = ["/x/SkyComputerUseClient", "other-event"]"#,
        #"notify = ["/x/SkyComputerUseClient", "turn-ended", "--previous-notify", "[\"mine\"]"]"#,
        #"notify = ["/x/SkyComputerUseClient", "turn-ended", "--unknown"]"#,
        #"notify = ["mine"] # holy-codex-turn-complete.py"#,
        #"  'notify' = [ 'custom notifier', '', 'arg', ] # exact spacing"#,
        #"notify = ["/x/\u0041\U0001F31F/notifier", "a\\b\"c"] # preserve"#,
    ])
    func genericNotifyWrapsAndRestoresExactBytes(line: String) throws {
        let adapter = URL(fileURLWithPath: "/x/holy-codex-turn-complete.py")
        for suffix in ["", "\n", "\r\n[tui]\r\nnotify = ['table-only']\r\n", "\n[tui]\nnotify = ['table-only']\n"] {
            let original = "# before\r\n" + line + suffix
            let installed = try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapter)
            #expect(installed.contains("com.holyghostty.codex-notify-wrap.v1"))
            #expect(try HolyAgentStateBridge.mergingCodexConfiguration(installed, adapterURL: adapter) == installed)
            #expect(try HolyAgentStateBridge.removingCodexConfiguration(installed, adapterURL: adapter) == original)
            for changed in [installed.replacingOccurrences(of: "--previous-notify", with: "--other"),
                            installed.replacingOccurrences(of: "/x/holy-codex", with: "/other/holy-codex"),
                            installed.replacingOccurrences(of: "wrap.v1 (", with: "wrap.v1 (!")] {
                #expect(throws: HolyCodexNotifyConfigurationError.foreignNotify) {
                    try HolyAgentStateBridge.removingCodexConfiguration(changed, adapterURL: adapter)
                }
            }
        }
    }

    @Test func computerUseRecognitionRejectsAmbiguousAssignments() {
        let adapter = URL(fileURLWithPath: "/x/holy-codex-turn-complete.py")
        let line = #"notify = ["/x/SkyComputerUseClient", "turn-ended"]"#
        for original in [line + "\n" + line, "notify = [\n\"/x/SkyComputerUseClient\",\n\"turn-ended\"\n]", "\u{FEFF}" + line] {
            #expect(throws: HolyCodexNotifyConfigurationError.ambiguousNotify) {
                try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapter)
            }
        }
    }

    @Test func computerUseOwnedDelegationRemovalRefusesChangedArguments() throws {
        let adapter = URL(fileURLWithPath: "/x/holy-codex-turn-complete.py")
        let original = #"notify = ["/x/SkyComputerUseClient", "turn-ended"]"#
        let installed = try HolyAgentStateBridge.mergingCodexConfiguration(original, adapterURL: adapter)
        for changed in [installed.replacingOccurrences(of: "--previous-notify", with: "--other"),
                        installed.replacingOccurrences(of: "/x/holy-codex", with: "/changed/holy-codex")] {
            #expect(throws: HolyCodexNotifyConfigurationError.foreignNotify) {
                try HolyAgentStateBridge.removingCodexConfiguration(changed, adapterURL: adapter)
            }
        }
    }

    @Test func codexNotifyAdapterForwardsOnlyCommittedStructuredIdentity() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-codex-notify-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helperURL = root.appendingPathComponent("capture-helper.sh")
        let adapterURL = root.appendingPathComponent(HolyAgentStateBridge.codexNotifyAdapterFileName)
        let captureURL = root.appendingPathComponent("captured")
        let helper = #"""
        #!/bin/sh
        printf '%s\n' "$@" > "$HOLY_CAPTURE"
        """# + "\n"
        try Data(helper.utf8).write(to: helperURL)
        try Data(HolyAgentStateBridge.codexNotifyAdapter(helperURL: helperURL).utf8).write(to: adapterURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adapterURL.path)

        let payload = try JSONSerialization.data(withJSONObject: [
            "type": "agent-turn-complete",
            "thread-id": "019f6280-5fc7-7093-a705-8d6f4916f911",
            "turn-id": "turn-42",
            "input-messages": ["TOP SECRET PROMPT"],
            "last-assistant-message": "TOP SECRET RESPONSE",
        ])
        let process = Process()
        process.executableURL = adapterURL
        process.arguments = [try #require(String(data: payload, encoding: .utf8))]
        var environment = ProcessInfo.processInfo.environment
        environment["HOLY_CAPTURE"] = captureURL.path
        process.environment = environment
        process.standardInput = Pipe()
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus == 0)
        let captured = try String(contentsOf: captureURL, encoding: .utf8)
        #expect(captured == "codex\nfinished\nturn-finished\n019f6280-5fc7-7093-a705-8d6f4916f911:turn-42\n019f6280-5fc7-7093-a705-8d6f4916f911\n")
        #expect(!captured.contains("TOP SECRET"))
        let adapter = try String(contentsOf: adapterURL, encoding: .utf8)
        #expect(HolyAgentStateBridge.isOwnedCodexNotifyAdapter(adapter, helperURL: helperURL))
        #expect(!HolyAgentStateBridge.isOwnedCodexNotifyAdapter(adapter + "# modified\n", helperURL: helperURL))
    }

    @Test func priorCodexNotifyAdapterGenerationRemainsOwnedForUpgrade() {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        let prior = HolyAgentStateBridge.codexNotifyAdapter(helperURL: helperURL)
            .replacingOccurrences(
                of: HolyAgentStateBridge.codexNotifyAdapterOwnershipMarker,
                with: "\(HolyAgentStateBridge.codexNotifyAdapterOwnershipMarkerPrefix)3"
            )

        #expect(HolyAgentStateBridge.isOwnedCodexNotifyAdapter(prior, helperURL: helperURL))
        #expect(
            !HolyAgentStateBridge.isOwnedCodexNotifyAdapter(
                prior.replacingOccurrences(
                    of: "raise SystemExit(result.returncode)",
                    with: "raise SystemExit(0)"
                ),
                helperURL: helperURL
            )
        )
    }

    // Codex's documented agent-turn-complete payload carries turn-id (plus
    // message text) but NO thread-id — the adapter must accept the real
    // shape, or every Codex completion dies at validation (review finding #0).
    @Test func codexNotifyAdapterAcceptsRealPayloadWithoutThreadId() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-codex-notify-real-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helperURL = root.appendingPathComponent("capture-helper.sh")
        let adapterURL = root.appendingPathComponent(HolyAgentStateBridge.codexNotifyAdapterFileName)
        let captureURL = root.appendingPathComponent("captured")
        let helper = #"""
        #!/bin/sh
        printf '%s\n' "$@" > "$HOLY_CAPTURE"
        """# + "\n"
        try Data(helper.utf8).write(to: helperURL)
        try Data(HolyAgentStateBridge.codexNotifyAdapter(helperURL: helperURL).utf8).write(to: adapterURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adapterURL.path)

        let payload = try JSONSerialization.data(withJSONObject: [
            "type": "agent-turn-complete",
            "turn-id": "turn-42",
            "input-messages": ["TOP SECRET PROMPT"],
            "last-assistant-message": "TOP SECRET RESPONSE",
        ])
        let process = Process()
        process.executableURL = adapterURL
        process.arguments = [try #require(String(data: payload, encoding: .utf8))]
        var environment = ProcessInfo.processInfo.environment
        environment["HOLY_CAPTURE"] = captureURL.path
        process.environment = environment
        process.standardInput = Pipe()
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus == 0)
        let captured = try String(contentsOf: captureURL, encoding: .utf8)
        #expect(captured == "codex\nfinished\nturn-finished\nturn-42\n\n")
        #expect(!captured.contains("TOP SECRET"))
    }

    @Test func malformedHookShapesFailClosedInsteadOfDiscardingConfiguration() {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy/agent-state-hook.sh")
        do {
            _ = try HolyAgentStateBridge.mergingClaudeSettings(
                ["hooks": ["Stop": "not-an-array"]],
                helperURL: helperURL
            )
            Issue.record("Expected malformed hooks to be rejected")
        } catch let error as HolyAgentStateBridgeError {
            #expect(error == .malformedHookGroups("Stop"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func generatedOpenCodePluginUsesTheVersionTwoContractAndExactOwnership() {
        let helperURL = URL(fileURLWithPath: "/tmp/Holy \"Ghostty\"/agent-state-hook.sh")
        let plugin = HolyAgentStateBridge.openCodePlugin(helperURL: helperURL)

        #expect(plugin.hasPrefix(HolyAgentStateBridge.openCodePluginOwnershipMarker + "\nimport { Plugin } from \"@opencode/plugin\"\n"))
        #expect(plugin.contains(#"const helperPath = "/tmp/Holy \"Ghostty\"/agent-state-hook.sh""#))
        #expect(plugin.contains("export default Plugin.define({"))
        #expect(plugin.contains(#"[helperPath, "opencode", lifecycle, reason, "--native"]"#))
        // Version 1 names, and API operations that are not events, never fire.
        for dead in ["@opencode-ai/plugin", "chat.message", "properties", "session.status", "session.idle",
                     "session.error", "question.asked", "session.form."] {
            #expect(!plugin.contains(#"""# + dead) && !plugin.contains("." + dead), "\(dead)")
        }
        // The helper drops plain progress over a question; only this clears it.
        #expect(plugin.contains(#"publish(rootID, "working", "question-answered""#))
        #expect(!plugin.contains("input-resolved"))
        #expect(HolyAgentStateBridge.isOwnedOpenCodePlugin(plugin, helperURL: helperURL))
        let local = URL(fileURLWithPath: "/Users/fixture/Library/Application Support/Holy Ghostty/agent-state-hook.sh")
        let remote = URL(fileURLWithPath: "/Users/fixture/.local/share/holy-ghostty/agent-state-hook.sh")
        for (written, inspected) in [(local, remote), (remote, local)] {
            let alternate = HolyAgentStateBridge.openCodePlugin(helperURL: written)
            #expect(HolyAgentStateBridge.isOwnedOpenCodePlugin(alternate, helperURL: inspected))
            #expect(!HolyAgentStateBridge.isOwnedOpenCodePlugin(alternate + "// custom\n", helperURL: inspected))
        }
        #expect(!HolyAgentStateBridge.isOwnedOpenCodePlugin(plugin + "// custom\n", helperURL: helperURL))
        #expect(
            HolyAgentStateBridge.isOwnedOpenCodePlugin(
                "// Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v1\n// old generated body\n",
                helperURL: helperURL
            )
        )
        #expect(
            !HolyAgentStateBridge.isOwnedOpenCodePlugin(
                "// Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v999\n// future body\n",
                helperURL: helperURL
            )
        )
        #expect(HolyAgentStateBridge.isOwnedHelperScript(HolyAgentStateBridge.helperScript))
        #expect(!HolyAgentStateBridge.isOwnedHelperScript(HolyAgentStateBridge.helperScript + "# custom\n"))
    }

    /// Runs the generated plugin, types stripped by node, against the event
    /// shapes recorded from OpenCode 2.5.1. Only OpenCode and Bun are stand-ins.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: openCodePluginNodePath)), arguments: [false, true])
    func openCodePluginReportsTheRootConversationThroughEveryTransition(sharedService: Bool) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-opencode-plugin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let package = root.appendingPathComponent("node_modules/@opencode/plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(#"{"type":"module","main":"index.js"}"#.utf8).write(to: package.appendingPathComponent("package.json"))
        try Data("export const Plugin = { define: (plugin) => plugin }\n".utf8).write(to: package.appendingPathComponent("index.js"))
        let plugin = HolyAgentStateBridge.openCodePlugin(helperURL: URL(fileURLWithPath: "/fixture/helper"))
        try Data(plugin.utf8).write(to: root.appendingPathComponent("plugin.ts"))
        let harnessURL = root.appendingPathComponent("harness.mjs")
        try Data(#"""
        const reports = [], hooks = {}, tools = {}, listeners = []
        const sessions = { ses_a: {}, ses_b: {}, ses_child: { parentID: "ses_a" }, ses_open: { model: { id: "m", variant: "high" } } }
        let client = "/bin/opencode --standalone"
        globalThis.Bun = {
          sleep: (ms) => new Promise((done) => setTimeout(done, ms)),
          spawn: (argv, options) => {
            if (argv[0] === "/bin/ps") return { stdout: new Blob([client + "\n"]).stream() }
            const body = JSON.parse(new TextDecoder().decode(options.stdin))
            if (argv[0] !== "/fixture/helper" || argv[1] !== "opencode" || argv[4] !== "--native") throw Error("argv")
            if (argv[3] === "tool-complete" && body.hook_event_name !== "PostToolUse") throw Error("tool event")
            reports.push([body.session_id, argv[2], argv[3], body.model, body.effort?.level, body.cwd].filter(Boolean).join(" "))
            return { exited: Promise.resolve(0) }
          },
        }
        const ctx = {
          location: { directory: "/p" },
          tool: { hook: async (name, run) => { tools[name] = run } },
          session: {
            hook: async (name, run) => { hooks[name] = run },
            get: async ({ sessionID }) => {
              if (!sessions[sessionID]) throw Error("missing")
              return { id: sessionID, location: { directory: "/p" }, ...sessions[sessionID] }
            },
          },
          event: { subscribe: async function* () { for (;;) yield await new Promise((next) => listeners.push(next)) } },
        }
        const settle = (ms = 20) => new Promise((done) => setTimeout(done, ms))
        const emit = async (type, data, ms) => { listeners.shift()({ type, data }); await settle(ms) }
        const prompt = async (sessionID) => { await hooks.prompt({ sessionID }); await settle() }
        const context = async (sessionID, variant) => { await hooks.context({ sessionID, model: { id: "m", variant } }); await settle() }
        const tool = async (sessionID) => { await tools["execute.after"]({ sessionID }); await settle() }
        const phase = (name) => { console.log(name + ": " + (reports.splice(0).join(", ") || "none")) }
        const { default: plugin } = await import("./plugin.ts")

        if (process.argv.includes("--shared-fixture")) {
          process.argv.push("serve", "--service")
          delete process.env.TMUX_PANE
          // A service has no client parent. Any attempt to inspect it is a bug.
          const spawn = Bun.spawn
          Bun.spawn = (argv, options) => {
            if (argv[0] === "/bin/ps") throw Error("shared service inspected parent")
            return spawn(argv, options)
          }
          await plugin.setup(ctx)
          const hooksB = {}, listenersB = []
          await plugin.setup({
            ...ctx, location: { directory: "/other" },
            session: { ...ctx.session, hook: async (name, run) => { hooksB[name] = run } },
            event: { subscribe: async function* () { for (;;) yield await new Promise((next) => listenersB.push(next)) } },
          })
          await emit("session.created", { sessionID: "ses_a" }); phase("created a")
          await prompt("ses_a")
          await hooksB.prompt({ sessionID: "ses_b" }); await settle()
          await hooksB.context({ sessionID: "ses_b", model: { id: "other", variant: "low" } }); await settle()
          await context("ses_a", "high"); phase("two roots")
          await tool("ses_a"); await tool("ses_child"); await tool("ses_b"); phase("tool progress")
          await emit("permission.asked", { id: "child-question", sessionID: "ses_child" }, 400)
          phase("child asking")
          await tool("ses_a"); await tool("ses_child"); phase("blocked tools")
          listenersB.shift()({ type: "session.execution.succeeded", data: { sessionID: "ses_b" } }); await settle()
          await emit("session.execution.succeeded", { sessionID: "ses_a" }); phase("independent finish")
          await tool("ses_b"); await tool("ses_a"); phase("finished tools")
          await emit("permission.replied", { requestID: "child-question", sessionID: "ses_child" }); phase("child answered")
          await prompt("ses_a")
          await emit("form.created", { form: { id: "form-a", sessionID: "ses_a" } }, 400)
          await emit("form.cancelled", { id: "form-a", sessionID: "ses_a" }); phase("cancelled")
          await emit("session.deleted", { sessionID: "ses_a" })
          await hooksB.context({ sessionID: "ses_b", model: { id: "other", variant: "high" } }); await settle()
          phase("delete only a")
          await tool("ses_a"); await tool("ses_child"); await tool("ses_open"); await tool("ses_missing")
          phase("unbound tools")
          process.exit(0)
        }
        process.env.TMUX_PANE = "%1"
        await plugin.setup(ctx)
        console.log("unsupported mode: " + Object.keys(hooks).length)
        process.argv.push("serve", "--stdio")
        client = "/bin/opencode --standalone --session ses_child"
        await plugin.setup({ ...ctx, tool: undefined }); await settle(); phase("opened child")
        client = "/bin/opencode --standalone --session ses_open --prompt x"
        await plugin.setup(ctx); await settle(); phase("opened")
        listeners.length = 1
        await emit("session.deleted", { sessionID: "ses_open" }); phase("deleted")
        await emit("session.created", { sessionID: "ses_child", parentID: "ses_a" })
        await prompt("ses_child"); await context("ses_child", "high"); await tool("ses_child"); phase("child")
        await prompt("ses_a"); await emit("session.execution.started", { sessionID: "ses_a" })
        await context("ses_a", "default"); phase("prompt")
        await tool("ses_a"); await tool("ses_child"); phase("tool progress")
        await emit("permission.asked", { id: "p1", sessionID: "ses_a" }, 0)
        await emit("permission.replied", { requestID: "p1", sessionID: "ses_a" }, 400); phase("auto")
        await emit("form.created", { form: { id: "f1", sessionID: "ses_a" } }, 400)
        await emit("permission.asked", { id: "p2", sessionID: "ses_child" }, 400)
        await emit("form.replied", { id: "f1", sessionID: "ses_a" }); phase("asked twice")
        await tool("ses_a"); await tool("ses_child"); phase("blocked tools")
        await emit("session.execution.succeeded", { sessionID: "ses_a" }); phase("root finished, child still asking")
        await emit("permission.replied", { requestID: "p2", sessionID: "ses_child" }); phase("child answered")
        await emit("session.execution.succeeded", { sessionID: "ses_child" }); phase("child finished")
        await tool("ses_a"); await tool("ses_child"); phase("finished tools")
        await context("ses_a", "high"); await emit("session.execution.failed", { sessionID: "ses_a" }); phase("failed")
        await prompt("ses_b"); await context("ses_a", "high"); phase("switched")
        await tool("ses_a"); await tool("ses_child"); await tool("ses_b"); phase("switched tools")
        await emit("session.execution.interrupted", { sessionID: "ses_b" }); phase("interrupted")
        process.exit(0)
        """#.utf8).write(to: harnessURL)
        let run = try runCommand(URL(fileURLWithPath: openCodePluginNodePath), arguments: [harnessURL.path] + (sharedService ? ["--shared-fixture"] : []),
                                 environment: ["PATH": "/usr/bin:/bin", "HOME": root.path])
        #expect(run.status == 0)
        let expected = sharedService ? """
        created a: ses_a idle session-start /p
        two roots: ses_a working user-prompt /p, ses_b working user-prompt /other, ses_b working model-context other low /other, ses_a working model-context m high /p
        tool progress: ses_a working tool-complete /p, ses_a working tool-complete /p, ses_b working tool-complete /other
        child asking: ses_a needs-user permission /p
        blocked tools: none
        independent finish: ses_b finished session-idle /other
        finished tools: none
        child answered: ses_a finished session-idle /p
        cancelled: ses_a working user-prompt /p, ses_a needs-user question /p, ses_a working question-answered /p
        delete only a: ses_a ended session-ended /p, ses_b working model-context other high /other
        unbound tools: none

        """ : """
        unsupported mode: 0
        opened child: none
        opened: ses_open idle session-start m high /p
        deleted: ses_open ended session-ended /p
        child: none
        prompt: ses_a working user-prompt /p, ses_a working model-context m /p
        tool progress: ses_a working tool-complete /p, ses_a working tool-complete /p
        auto: none
        asked twice: ses_a needs-user question /p, ses_a needs-user permission /p
        blocked tools: none
        root finished, child still asking: none
        child answered: ses_a finished session-idle /p
        child finished: none
        finished tools: none
        failed: ses_a working model-context m high /p, ses_a failed session-error /p
        switched: ses_a ended session-ended /p, ses_b working user-prompt /p
        switched tools: ses_b working tool-complete /p
        interrupted: ses_b finished session-interrupted /p

        """
        #expect(run.output == expected)
    }

    @Test func adoptionStampUsesArgumentArrayAndRejectsUnsafeTargets() {
        #expect(
            HolyAgentStateBridge.tmuxOwnershipStampArguments(forTarget: "%42") == [
                "set-option",
                "-pq",
                "-t",
                "%42",
                "@holy_agent_state_owner_v1",
                "holy",
            ]
        )
        #expect(HolyAgentStateBridge.tmuxOwnershipStampArguments(forTarget: "session:1.0") != nil)
        #expect(HolyAgentStateBridge.tmuxOwnershipStampArguments(forTarget: "%") == nil)
        #expect(HolyAgentStateBridge.tmuxOwnershipStampArguments(forTarget: "%1;run-shell") == nil)

        // A session-name target must stamp SESSION scope: `-pq` against a
        // session resolves to only the active pane, leaving adopted agents in
        // other panes unmarked (review finding #1). Format expansion
        // `#{@option}` inherits pane→session, so session scope reaches every
        // pane's helper read.
        #expect(
            HolyAgentStateBridge.tmuxOwnershipStampArguments(forTarget: "holy-shell-30-shell-ABC") == [
                "set-option",
                "-q",
                "-t",
                "holy-shell-30-shell-ABC",
                "@holy_agent_state_owner_v1",
                "holy",
            ]
        )
    }

    @Test func remoteManifestIsCanonicalAndCarriesAllCurrentAdapters() throws {
        let helperURL = URL(fileURLWithPath: "/home/remote/.local/share/holy-ghostty/agent-state-hook.sh")
        let first = try HolyAgentStateBridge.remoteInstallationManifest(helperURL: helperURL)
        let second = try HolyAgentStateBridge.remoteInstallationManifest(helperURL: helperURL)
        #expect(first == second)
        #expect(String(bytes: first, encoding: .utf8)?.hasPrefix("{\"exactFiles\":") == true)

        let root = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect(root["protocolVersion"] as? Int == 1)
        #expect(root["generationVersion"] as? Int == HolyAgentStateBridge.generationVersion)
        #expect(
            root["lifecycleValues"] as? [String]
                == HolyAgentLifecycleState.allCases.map(\.rawValue)
        )
        let helper = try #require(root["helper"] as? [String: Any])
        #expect(helper["relativePath"] as? String == ".local/share/holy-ghostty/agent-state-hook.sh")
        #expect(helper["mode"] as? Int == 0o700)
        #expect(helper["content"] as? String == HolyAgentStateBridge.helperScript)
        #expect(helper["ownershipMarkerPrefix"] as? String == HolyAgentStateBridge.helperOwnershipMarkerPrefix)

        let documents = try #require(root["hookDocuments"] as? [[String: Any]])
        #expect(documents.compactMap { $0["id"] as? String } == ["claude", "codex", "antigravity"])
        #expect(documents.compactMap { $0["manualTrust"] as? Bool } == [false, true, false])
        #expect(documents.allSatisfy { $0["desiredRoot"] is [String: Any] })
        let guarded = try #require(root["guardedTextDocuments"] as? [[String: Any]])
        #expect(guarded.compactMap { $0["id"] as? String } == ["codex-notify-config"])
        #expect(guarded.first?["guardedTopLevelKey"] as? String == "notify")
        // The receiver needs the prefix to recognize its own block from an
        // older generation; the full marker must be that prefix plus the
        // manifest's generation, or the receiver rejects the declaration.
        #expect(
            guarded.first?["ownershipMarkerPrefix"] as? String
                == HolyAgentStateBridge.codexNotifyConfigurationMarkerPrefix
        )
        #expect(
            guarded.first?["ownershipMarker"] as? String
                == HolyAgentStateBridge.codexNotifyConfigurationMarkerPrefix
                + String(HolyAgentStateBridge.generationVersion)
        )
        let files = try #require(root["exactFiles"] as? [[String: Any]])
        #expect(files.compactMap { $0["id"] as? String } == ["opencode", "codex-notify", "antigravity", "shoggoth", "shoggoth", "shoggoth"])
        #expect(files.first?["mode"] as? Int == 0o600)
        #expect(
            files.first?["ownershipMarkerPrefix"] as? String
                == HolyAgentStateBridge.openCodePluginOwnershipMarkerPrefix
        )
        #expect(files[1]["mode"] as? Int == 0o700)
        #expect(files[1]["ownershipMarkerLine"] as? Int == 1)
        #expect(files[0]["acceptPriorGeneration"] as? Bool == true)
        #expect(files[1]["acceptPriorGeneration"] as? Bool == false)
        #expect(
            files[1]["content"] as? String
                == HolyAgentStateBridge.codexNotifyAdapter(helperURL: helperURL)
        )
    }

    // The helper moved from generation 7 to 9. Codex trusts hook
    // commands by their exact text. Generation 10 requires native approval
    // for the new bounded-payload commands; no trust record is rewritten.
    @Test func theNativeMetadataUpgradeRequiresNewApprovalAndStillOwnsPriorCommands() throws {
        let helperURL = URL(fileURLWithPath: "/Users/me/Library/Application Support/Holy Ghostty/agent-state-hook.sh")
        let capture = "--native"
        let helper = "'/Users/me/Library/Application Support/Holy Ghostty/agent-state-hook.sh'"

        let codex = try HolyAgentStateBridge.mergingCodexHooks([:], helperURL: helperURL)
        #expect(Set(hookCommands(in: codex)) == Set([
            "\(helper) codex idle session-start \(capture)",
            "\(helper) codex working user-prompt \(capture)",
            "\(helper) codex working tool-complete \(capture)",
            "\(helper) codex idle interrupted \(capture)",
            "\(helper) codex ended session-ended \(capture)",
        ]))

        let claude = try HolyAgentStateBridge.mergingClaudeSettings([:], helperURL: helperURL)
        let owned = hookCommands(in: claude).filter {
            HolyAgentStateBridge.isOwnedHookCommand($0, helperURL: helperURL, source: HolyAgentStateSource.claude)
        }
        #expect(Set(owned) == Set([
            "\(helper) claude idle session-start \(capture)",
            "\(helper) claude working user-prompt \(capture)",
            "\(helper) claude needs-user permission \(capture)",
            "\(helper) claude finished turn-finished \(capture)",
            "\(helper) claude finished idle-finished \(capture)",
            "\(helper) claude working tool-complete \(capture)",
            "\(helper) claude failed turn-failed \(capture)",
            "\(helper) claude working tool-failed \(capture)",
            "\(helper) claude working permission-denied \(capture)",
            "\(helper) claude ended session-ended \(capture)",
        ]))
        // The adapter Codex runs for a finished turn is the same program too:
        // only its ownership marker names the new generation.
        let adapter = HolyAgentStateBridge.codexNotifyAdapter(helperURL: helperURL)
        let previousAdapter = adapter.replacingOccurrences(
            of: HolyAgentStateBridge.codexNotifyAdapterOwnershipMarker,
            with: "\(HolyAgentStateBridge.codexNotifyAdapterOwnershipMarkerPrefix)7"
        )
        #expect(previousAdapter != adapter)
        #expect(HolyAgentStateBridge.isOwnedCodexNotifyAdapter(previousAdapter, helperURL: helperURL))
    }

    // The helper installed before this change says generation 7 on its
    // second line. Only a higher generation can replace it: the same number
    // over a different body is, by design, somebody else's file. That is
    // also why the body corrected after review is 9 and not a second 8.
    @Test func theInstalledGenerationSevenHelperIsOwnedAndTheCurrentOneIsNewer() {
        #expect(HolyAgentStateBridge.generationVersion == 20)
        #expect(HolyAgentStateBridge.helperScript.hasPrefix(
            "#!/bin/sh\n# Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v20\n"
        ))
        for generation in [7, 10, 11, 13, 16, 17, 18, 19] {
            let installed = HolyAgentStateBridge.helperScript.replacingOccurrences(
                of: HolyAgentStateBridge.helperOwnershipMarker,
                with: "\(HolyAgentStateBridge.helperOwnershipMarkerPrefix)\(generation)"
            ) + "# the previous generation body differed\n"
            #expect(HolyAgentStateBridge.isOwnedHelperScript(installed))
        }
        // Had the generation stayed at 7, this is what the new body would be.
        let sameGenerationNewBody = HolyAgentStateBridge.helperScript + "# edited\n"
        #expect(!HolyAgentStateBridge.isOwnedHelperScript(sameGenerationNewBody))
    }

    @Test func helperScriptExportsHomebrewAndLocalBinPathBeforeResolvingTmux() throws {
        let script = HolyAgentStateBridge.helperScript
        let pathExportRange = try #require(
            script.range(of: "PATH=\"${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin\"; export PATH")
        )
        let tmuxLookupRange = try #require(
            script.range(of: "command -v tmux >/dev/null 2>&1 || exit 0")
        )
        #expect(pathExportRange.upperBound < tmuxLookupRange.lowerBound)

        guard let tmuxURL = holyAgentStateRealTmuxURL else { return }
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("has-path-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = root.appendingPathComponent("tmux.sock")
        let helperURL = root.appendingPathComponent("agent-state-hook.sh")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            _ = try? runCommand(tmuxURL, arguments: ["-S", socketURL.path, "kill-server"], environment: cleanTmuxEnvironment())
            try? FileManager.default.removeItem(at: root)
        }
        try Data(script.utf8).write(to: helperURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)

        let serverEnv = cleanTmuxEnvironment()
        #expect(try runCommand(
            tmuxURL,
            arguments: ["-S", socketURL.path, "-f", "/dev/null", "new-session", "-d", "-s", "path-probe", "sleep 30"],
            environment: serverEnv
        ).status == 0)
        let meta = try runCommand(
            tmuxURL,
            arguments: ["-S", socketURL.path, "display-message", "-p", "-t", "path-probe", "#{pane_id}|#{pid}"],
            environment: serverEnv
        )
        #expect(meta.status == 0)
        let parts = meta.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|")
        let paneID = try #require(parts.first.map(String.init))
        let serverPID = try #require(parts.last.map(String.init))
        #expect(try runCommand(
            tmuxURL,
            arguments: ["-S", socketURL.path, "set-option", "-pq", "-t", paneID, "@holy_agent_state_owner_v1", "holy"],
            environment: serverEnv
        ).status == 0)

        var launchdEnv: [String: String] = [
            "HOME": root.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMUX": "\(socketURL.path),\(serverPID),0",
            "TMUX_PANE": paneID,
            "HOLY_HOST_STATE_DATABASE": root.appendingPathComponent("host.sqlite3").path,
        ]
        if let tmpdir = ProcessInfo.processInfo.environment["TMPDIR"] {
            launchdEnv["TMPDIR"] = tmpdir
        }
        let hookRun = try runCommand(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: [helperURL.path, "future-harness.v2", "finished", "session-idle", "conv-launchd"],
            environment: launchdEnv
        )
        #expect(hookRun.status == 0)
        let stateRead = try runCommand(
            tmuxURL,
            arguments: ["-S", socketURL.path, "display-message", "-p", "-t", paneID, "#{@holy_agent_state_v1}"],
            environment: serverEnv
        )
        let envelope = try HolyAgentStateEnvelope(
            wireValue: stateRead.output.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        #expect(envelope.source == "future-harness.v2")
        #expect(envelope.lifecycle == .finished)
        #expect(envelope.sessionID == "conv-launchd")
    }

    // Every write of the lifecycle register goes through tmux's comparison.
    // The helper names the register in one `set-option`, and that one is a
    // branch of the `if-shell` on the line above it, never a command of its
    // own. `HolyAgentProgressSequenceTests` holds the same law by counting
    // what the helper actually issues.
    @Test func theHelperWritesTheLifecycleRegisterOnlyInsideTheComparison() throws {
        let register = HolyAgentStateTransport.tmuxOption
        let lines = HolyAgentStateBridge.helperScript.split(separator: "\n", omittingEmptySubsequences: false)
        let writes = lines.indices.filter { lines[$0].contains("set-option") && lines[$0].contains(register) }
        #expect(writes.count == 1)
        let write = try #require(writes.first)
        #expect(lines[write].trimmingCharacters(in: .whitespaces).hasPrefix("\"set-option -p -t '$TMUX_PANE' \(register) "))
        #expect(lines[write - 1].contains(
            "tmux if-shell -F -t \"$TMUX_PANE\" \"#{&&:$ownership,#{==:#{\(register)},$previous}}\""
        ))
    }

    @Test func generatedHelperEmitsParseableMetadataWithoutReadingHookStdin() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-agent-state-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helperURL = root.appendingPathComponent("agent-state-hook.sh")
        let ttyURL = root.appendingPathComponent("tty-capture")
        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        try Data(HolyAgentStateBridge.helperScript.utf8).write(to: helperURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: helperURL.path
        )
        try writeFakeTmux(in: binURL, holyRuntime: "claude")
        #expect(FileManager.default.createFile(atPath: ttyURL.path, contents: Data()))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            helperURL.path,
            "future-harness.v2",
            "needs-user",
            "permission",
            "session|with prompt text\n",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(binURL.path):/usr/bin:/bin"
        environment["TMUX"] = "\(root.path)/socket,1,0"
        environment["TMUX_PANE"] = "%1"
        environment["HOLY_AGENT_STATE_TTY"] = ttyURL.path
        process.environment = environment
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        stdin.fileHandleForWriting.write(Data(#"{"prompt":"TOP SECRET transcript text"}"#.utf8))
        try stdin.fileHandleForWriting.close()
        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus == 0)
        let sequence = try String(contentsOf: ttyURL, encoding: .utf8)
        let prefix = "\u{1B}Ptmux;\u{1B}\u{1B}]777;notify;\(HolyAgentStateTransport.notificationTitle);"
        let suffix = "\u{7}\u{1B}\\"
        #expect(sequence.hasPrefix(prefix))
        #expect(sequence.hasSuffix(suffix))
        let wire = String(sequence.dropFirst(prefix.count).dropLast(suffix.count))
        let envelope = try HolyAgentStateEnvelope(wireValue: wire)
        #expect(envelope.source == "future-harness.v2")
        #expect(envelope.lifecycle == .needsUser)
        #expect(envelope.sessionID == "sessionwithprompttext")
        #expect(envelope.reasonCode == "permission")
        #expect(!wire.contains("TOP SECRET"))
    }

    @Test func generatedHelperIsAQuietNoOpOutsideAHolyOwnedPane() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-agent-state-ownership-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helperURL = root.appendingPathComponent("agent-state-hook.sh")
        let ttyURL = root.appendingPathComponent("tty-capture")
        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        try Data(HolyAgentStateBridge.helperScript.utf8).write(to: helperURL, options: .atomic)
        try writeFakeTmux(in: binURL, holyRuntime: "")
        #expect(FileManager.default.createFile(atPath: ttyURL.path, contents: Data()))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [helperURL.path, "claude", "working", "user-prompt"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(binURL.path):/usr/bin:/bin"
        environment["TMUX"] = "\(root.path)/socket,1,0"
        environment["TMUX_PANE"] = "%1"
        environment["HOLY_AGENT_STATE_TTY"] = ttyURL.path
        process.environment = environment
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus == 0)
        #expect(try Data(contentsOf: ttyURL).isEmpty)
    }

    @Test func adoptedPaneMarkerPublishesAndLastFinishSurvivesLaterLifecycle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-agent-state-finish-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helperURL = root.appendingPathComponent("agent-state-hook.sh")
        let ttyURL = root.appendingPathComponent("tty-capture")
        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        let stateURL = root.appendingPathComponent("tmux-state", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        try Data(HolyAgentStateBridge.helperScript.utf8).write(to: helperURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)
        try writeFakeTmux(in: binURL, holyRuntime: "", holyOwner: "holy")
        #expect(FileManager.default.createFile(atPath: ttyURL.path, contents: Data()))

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(binURL.path):/usr/bin:/bin"
        environment["TMUX"] = "\(root.path)/socket,1,0"
        environment["TMUX_PANE"] = "%1"
        environment["HOLY_AGENT_STATE_TTY"] = ttyURL.path
        environment["HOLY_FAKE_TMUX_STATE_DIR"] = stateURL.path

        #expect(try runHelper(helperURL, lifecycle: "finished", reason: "idle-finished", environment: environment) == 0)
        let lastFinishURL = stateURL.appendingPathComponent("holy_agent_last_finished_v1")
        let firstFinish = try String(contentsOf: lastFinishURL, encoding: .utf8)
        #expect(try HolyAgentStateEnvelope(wireValue: firstFinish).lifecycle == .finished)
        let firstCapture = try Data(contentsOf: ttyURL)

        // A repeated idle notification is the same still-current fact, not a
        // second reply. It must not mint another token or another OSC alert.
        #expect(try runHelper(helperURL, lifecycle: "finished", reason: "idle-finished", environment: environment) == 0)
        #expect(try String(contentsOf: lastFinishURL, encoding: .utf8) == firstFinish)
        #expect(try Data(contentsOf: ttyURL) == firstCapture)

        #expect(try runHelper(helperURL, lifecycle: "working", reason: "user-prompt", environment: environment) == 0)
        let lastUsedURL = stateURL.appendingPathComponent("holy_agent_last_used_v1")
        let lastUsed = try String(contentsOf: lastUsedURL, encoding: .utf8)
        #expect(try HolyAgentStateEnvelope(wireValue: lastUsed).reasonCode == "user-prompt")
        #expect(try String(contentsOf: lastFinishURL, encoding: .utf8) == firstFinish)
        #expect(try runHelper(helperURL, lifecycle: "ended", reason: "session-ended", environment: environment) == 0)
        #expect(try String(contentsOf: lastFinishURL, encoding: .utf8) == firstFinish)
        #expect(try String(contentsOf: lastUsedURL, encoding: .utf8) == lastUsed)

        let latestURL = stateURL.appendingPathComponent("holy_agent_state_v1")
        let latest = try HolyAgentStateEnvelope(
            wireValue: String(contentsOf: latestURL, encoding: .utf8)
        )
        #expect(latest.lifecycle == .ended)
    }

    @Test func generatedHelperRequiresDurableStateBeforeReportingOrEmittingSuccess() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-agent-state-durability-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helperURL = root.appendingPathComponent("agent-state-hook.sh")
        let ttyURL = root.appendingPathComponent("tty-capture")
        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        let stateURL = root.appendingPathComponent("tmux-state", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        try Data(HolyAgentStateBridge.helperScript.utf8).write(to: helperURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)
        try writeFakeTmux(in: binURL, holyRuntime: "claude")
        #expect(FileManager.default.createFile(atPath: ttyURL.path, contents: Data()))

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(binURL.path):/usr/bin:/bin"
        environment["TMUX"] = "\(root.path)/socket,1,0"
        environment["TMUX_PANE"] = "%1"
        environment["HOLY_AGENT_STATE_TTY"] = ttyURL.path
        environment["HOLY_FAKE_TMUX_STATE_DIR"] = stateURL.path

        environment["HOLY_FAKE_TMUX_FAIL_OPTION"] = "@holy_agent_state_v1"
        #expect(try runHelper(
            helperURL,
            lifecycle: "working",
            reason: "user-prompt",
            environment: environment
        ) == 1)
        #expect(try Data(contentsOf: ttyURL).isEmpty)
        #expect(!FileManager.default.fileExists(
            atPath: stateURL.appendingPathComponent("holy_agent_state_v1").path
        ))

        environment["HOLY_FAKE_TMUX_FAIL_OPTION"] = "@holy_agent_last_finished_v1"
        #expect(try runHelper(
            helperURL,
            lifecycle: "finished",
            reason: "turn-finished",
            environment: environment
        ) == 1)
        let latestURL = stateURL.appendingPathComponent("holy_agent_state_v1")
        let finishURL = stateURL.appendingPathComponent("holy_agent_last_finished_v1")
        let committedLatest = try String(contentsOf: latestURL, encoding: .utf8)
        #expect(try HolyAgentStateEnvelope(wireValue: committedLatest).lifecycle == .finished)
        #expect(!FileManager.default.fileExists(atPath: finishURL.path))
        #expect(try Data(contentsOf: ttyURL).isEmpty)

        environment.removeValue(forKey: "HOLY_FAKE_TMUX_FAIL_OPTION")
        #expect(try runHelper(
            helperURL,
            lifecycle: "finished",
            reason: "turn-finished",
            environment: environment
        ) == 0)
        #expect(try String(contentsOf: latestURL, encoding: .utf8) == committedLatest)
        #expect(try String(contentsOf: finishURL, encoding: .utf8) == committedLatest)
        #expect(!(try Data(contentsOf: ttyURL)).isEmpty)

        // The same repair law applies to the independent human-use register:
        // retry the committed latest event rather than minting a fake second
        // prompt timestamp when only the side register failed.
        try Data().write(to: ttyURL)
        environment["HOLY_FAKE_TMUX_FAIL_OPTION"] = "@holy_agent_last_used_v1"
        #expect(try runHelper(
            helperURL,
            lifecycle: "working",
            reason: "user-prompt",
            environment: environment
        ) == 1)
        let committedUse = try String(contentsOf: latestURL, encoding: .utf8)
        let useURL = stateURL.appendingPathComponent("holy_agent_last_used_v1")
        #expect(!FileManager.default.fileExists(atPath: useURL.path))
        #expect(try Data(contentsOf: ttyURL).isEmpty)

        environment.removeValue(forKey: "HOLY_FAKE_TMUX_FAIL_OPTION")
        #expect(try runHelper(
            helperURL,
            lifecycle: "working",
            reason: "user-prompt",
            environment: environment
        ) == 0)
        #expect(try String(contentsOf: latestURL, encoding: .utf8) == committedUse)
        #expect(try String(contentsOf: useURL, encoding: .utf8) == committedUse)
        #expect(!(try Data(contentsOf: ttyURL)).isEmpty)
    }

    @Test(.enabled(if: holyAgentStateRealTmuxURL != nil))
    func dcsWrappedOSCTraversesRealTmuxFromHiddenPane() throws {
        let tmuxURL = try #require(holyAgentStateRealTmuxURL)

        // tmux's AF_UNIX socket path is bounded; macOS's per-user temporary
        // directory is already long enough that a descriptive leaf can exceed
        // it before the server starts.
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("has-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = root.appendingPathComponent("tmux.sock")
        let helperURL = root.appendingPathComponent("agent-state-hook.sh")
        let runnerURL = root.appendingPathComponent("producer.sh")
        let nativeFixtureURL = root.appendingPathComponent("codex")
        let readyURL = root.appendingPathComponent("ready")
        let statusURL = root.appendingPathComponent("status")
        let captureURL = root.appendingPathComponent("typescript")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            _ = try? runCommand(
                tmuxURL,
                arguments: ["-S", socketURL.path, "kill-server"],
                environment: cleanTmuxEnvironment()
            )
            try? FileManager.default.removeItem(at: root)
        }
        try Data(HolyAgentStateBridge.helperScript.utf8).write(to: helperURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)
        let runner = #"""
        #!/bin/sh
        while [ ! -e "$HOLY_READY_FILE" ]; do sleep 0.02; done
        "$HOLY_HELPER" codex finished turn-finished real-tmux fixture-conversation
        result=$?
        printf '%s' "$result" > "$HOLY_STATUS_FILE"
        sleep 0.2
        exit "$result"
        """# + "\n"
        try HolyAgentStateHelperFixture.buildNativeProducer(at: nativeFixtureURL)
        try Data(runner.utf8).write(to: runnerURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runnerURL.path)

        var serverEnvironment = cleanTmuxEnvironment()
        serverEnvironment["HOLY_READY_FILE"] = readyURL.path
        serverEnvironment["HOLY_HELPER"] = helperURL.path
        serverEnvironment["HOLY_STATUS_FILE"] = statusURL.path
        #expect(
            try runCommand(
                tmuxURL,
                arguments: [
                    "-S", socketURL.path,
                    "-f", "/dev/null",
                    "new-session", "-d",
                    "-s", "holy-state-test",
                    "-n", "visible",
                    "sleep 30",
                ],
                environment: serverEnvironment
            ).status == 0
        )
        #expect(
            try runCommand(
                tmuxURL,
                arguments: [
                    "-S", socketURL.path,
                    "new-window", "-d",
                    "-t", "holy-state-test",
                    "-n", "producer",
                    "\(nativeFixtureURL.path) \(runnerURL.path)",
                ],
                environment: serverEnvironment
            ).status == 0
        )
        let paneResult = try runCommand(
            tmuxURL,
            arguments: [
                "-S", socketURL.path,
                "display-message", "-p",
                "-t", "holy-state-test:producer",
                "#{pane_id}",
            ],
            environment: serverEnvironment
        )
        let paneID = paneResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(paneResult.status == 0)
        #expect(paneID.hasPrefix("%"))
        #expect(
            try runCommand(
                tmuxURL,
                arguments: [
                    "-S", socketURL.path,
                    "set-option", "-pq",
                    "-t", paneID,
                    "@holy_runtime", "codex",
                ],
                environment: serverEnvironment
            ).status == 0
        )

        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        attach.arguments = [
            "-q", "-F", captureURL.path,
            tmuxURL.path,
            "-S", socketURL.path,
            "attach-session", "-t", "holy-state-test:visible",
        ]
        attach.environment = cleanTmuxEnvironment()
        attach.standardInput = Pipe()
        attach.standardOutput = Pipe()
        attach.standardError = Pipe()
        try attach.run()

        let clientAttached = try waitUntil(timeout: 10) {
            let result = try runCommand(
                tmuxURL,
                arguments: ["-S", socketURL.path, "list-clients", "-F", "#{client_name}"],
                environment: serverEnvironment
            )
            return result.status == 0 && !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        #expect(clientAttached)
        guard clientAttached else {
            attach.terminate()
            return
        }
        #expect(FileManager.default.createFile(atPath: readyURL.path, contents: Data()))
        let producerFinished = try waitUntil(timeout: 10) {
            FileManager.default.fileExists(atPath: statusURL.path)
        }
        #expect(producerFinished)
        #expect(try String(contentsOf: statusURL, encoding: .utf8) == "0")

        _ = try runCommand(
            tmuxURL,
            arguments: ["-S", socketURL.path, "kill-server"],
            environment: serverEnvironment
        )
        let attachExited = waitForExit(attach, timeout: 10)
        #expect(attachExited)
        if !attachExited {
            attach.terminate()
        }

        let capture = try Data(contentsOf: captureURL)
        let rawOSCPrefix = Data(
            "\u{1B}]777;notify;\(HolyAgentStateTransport.notificationTitle);v1|codex|finished|".utf8
        )
        #expect(capture.range(of: rawOSCPrefix) != nil)
        #expect(capture.range(of: Data("|real-tmux|turn-finished\u{7}".utf8)) != nil)
    }

    @Test func generatedHelperRejectsUncontrolledSourceAndLifecycle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-agent-state-invalid-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helperURL = root.appendingPathComponent("agent-state-hook.sh")
        let ttyURL = root.appendingPathComponent("tty-capture")
        try Data(HolyAgentStateBridge.helperScript.utf8).write(to: helperURL, options: .atomic)
        #expect(FileManager.default.createFile(atPath: ttyURL.path, contents: Data()))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [helperURL.path, "bad;source", "thinking", "free prose"]
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "TMUX")
        environment.removeValue(forKey: "TMUX_PANE")
        environment["HOLY_AGENT_STATE_TTY"] = ttyURL.path
        process.environment = environment
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus == 64)
        #expect(try Data(contentsOf: ttyURL).isEmpty)
    }

    @Test func helperObserverRefusalIsSilentWhileStrictModeStillFails() throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: "claude")
        defer { fixture.remove() }
        let helper = fixture.root.appendingPathComponent("observer-hook.sh")
        try HolyAgentStateBridge.helperScript.write(to: helper, atomically: true, encoding: .utf8)
        var environment = cleanTmuxEnvironment()
        environment["HOME"] = fixture.root.path
        environment["TMUX"] = "/fixture/socket,999,0"
        environment["TMUX_PANE"] = "%3"
        let bin = fixture.root.appendingPathComponent("bin")
        try writeFakeTmux(in: bin, holyRuntime: "claude", holyOwner: "holy")
        environment["PATH"] = bin.path + ":/usr/bin:/bin"
        let arguments = [helper.path, "claude", "finished", "turn-finished", "--native"]
        for strict in [false, true] {
            environment["HOLY_HOOK_STRICT_EXIT"] = strict ? "1" : nil
            let process = Process()
            let output = Pipe(), error = Pipe(), input = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = arguments
            process.environment = environment
            process.standardOutput = output
            process.standardError = error
            process.standardInput = input
            try process.run()
            input.fileHandleForWriting.write(Data(#"{"session_id":"child","agent_id":"subagent","prompt":"private"}"#.utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            #expect(process.terminationStatus == (strict ? 1 : 0))
            #expect(output.fileHandleForReading.readDataToEndOfFile().isEmpty)
            let errorData = error.fileHandleForReading.readDataToEndOfFile()
            #expect(errorData.isEmpty == !strict)
        }
    }

    private func hookCommands(in root: [String: Any]) -> [String] {
        guard let hooks = root["hooks"] as? [String: Any] else { return [] }
        return hooks.values.flatMap { value -> [String] in
            guard let groups = value as? [[String: Any]] else { return [] }
            return hookCommands(inGroups: groups)
        }
    }

    private func hookCommands(inGroups groups: [[String: Any]]) -> [String] {
        groups.flatMap { group in
            (group["hooks"] as? [[String: Any]] ?? []).compactMap {
                $0["command"] as? String
            }
        }
    }

    private func promptHandlers(in root: [String: Any]) -> [String] {
        guard let hooks = root["hooks"] as? [String: Any] else { return [] }
        return hooks.values.flatMap { value -> [String] in
            guard let groups = value as? [[String: Any]] else { return [] }
            return groups.flatMap { group in
                (group["hooks"] as? [[String: Any]] ?? []).compactMap {
                    $0["prompt"] as? String
                }
            }
        }
    }

    private func canonicalJSON(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    private func writeFakeTmux(
        in directory: URL,
        holyRuntime: String,
        holyOwner: String = ""
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let header = """
        #!/bin/sh
        export HOLY_FAKE_TMUX_STATE_DIR="${HOLY_FAKE_TMUX_STATE_DIR:-\(directory.path)}"
        export HOLY_FAKE_TMUX_RUNTIME='\(holyRuntime)'
        export HOLY_FAKE_TMUX_OWNER='\(holyOwner)'
        """ + "\n"
        let script = HolyAgentStateHelperFixture.standIn.replacingOccurrences(of: "#!/bin/sh\n", with: header)
        let process = HolyAgentStateHelperFixture.processStandIn.replacingOccurrences(
            of: "native = os.environ.get(\"HOLY_FAKE_TMUX_RUNTIME\") or \"claude\"",
            with: "native = '\(holyRuntime.isEmpty ? "claude" : holyRuntime)'"
        )
        for (name, contents) in [("tmux", script), ("ps", process)] {
            let url = directory.appendingPathComponent(name)
            try Data(contents.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    private func runHelper(
        _ helperURL: URL,
        lifecycle: String,
        reason: String,
        environment: [String: String]
    ) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [helperURL.path, "claude", lifecycle, reason, "adopted-session"]
        process.environment = environment
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func cleanTmuxEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "TMUX")
        environment.removeValue(forKey: "TMUX_PANE")
        environment["TERM"] = "xterm-256color"
        environment["HOLY_HOST_STATE_DATABASE"] = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-hook-journal-" + UUID().uuidString + ".sqlite3").path
        return environment
    }

    private func runCommand(
        _ executableURL: URL,
        arguments: [String],
        environment: [String: String]
    ) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(bytes: data, encoding: .utf8) ?? "")
    }

    private func waitUntil(
        timeout: TimeInterval,
        condition: () throws -> Bool
    ) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if try condition() { return true }
            Thread.sleep(forTimeInterval: 0.025)
        } while Date() < deadline
        return try condition()
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
        if !process.isRunning { return true }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        if !process.isRunning { return true }
        return exited.wait(timeout: .now() + timeout) == .success
    }
}
