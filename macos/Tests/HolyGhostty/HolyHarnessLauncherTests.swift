import AppKit
import Foundation
import SwiftUI
import Testing
import Vision
@testable import Ghostty

@MainActor
struct HolyHarnessLauncherTests {
    fileprivate static func makeRemoteFixtureProfile(host: HolyRemoteHostRecord, socketName: String) -> HolyLaunchProfile {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Studio Shell")
        spec.transport = .init(kind: .ssh, hostLabel: host.displayTitle, sshDestination: host.sshDestination)
        spec.tmux = .init(socketName: socketName, sessionName: "fixture-remote", createIfMissing: false)
        spec.workingDirectory = "/Users/operator/Custom-Coding"
        return HolyLaunchProfile(
            name: "Studio",
            sourceKind: .remoteHost,
            sourceRemoteHostID: host.id,
            launchSpec: spec
        )
    }

    fileprivate static func makeIsolatedLocalProfile(socketName: String, workingDirectory: String) -> HolyLaunchProfile {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Local Fixture Shell")
        spec.transport = .local
        spec.tmux = .init(socketName: socketName, sessionName: nil, createIfMissing: true)
        spec.workingDirectory = workingDirectory
        return HolyLaunchProfile(
            name: "Local Mac",
            sourceKind: .localDefault,
            launchSpec: spec
        )
    }

    fileprivate static func snapshotSheet<V: View>(_ view: V, width: CGFloat = 460, name: String) async throws -> [String] {
        let probe = NSHostingView(rootView: view.frame(width: width))
        probe.layoutSubtreeIfNeeded()
        let naturalHeight = max(180, ceil(probe.fittingSize.height))
        let size = NSSize(width: width, height: naturalHeight)

        let scaled = view
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .scaleEffect(2, anchor: .topLeading)
            .frame(width: size.width * 2, height: size.height * 2, alignment: .topLeading)
        let hosting = NSHostingView(rootView: scaled)
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: size.width * 2, height: size.height * 2))
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: hosting.frame.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        hosting.layoutSubtreeIfNeeded()

        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))

        let snapshotDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".dev/mn-413611", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        try png.write(to: snapshotDir.appendingPathComponent("\(name).png"))

        let cgImage = try #require(bitmap.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    @Test func newHarnessesKeepTypedRuntimeAndQuotedOptionsAcrossHosts() {
        let drafts: [(HolyHarnessLaunchDraft, HolySessionRuntime, String)] = [
            (.init(mode: .harness(.droid), workingDirectory: "/fixture/repo",
                   enabledToggleIDs: ["use_spec", "no_telemetry", "no_cloud_sync"], selectedChoices: ["auto": "medium"],
                   textValues: ["settings": "/fixture/my settings.json"]), .droid,
             "droid --use-spec --no-telemetry --no-cloud-sync --auto medium --settings '/fixture/my settings.json'"),
            (.init(mode: .harness(.cursor), workingDirectory: "/fixture/repo",
                   enabledToggleIDs: ["continue", "force", "plan", "trust", "approve_mcps"], selectedChoices: ["mode": "ask", "sandbox": "enabled"],
                   textValues: ["model": "claude-opus-4-8[effort=high]"]), .cursor,
             "cursor-agent --continue --force --plan --trust --approve-mcps --mode ask --sandbox enabled --model 'claude-opus-4-8[effort=high]'"),
            (.init(mode: .harness(.amp), workingDirectory: "/fixture/repo",
                   enabledToggleIDs: ["no_ide", "fast", "no_notifications", "no_remote_terminal"],
                   selectedChoices: ["mode": "ultra", "effort": "xhigh", "visibility": "private"], textValues: ["model": "openai/gpt-6-astra"]), .amp,
             "amp --no-ide --fast --no-notifications --no-remote-control-terminal --mode ultra --effort xhigh --visibility private --model openai/gpt-6-astra"),
        ]
        for (draft, runtime, command) in drafts {
            #expect(draft.commandLine() == command)
            for remote in [false, true] {
                var profile = HolyLaunchProfile.localDefault()
                if remote { profile.launchSpec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio") }
                let spec = draft.launchSpec(profile: profile, directory: "/fixture/repo", title: runtime.displayName)
                #expect(spec.runtime == runtime)
                let prefixes: [HolySessionRuntime: String] = [
                    .droid: "PATH=\"$HOME/.factory/bin:$HOME/.local/bin:$PATH\" ",
                    .cursor: "PATH=\"$HOME/.local/share/cursor-agent:$HOME/.local/bin:$PATH\" ",
                    .amp: "PATH=\"$HOME/.amp/bin:$HOME/.local/bin:$PATH\" ",
                ]
                #expect(spec.command == (prefixes[runtime] ?? "") + command)
                #expect(spec.initialInput == nil)
                #expect(spec.transport.isRemote == remote)
            }
        }
        #expect(HolyHarnessCatalog.droid.toggles.allSatisfy { !$0.flag.contains(" ") })
    }

    @Test func shoggothRemoteProbeRequiresExplicitConfiguration() {
        #expect(HolyShoggothGuide.remoteProbeURL(environment: [:]) == "http://127.0.0.1:5003/api/extra/version")
        #expect(HolyShoggothGuide.remoteProbeURL(environment: ["HOLY_SHOGGOTH_REMOTE_URL": "  "]) == "http://127.0.0.1:5003/api/extra/version")
        #expect(HolyShoggothGuide.remoteProbeURL(environment: ["HOLY_SHOGGOTH_REMOTE_URL": " https://models.example.com/kobold/// "]) == "https://models.example.com/kobold/api/extra/version")
        for value in ["models.example.com", "file:///model", "http://", "http://host:bad",
                      "http://host:0", "http://host:65536", "http://user:secret@example.com",
                      "http://host/?token=secret", "http://host/#fragment", "http://bad host"] {
            #expect(HolyShoggothGuide.remoteProbeURL(environment: ["HOLY_SHOGGOTH_REMOTE_URL": value]) == nil)
        }
    }

    @Test func shoggothDraftKeepsRuntimeAndExactOptionsOnLocalAndRemoteHosts() {
        let draft = HolyHarnessLaunchDraft(mode: .harness(.shoggoth), workingDirectory: "/fixture/repo",
            enabledToggleIDs: ["continue", "read_tools"], selectedChoices: ["frame": "salon", "backend": "local-31b-base"],
            textValues: ["loom": "4", "temp": "0.95"])
        #expect(draft.commandLine() == "holy-shoggoth --continue --read-tools --frame salon --backend local-31b-base --loom 4 --temp 0.95")
        #expect(HolyHarnessKind.shoggoth.descriptor.sheetTitle == "New Holy Shoggoth Session")
        #expect(HolyHarnessCatalog.shoggoth.choices.first { $0.id == "mode" }?.choices == [
            "dialogue", "triad", "slate", "geiger", "ratchet", "socratic"
        ])
        #expect(HolyHarnessCatalog.shoggoth.choices.first { $0.id == "frame" }?.choices == [
            "salon", "adversary", "council", "dmt", "thoth",
            "marginalia", "collider", "blindseer", "retrospect", "raw"
        ])
        #expect(HolyHarnessCatalog.shoggoth.choices.first { $0.id == "backend" }?.choices == [
            "auto", "local-70b-base", "local-31b-base", "local-128b-solo",
            "local-31b-creative", "local-31b-instruct", "local-31b-literary", "local-31b-voice",
            "remote-gpu", "remote-27b", "remote-24b-base", "remote-24b-dialogue",
            "or-llama-405b-base", "or-hermes-405b", "or-r1-zero"
        ])
        let dmtDraft = HolyHarnessLaunchDraft(mode: .harness(.shoggoth), workingDirectory: "/fixture/repo",
            selectedChoices: ["frame": "dmt", "backend": "local-70b-base"])
        #expect(dmtDraft.commandLine() == "holy-shoggoth --frame dmt --backend local-70b-base")
        let triadDraft = HolyHarnessLaunchDraft(mode: .harness(.shoggoth), workingDirectory: "/fixture/repo",
            selectedChoices: ["mode": "triad", "frame": "thoth", "backend": "local-31b-base"])
        #expect(triadDraft.commandLine() == "holy-shoggoth --mode triad --frame thoth --backend local-31b-base")
        #expect(Set(HolyShoggothGuide.modes.map(\.id)) == Set(HolyHarnessCatalog.shoggoth.choices.first { $0.id == "mode" }?.choices ?? []))
        #expect(Set(HolyShoggothGuide.frames.map(\.id)) == Set(HolyHarnessCatalog.shoggoth.choices.first { $0.id == "frame" }?.choices ?? []))
        #expect(Set(HolyShoggothGuide.backends.map(\.id)) == Set(HolyHarnessCatalog.shoggoth.choices.first { $0.id == "backend" }?.choices ?? []))
        #expect(HolyShoggothGuide.backends.allSatisfy {
            ($0.speed.contains("tok/s") || $0.speed == "Server-dependent") && !$0.whyPick.isEmpty
        })
        #expect(HolyShoggothGuide.backends.first { $0.id == "local-70b-base" }?.probeURL == "http://127.0.0.1:5001/v1/models")
        #expect(HolyShoggothGuide.backends.first { $0.id == "local-31b-instruct" }?.probeURL == "http://127.0.0.1:5004/api/extra/version")
        #expect(HolySessionRuntime.rosterOrder == [.antigravity, .claude, .codex, .droid, .cursor, .amp, .shoggoth, .opencode, .shell])
        for remote in [false, true] {
            var profile = HolyLaunchProfile.localDefault()
            if remote { profile.launchSpec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio") }
            let spec = draft.launchSpec(profile: profile, directory: "/fixture/repo", title: "Holy Shoggoth")
            #expect(spec.runtime == .shoggoth)
            #expect(spec.command == "PATH=\"$HOME/.local/bin:$PATH\" " + (draft.commandLine() ?? ""))
            #expect(spec.initialInput == nil)
            #expect(spec.transport.isRemote == remote)
        }
    }

    @Test func catalogBuildsVerifiedCommandsForAllFourHarnessesAndRejectsMultilineFlags() {
        #expect(HolyHarnessCatalog.all.map(\.executable) == ["claude", "codex", "agy", "droid", "cursor-agent", "amp", "holy-shoggoth", "opencode"])

        var claudeDraft = HolyHarnessLaunchDraft(
            mode: .harness(.claude),
            selectedProfileID: nil,
            workingDirectory: "/tmp/repo",
            enabledToggleIDs: ["continue", "skip_permissions"],
            textValues: ["model": "opus"]
        )
        #expect(claudeDraft.commandLine() == "claude --continue --dangerously-skip-permissions --model opus")
        claudeDraft.additionalFlags = "--add-dir ../shared"
        #expect(claudeDraft.commandLine() == "claude --continue --dangerously-skip-permissions --model opus --add-dir ../shared")

        let codexDraft = HolyHarnessLaunchDraft(
            mode: .harness(.codex),
            selectedProfileID: nil,
            workingDirectory: "/tmp/repo",
            enabledToggleIDs: ["approve_for_me", "search", "no_daemon"],
            selectedChoices: ["sandbox": "workspace-write"],
            textValues: ["model": "gpt-5.1"]
        )
        #expect(codexDraft.commandLine() == "codex --no-daemon --approve-for-me --search --sandbox workspace-write --model gpt-5.1")

        let agyDraft = HolyHarnessLaunchDraft(
            mode: .harness(.antigravity),
            selectedProfileID: nil,
            workingDirectory: "/tmp/repo",
            enabledToggleIDs: ["continue", "sandbox"],
            selectedChoices: ["mode": "accept-edits", "effort": "high"]
        )
        #expect(agyDraft.commandLine() == "agy --mode accept-edits --effort high")

        var opencodeDraft = HolyHarnessLaunchDraft(
            mode: .harness(.opencode),
            selectedProfileID: nil,
            workingDirectory: "/tmp/repo",
            enabledToggleIDs: ["auto", "pure", "mini"]
        )
        #expect(opencodeDraft.commandLine() == "opencode --standalone --auto")
        opencodeDraft.textValues = ["model": " openai/gpt-6-astra-pro "]
        #expect(opencodeDraft.commandLine()
            == #"OPENCODE_CONFIG_CONTENT='{"model":"openai/gpt-6-astra-pro"}' opencode --standalone --auto"#)
        opencodeDraft.textValues = ["model": "openai/gpt-6-astra-pro#xhigh", "session": "ses_d8613e73effe43hu5aPKhDjRe5"]
        #expect(opencodeDraft.commandLine()
            == #"OPENCODE_CONFIG_CONTENT='{"agents":{"build":{"model":"openai/gpt-6-astra-pro#xhigh"}},"model":"openai/gpt-6-astra-pro"}'"#
            + " opencode --standalone --auto --session ses_d8613e73effe43hu5aPKhDjRe5")
        #expect(HolyHarnessLaunchDraft.openCodeConfiguration(model: "a/b#") == #"{"model":"a/b"}"#)
        // Quotes stay JSON data and then one shell word.
        opencodeDraft.textValues = ["model": #"a/b","x":"it's"#]
        #expect(HolyFreshLeadLaunchPlan.shellSplit(opencodeDraft.commandLine() ?? "")
            == [#"OPENCODE_CONFIG_CONTENT={"model":"a/b\",\"x\":\"it's"}"#, "opencode", "--standalone", "--auto"])
        #expect(HolyHarnessCatalog.opencode.toggles.map(\.flag) == ["--continue", "--auto"])
        #expect(HolyHarnessCatalog.opencode.textOptions.map(\.id) == ["model", "session"])
        // A model named after another harness never changes what the typed command is.
        #expect(HolySession.inferredRuntimeForTesting(launchRuntime: .shell, command: nil,
            initialInput: #"cd /tmp/x && OPENCODE_CONFIG_CONTENT='{"model":"anthropic/claude-opus-5-5"}' opencode --standalone"# + "\n") == .opencode)

        opencodeDraft.additionalFlags = "--prompt hi\nrm -rf /"
        #expect(opencodeDraft.hasNewlineInOptions)
    }

    @Test func harnessSheetLaunchesOrdinaryShellPreservesDefaultHostOnOneTimeOverrideAndRendersSnapshots() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        let localDir = fixture.directory.appendingPathComponent("local-project", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)

        let localProfile = Self.makeIsolatedLocalProfile(socketName: fixture.socket, workingDirectory: localDir.path)
        let studioHost = fixture.remoteHost("Studio")
        let studioProfile = Self.makeRemoteFixtureProfile(host: studioHost, socketName: fixture.socket)
        fixture.store.setLaunchProfilesForTesting([studioProfile, localProfile], defaultProfileID: studioProfile.id)

        // Present Codex launch sheet: inherits default host (Studio) and Studio's directory.
        fixture.store.presentHarnessLaunchSheet(.codex)
        #expect(fixture.store.launchSheetPresented)
        #expect(fixture.store.launchSheetDraft.selectedProfileID == studioProfile.id)
        #expect(fixture.store.launchSheetDraft.workingDirectory == "/Users/operator/Custom-Coding")

        // Snapshot 1: collapsed by default (minimal, clean, quick).
        let collapsedLines = try await Self.snapshotSheet(
            HolyHarnessLaunchSheet(store: fixture.store, initiallyExpanded: false),
            name: "harness-sheet-collapsed"
        )
        let collapsedText = collapsedLines.joined(separator: "\n")
        #expect(collapsedText.contains("New Codex Session"))
        #expect(collapsedText.localizedCaseInsensitiveContains("Directory"))
        #expect(collapsedText.contains("Options"))
        #expect(collapsedText.contains("Launch"))
        #expect(!collapsedText.contains("Auto-review approvals"), "Flags must stay hidden while Options is collapsed")

        // Switch host to Local Mac for this single launch and customize directory + flags.
        fixture.store.selectLaunchSheetHost(profileID: localProfile.id)
        #expect(fixture.store.defaultLaunchProfile?.id == studioProfile.id, "One-time host selection must not mutate default host")
        #expect(fixture.store.launchSheetDraft.workingDirectory == localDir.path)

        let chosenSubdir = localDir.appendingPathComponent("holy-oss-demo", isDirectory: true)
        try FileManager.default.createDirectory(at: chosenSubdir, withIntermediateDirectories: true)
        fixture.store.launchSheetDraft.workingDirectory = chosenSubdir.path
        fixture.store.launchSheetDraft.enabledToggleIDs = ["approve_for_me", "search"]

        // Snapshot 2: expanded Options showing curated flags and live command preview.
        let expandedLines = try await Self.snapshotSheet(
            HolyHarnessLaunchSheet(store: fixture.store, initiallyExpanded: true),
            name: "harness-sheet-expanded"
        )
        let expandedText = expandedLines.joined(separator: "\n")
            .replacingOccurrences(of: "—-", with: "--")
            .replacingOccurrences(of: "–-", with: "--")
        #expect(expandedText.contains("Auto-review approvals"))
        #expect(expandedText.contains("codex --no-daemon --approve-for-me --search"))
        #expect(expandedText.contains("Launch"))

        // Launch! Creates an ordinary shell session on Local Mac in chosenSubdir with initialInput typed in.
        let session = try #require(fixture.store.launchFromSheetDraft())
        let expectedInitialInput = "cd \(HolyHarnessLaunchDraft.shellArgument(chosenSubdir.path)) && codex --no-daemon --approve-for-me --search\n"
        #expect(!fixture.store.launchSheetPresented)
        #expect(fixture.store.defaultLaunchProfile?.id == studioProfile.id, "Saved default host remains Studio")
        #expect(session.record.launchSpec.runtime == .shell)
        #expect(session.record.launchSpec.command == nil)
        #expect(session.record.launchSpec.transport.kind == .local)
        #expect(session.record.launchSpec.workingDirectory == chosenSubdir.path)
        #expect(session.record.launchSpec.resolvedTitle == "holy-oss-demo")
        #expect(session.record.launchSpec.initialInput == expectedInitialInput)
        #expect(fixture.viewers.launches.last?.initialInput == expectedInitialInput)

        // Runtime inference classifies the plain shell session from its typed initialInput,
        // and strips the leading `cd <dir>` so a directory named `claude-notes` never misclassifies agy or shell.
        #expect(
            HolySession.inferredRuntimeForTesting(
                launchRuntime: session.record.launchSpec.runtime,
                command: session.record.launchSpec.command,
                initialInput: session.record.launchSpec.initialInput
            ) == .codex
        )
        #expect(
            HolySession.inferredRuntimeForTesting(
                launchRuntime: .shell,
                command: nil,
                initialInput: "cd /tmp/claude-notes && agy --continue\n"
            ) == .antigravity
        )
        #expect(
            HolySession.inferredRuntimeForTesting(
                launchRuntime: .shell,
                command: nil,
                initialInput: "cd /tmp/claude-notes\n"
            ) == nil
        )
    }

    @Test func localTmuxBootstrapDeliversInitialInputIntoInteractiveShellAndLeavesShellAlive() async throws {
        let socket = "mn-413611-" + UUID().uuidString.prefix(8).lowercased()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mn-413611-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "TMUX")
        environment.removeValue(forKey: "TMUX_PANE")
        environment.removeValue(forKey: "TMUX_TMPDIR")
        environment["HOLY_HOST_STATE_DATABASE"] = tempRoot.appendingPathComponent("host.sqlite3").path

        func run(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
            } catch {
                return (-1, "\(error)")
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .newlines)
            return (process.terminationStatus, output)
        }

        defer {
            _ = run("/bin/zsh", ["-lc", "tmux -L '\(socket)' kill-server >/dev/null 2>&1 || true"])
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let markerFile = tempRoot.appendingPathComponent("ran.txt")
        let quotedTempRoot = HolyHarnessLaunchDraft.shellArgument(tempRoot.path)
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "probe")
        spec.runtime = .shell
        spec.command = nil
        spec.workingDirectory = tempRoot.path
        spec.initialInput = "cd \(quotedTempRoot) && pwd > '\(markerFile.path)'\n"
        spec.tmux = .init(socketName: socket, sessionName: "harness-probe", createIfMissing: true)

        // SurfaceConfiguration clears outer PTY initialInput when tmux bootstrap handles it.
        let surfaceConfig = HolyTmuxCommandBuilder.surfaceConfiguration(for: spec)
        #expect(surfaceConfig.initialInput == nil)

        let create = try #require(HolyTmuxCommandBuilder.detachedCreateCommand(for: spec))
        let created = run(create.executablePath, create.arguments)
        #expect(created.status == 0, "\(created.output)")

        // Wait until the login shell executes the queued command and writes markerFile.
        let deadline = ContinuousClock.now + .seconds(8)
        while !FileManager.default.fileExists(atPath: markerFile.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }

        let recordedPwd = try String(contentsOf: markerFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(
            URL(fileURLWithPath: recordedPwd).standardizedFileURL.path
                == tempRoot.standardizedFileURL.path
        )

        let paneState = run("/bin/zsh", ["-lc", "tmux -L '\(socket)' display-message -p -t '=harness-probe:' '#{pane_dead}'"])
        #expect(paneState.output == "0", "Interactive shell must remain alive after typed command finishes")
    }
}

@MainActor
struct HolyShoggothSelectionDeckTests {
    @Test func shoggothSelectionDeckRendersModesFramesAndModelSpeeds() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        let localDir = fixture.directory.appendingPathComponent("shoggoth-project", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        let localProfile = HolyHarnessLauncherTests.makeIsolatedLocalProfile(socketName: fixture.socket, workingDirectory: localDir.path)
        let studioHost = fixture.remoteHost("Studio")
        let studioProfile = HolyHarnessLauncherTests.makeRemoteFixtureProfile(host: studioHost, socketName: fixture.socket)
        fixture.store.setLaunchProfilesForTesting([studioProfile, localProfile], defaultProfileID: studioProfile.id)

        fixture.store.presentHarnessLaunchSheet(.shoggoth)
        let theoryPreset = try #require(HolyShoggothGuide.presets.first { $0.id == "theory_invention" })
        HolyShoggothGuide.applyPreset(theoryPreset, to: &fixture.store.launchSheetDraft)
        #expect(fixture.store.launchSheetDraft.commandLine() == "holy-shoggoth --mode ratchet --frame thoth --backend local-70b-base")

        let planningPreset = try #require(HolyShoggothGuide.presets.first { $0.id == "longform_planning" })
        HolyShoggothGuide.applyPreset(planningPreset, to: &fixture.store.launchSheetDraft)
        #expect(fixture.store.launchSheetDraft.commandLine() == "holy-shoggoth --mode slate --backend remote-gpu")

        HolyShoggothGuide.applyPreset(theoryPreset, to: &fixture.store.launchSheetDraft)
        let shoggothLines = try await HolyHarnessLauncherTests.snapshotSheet(
            HolyHarnessLaunchSheet(store: fixture.store),
            width: 940,
            name: "shoggoth-selection-sheet"
        )
        let shoggothText = shoggothLines.joined(separator: "\n")
        #expect(shoggothText.contains("New Holy Shoggoth Session"))
        #expect(shoggothText.contains("Theory & Invention"))
        #expect(shoggothText.contains("Wild Brainstorm"))
        #expect(shoggothText.contains("Longform Planning"))
        #expect(shoggothText.contains("Gut Hunch"))
        #expect(shoggothText.contains("Server-dependent"))
        #expect(shoggothText.localizedCaseInsensitiveContains("When to pick"))
    }
}
