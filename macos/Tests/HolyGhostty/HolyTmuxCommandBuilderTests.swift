import Foundation
import Testing
@testable import Ghostty

private let holyTmuxAvailableForExactTargetTests: Bool = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", "command -v tmux >/dev/null 2>&1"]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}()

/// tmux matches a bare `-t name` by prefix when no exact session exists, so a
/// spawn or restore naming `lane` could attach to, or stamp metadata onto, an
/// existing `lane-2` (receipt: lane mn-e6e3d0, tmux 3.7c). Every target the
/// builder emits for a session name must be the exact form.
struct HolyTmuxCommandBuilderTests {
    @MainActor
    @Test func newPaneClearsRuntimeIdentityAtBothEnvironmentAndBootstrapBoundaries() throws {
        var spec = Self.spec(socketName: "holy-test-runtime-registry", createIfMissing: true, ssh: false)
        for key in HolyRuntimeRegistry.sessionIdentityEnvironmentKeys { spec.environment[key] = "parent-id" }
        for key in ["FACTORY_API_KEY", "CURSOR_API_KEY", "AMP_API_KEY"] { spec.environment[key] = "fixture-api-value" }
        let config = HolyTmuxCommandBuilder.surfaceConfiguration(for: spec, isTesting: true)
        for key in HolyRuntimeRegistry.sessionIdentityEnvironmentKeys { #expect(config.environmentVariables[key] == "") }
        for key in ["FACTORY_API_KEY", "CURSOR_API_KEY", "AMP_API_KEY"] { #expect(config.environmentVariables[key] == "fixture-api-value") }
        let commands = Self.allCommands(in: try #require(config.command))
        let creation = try #require(commands.first { $0.contains(where: { $0.hasPrefix("\"new-session\"") }) })
        for key in HolyRuntimeRegistry.sessionIdentityEnvironmentKeys { #expect(creation.joined().contains("\(key)=")) }
        #expect(Self.allCommands(in: HolyTmuxCommandBuilder.paneBootstrapCommand(for: spec))
            .contains(["unset"] + HolyRuntimeRegistry.sessionIdentityEnvironmentKeys))
    }

    @Test func managedServerFollowsTheLatestFocusedClient() {
        let commands = HolyTmuxCommandBuilder.managedServerConfigurationCommands(tmuxPrefix: ["tmux", "-L", "fixture"])
        let arguments = commands.flatMap(Self.allCommands(in:))
        #expect(arguments.contains(["tmux", "-L", "fixture", "set-option", "-gq", "window-size", "latest"]))
        #expect(arguments.contains(["tmux", "-L", "fixture", "set-option", "-gq", "focus-events", "on"]))
    }

    @MainActor
    @Test(arguments: [nil, "", "  ", "default", "holy", " holy "] as [String?], [true, false])
    func testSurfacesRefuseProductionSockets(socket: String?, createIfMissing: Bool) throws {
        var spec = Self.spec(createIfMissing: createIfMissing, ssh: false)
        spec.tmux?.socketName = socket
        spec.initialInput = "must not be delivered"
        let config = HolyTmuxCommandBuilder.surfaceConfiguration(for: spec, isTesting: true)
        #expect(config.command == "printf '%s\\n' 'Test surface refused: production tmux socket is forbidden under XCTest.' >&2; exit 1")
        #expect(config.initialInput == nil)
        #expect(!Self.allCommands(in: try #require(config.command)).contains(where: Self.isTmux))
    }

    @MainActor
    @Test func testSurfacesAllowPrivateSocketsAndNonTmuxCommands() throws {
        let spec = Self.spec(socketName: "holy-test-\(UUID())", createIfMissing: true, ssh: false)
        let config = HolyTmuxCommandBuilder.surfaceConfiguration(for: spec, isTesting: true)
        #expect(Self.allCommands(in: try #require(config.command)).contains(where: Self.isTmux))
        var sleeping = spec
        sleeping.tmux = nil
        sleeping.command = "/bin/sleep 60"
        sleeping.initialInput = "test input"
        let isolated = HolyTmuxCommandBuilder.surfaceConfiguration(for: sleeping, isTesting: true)
        #expect(isolated.command == sleeping.command)
        #expect(isolated.initialInput == sleeping.initialInput)
    }

    /// `lane` is a prefix of `lane-2`, the collision the bare form falls into.
    private static let sessionName = "lane"
    private static let sessionTarget = "=lane"
    private static let paneTarget = "=lane:"

    /// Not `holy`: the managed socket makes the builder write the app's
    /// managed-tmux.conf, and these tests must not touch app data.
    private static func spec(
        socketName: String = "mn-8905ec",
        createIfMissing: Bool,
        ssh: Bool
    ) -> HolySessionLaunchSpec {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Lane")
        spec.runtime = .claude
        spec.command = "claude"
        spec.objective = "exact targets"
        spec.workingDirectory = "/tmp/lane"
        spec.tmux = .init(socketName: socketName, sessionName: sessionName, createIfMissing: createIfMissing)
        if ssh {
            spec.transport = .init(kind: .ssh, hostLabel: "Mac", sshDestination: "operator@mac")
        }
        return spec
    }

    /// Every argv a shell would run, through every nested layer: the outer
    /// zsh, ssh's remote command, tmux's pane command, and `sh -lc` scripts.
    private static func allCommands(in script: String) -> [[String]] {
        let lexer = HolyShellLexer(script)
        return lexer.commands + lexer.nestedScripts.flatMap(allCommands(in:))
    }

    private static func isTmux(_ command: [String]) -> Bool {
        command.contains { ($0 as NSString).lastPathComponent == "tmux" }
    }

    /// (subcommand, target) for every `-t` in a tmux argv. The subcommand is
    /// the first word after tmux's global flags (`-L socket`, `-f file`).
    private static func targets(in commands: [[String]]) -> [(subcommand: String, target: String)] {
        commands.filter(isTmux).flatMap { command -> [(subcommand: String, target: String)] in
            guard let tmux = command.firstIndex(where: { ($0 as NSString).lastPathComponent == "tmux" }) else {
                return []
            }
            var index = command.index(after: tmux)
            while index < command.endIndex, ["-L", "-f", "-S"].contains(command[index]) {
                index += 2
            }
            guard index < command.endIndex else { return [] }
            let subcommand = command[index]
            return command.indices.dropLast()
                .filter { command[$0] == "-t" }
                .map { (subcommand, command[$0 + 1]) }
        }
    }

    private static func mirrorTargets(in commands: [[String]]) -> [String] {
        commands
            .filter { $0.first == "python3" && $0.dropFirst().first == "-c" && $0.contains("sync") }
            .compactMap(\.last)
            .filter { !$0.isEmpty } // the in-pane preamble targets $TMUX_PANE
    }

    @MainActor
    @Test(arguments: [true, false])
    func everyLocalEmittedSessionTargetIsExact(createIfMissing: Bool) throws {
        let spec = Self.spec(createIfMissing: createIfMissing, ssh: false)
        let script = try #require(HolyTmuxCommandBuilder.command(for: spec))
        let commands = Self.allCommands(in: script)
        let targets = Self.targets(in: commands)
        let context = "createIfMissing=\(createIfMissing) local"

        #expect(!targets.isEmpty, "\(context): no tmux target was found; the walk proves nothing")
        #expect(!targets.contains { $0.target == Self.sessionName },
                "\(context): a bare -t \(Self.sessionName) remains: \(targets)")

        let namedTargets = targets.filter { $0.target.contains(Self.sessionName) }
        for (subcommand, target) in namedTargets {
            switch subcommand {
            case "has-session", "attach", "attach-session":
                #expect(target == Self.sessionTarget, "\(context): \(subcommand) -t \(target)")
            default:
                #expect(target == Self.paneTarget, "\(context): \(subcommand) -t \(target)")
            }
        }
        #expect(namedTargets.contains { $0 == ("has-session", Self.sessionTarget) }, "\(context)")
        #expect(namedTargets.contains { $0 == ("attach", Self.sessionTarget) }, "\(context)")
        #expect(namedTargets.contains { $0.subcommand == "set-option" }, "\(context): no ownership stamp")
        if createIfMissing {
            #expect(namedTargets.contains { $0 == ("set-option", Self.paneTarget) }, "\(context)")
        }

        // The host-state preamble hands its target to `list-panes -s -t`.
        let mirrors = Self.mirrorTargets(in: commands)
        #expect(mirrors.contains(Self.paneTarget), "\(context): mirror targets \(mirrors)")
        #expect(!mirrors.contains(Self.sessionName), "\(context): mirror targets \(mirrors)")
    }

    @MainActor
    @Test func remoteLaunchRefusesCreationAndOnlyAttachesAfterIdentityIsBound() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("htb-" + UUID().uuidString.prefix(8))
        let pool = HolySSHPanePool(directory: directory) { _, _, _ in [:] }
        defer { pool.drain() }
        var spec = Self.spec(createIfMissing: true, ssh: true)
        let pending = try #require(HolyTmuxCommandBuilder.command(for: spec, panePool: pool))
        #expect(pending.contains("identity must be prepared"))
        #expect(!pending.contains("new-session"))
        spec.tmux?.createIfMissing = false
        spec.tmux?.observedIdentity = .init(socket: "mn-8905ec", serverEpoch: String(repeating: "a", count: 64),
                                          sessionID: "$42", created: "10")
        let attached = try #require(HolyTmuxCommandBuilder.command(for: spec, panePool: pool))
        #expect(!attached.hasPrefix("exec "))
        #expect(attached.contains("Pane-only OpenSSH owner"))
        #expect(!attached.contains("new-session"))
        #expect(!attached.contains("@holy_agent_state_owner_v1"))
        #expect(!attached.contains("journal_main()"))
        spec.tmux?.pendingCreateID = UUID()
        #expect(try #require(HolyTmuxCommandBuilder.command(for: spec, panePool: pool)).contains("identity must be prepared"))
    }

    @Test func detachedCreateEmitsOnlyExactTargets() throws {
        let command = try #require(HolyTmuxCommandBuilder.detachedCreateCommand(
            for: Self.spec(createIfMissing: true, ssh: false)
        ))
        let script = try #require(command.arguments.last)
        let commands = Self.allCommands(in: script)
        let targets = Self.targets(in: commands)
        #expect(targets.contains { $0 == ("has-session", Self.sessionTarget) })
        #expect(!targets.contains { $0.target == Self.sessionName }, "\(targets)")
        #expect(!targets.contains { $0.subcommand == "attach" })
        for (_, target) in targets where target.contains(Self.sessionName) {
            #expect([Self.sessionTarget, Self.paneTarget].contains(target), "\(target)")
        }
        #expect(Self.mirrorTargets(in: commands) == [Self.paneTarget])
    }

    /// Every script a shell would read, through every quoted layer.
    private static func allScripts(in script: String) -> [String] {
        [script] + HolyShellLexer(script).nestedScripts.flatMap(allScripts(in:))
    }

    /// A journal failure (a held writer lock during the 96-row Restore All of
    /// 2026-10-15) must never abort the launch or the pane that carries it:
    /// the mirror is best effort in the launch script and in the bootstrap.
    @Test(arguments: [true, false])
    func journalFailureNeverAbortsTheLaunchOrItsPane(detached: Bool) throws {
        let spec = Self.spec(createIfMissing: true, ssh: false)
        let script: String = if detached {
            try #require(HolyTmuxCommandBuilder.detachedCreateCommand(for: spec)?.arguments.last)
        } else {
            try #require(HolyTmuxCommandBuilder.command(for: spec))
        }
        let busy = HolyHostStateMirror.quote(HolyHostStateMirror.busyTimeoutSecondsArgument)
        let scripts = Self.allScripts(in: script) + Self.allScripts(in: HolyTmuxCommandBuilder.paneBootstrapCommand(for: spec))
        // Every argv element is quoted by the builder: `'python3' '-c' …`.
        let mirrorLines = scripts.flatMap { $0.components(separatedBy: "'python3' '-c'").dropFirst() }
        #expect(mirrorLines.count >= 2, "launch script and bootstrap each carry one mirror")
        for line in mirrorLines {
            let tail = line.components(separatedBy: busy).last ?? ""
            let verdict = tail.components(separatedBy: "||").dropFirst().first?
                .trimmingCharacters(in: .whitespaces).prefix(4)
            #expect(verdict == "true", "mirror must be best effort, got: \(tail.prefix(60))")
        }
    }

    @Test func exactTargetFormsMatchTheModelLabelWriter() throws {
        #expect(HolyTmuxCommandBuilder.exactSessionTarget("lane") == "=lane")
        #expect(HolyTmuxCommandBuilder.exactSessionPaneTarget("lane") == "=lane:")
        let spec = Self.spec(createIfMissing: true, ssh: false)
        let label = try #require(HolyTmuxModelLabelUpdateCommand.command(for: spec, label: "opus"))
        let script = try #require(label.arguments.last)
        let targets = Self.targets(in: Self.allCommands(in: script))
        #expect(!targets.isEmpty)
        #expect(targets.allSatisfy { $0.target == Self.paneTarget }, "\(targets)")
    }

    @Test func managedServerJobIsAnOnDemandInteractiveLaunchdJob() throws {
        let config = "/tmp/Holy Ghostty/managed-tmux.conf"
        let data = try HolyManagedTmuxServer.propertyList(configPath: config)
        #expect(String(bytes: data, encoding: .utf8)?.hasPrefix("<?xml") == true)
        let job = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(job["Label"] as? String == "org.holyghostty.tmux")
        #expect(job["RunAtLoad"] as? Bool == false)
        #expect(job["KeepAlive"] as? Bool == false)
        #expect(job["ProcessType"] as? String == "Interactive")
        #expect(job["SoftResourceLimits"] as? [String: Int] == ["NumberOfFiles": 65_536])
        #expect(job["ProgramArguments"] as? [String] == [
            "/bin/zsh", "-lc",
            "unset TMUX TMUX_PANE TMUX_TMPDIR; ulimit -n 65536 2>/dev/null || ulimit -n 10240 2>/dev/null || true; exec tmux -L holy -f \"$1\" -D",
            "holy-tmux-server", config,
        ])
    }

    /// The probe guards the whole launchd block, so an answering server is
    /// never bootstrapped, kicked or replaced.
    @Test func managedCreateProbesTheServerBeforeLaunchd() throws {
        let script = try #require(HolyTmuxCommandBuilder.detachedCreateCommand(
            for: Self.spec(socketName: "holy", createIfMissing: true, ssh: false), isTesting: false
        )?.arguments.last)
        var rest = script[...]
        for step in [
            "'has-session' '-t' '=lane' 2>/dev/null || { ",
            "'display-message' '-p' '#{pid}' >/dev/null 2>&1 || { ",
            "launchctl bootout \"$holy_domain/org.holyghostty.tmux\" >/dev/null 2>&1 || true; ",
            "launchctl bootstrap \"$holy_domain\" ",
            "org.holyghostty.tmux.plist'",
            "launchctl kickstart \"$holy_domain/org.holyghostty.tmux\"",
            "'display-message' '-p' '#{pid}' >/dev/null 2>&1 && break",
            "ulimit -n 65536 2>/dev/null || ulimit -n 10240 2>/dev/null || true; ",
            "\"new-session\" \"-d\" \"-s\" \"lane\"",
            "'set-option' '-s' 'exit-empty' 'on'",
        ] {
            let match = try #require(rest.range(of: step), "missing or out of order: \(step)")
            rest = rest[match.upperBound...]
        }
        #expect(!script.contains("kickstart -k"))
    }

    @Test(arguments: [true, false])
    func launchdReloadRunsOnlyAfterFailedProbe(serverIsRunning: Bool) throws {
        let command = HolyManagedTmuxServer.ensureServerRunningCommand(
            tmuxPrefix: ["fixture_probe"], plistPath: "/fixture/current.plist"
        )
        let script = """
        typeset -a events=()
        server_running=\(serverIsRunning ? 1 : 0)
        fixture_probe() { [[ $server_running == 1 ]]; }
        launchctl() {
            events+=("$*")
            if [[ $1 == kickstart ]]; then server_running=1; fi
            return 0
        }
        \(command)
        print -l -- "${events[@]}"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", script]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let text = try #require(String(bytes: data, encoding: .utf8))
        let events = text.split(separator: "\n").map(String.init)
        if serverIsRunning {
            #expect(events.isEmpty)
        } else {
            let domain = "gui/\(getuid())"
            #expect(events == [
                "bootout \(domain)/org.holyghostty.tmux",
                "bootstrap \(domain) /fixture/current.plist",
                "kickstart \(domain)/org.holyghostty.tmux",
            ])
        }
    }

    @Test(arguments: [("holy", true), ("mn-8905ec", false), ("mn-8905ec", true)])
    func launchdIsUntouchedByTestsAndOtherSockets(socketName: String, isTesting: Bool) throws {
        let script = try #require(HolyTmuxCommandBuilder.detachedCreateCommand(
            for: Self.spec(socketName: socketName, createIfMissing: true, ssh: false), isTesting: isTesting
        )?.arguments.last)
        let guardRange = try #require(script.range(of: "ulimit -n 65536 2>/dev/null || ulimit -n 10240 2>/dev/null || true; "))
        let createRange = try #require(script.range(of: "\"new-session\""))
        #expect(guardRange.upperBound <= createRange.lowerBound)
        #expect(!script.contains("launchctl"))
        #expect(!script.contains("exit-empty"))
    }

    /// Live receipt on a throwaway socket (never `holy`): with only `lane-2`
    /// alive, the bare form hits it and the built has-session misses; the
    /// built create script then makes `lane` itself and stamps only `lane`.
    @Test(.enabled(if: holyTmuxAvailableForExactTargetTests))
    func builtHasSessionMissesAPrefixSiblingOnALiveServer() throws {
        let socket = "mn-8905ec-" + UUID().uuidString.lowercased()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mn-8905ec-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "TMUX")
        environment.removeValue(forKey: "TMUX_PANE")
        environment.removeValue(forKey: "TMUX_TMPDIR")
        environment["HOLY_HOST_STATE_DATABASE"] = root.appendingPathComponent("host.sqlite3").path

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
            guard let decoded = String(data: data, encoding: .utf8) else { return (-1, "Invalid fixture UTF-8") }
            let output = decoded.trimmingCharacters(in: .newlines)
            return (process.terminationStatus, output)
        }
        func quoted(_ words: [String]) -> String {
            words.map { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }.joined(separator: " ")
        }
        func tmux(_ arguments: [String]) -> (status: Int32, output: String) {
            run("/bin/zsh", ["-lc", quoted(["tmux", "-L", socket] + arguments)])
        }

        // `cat` blocks on the pane's tty, so the sibling lives until kill-server.
        let sibling = tmux(["-f", "/dev/null", "new-session", "-d", "-s", "lane-2", "cat"])
        defer {
            _ = tmux(["kill-server"])
            try? FileManager.default.removeItem(at: root)
        }
        try #require(sibling.status == 0, "\(sibling.output)")

        var spec = Self.spec(socketName: socket, createIfMissing: true, ssh: false)
        spec.command = nil
        spec.runtime = .shell
        spec.workingDirectory = root.path
        #expect(HolyTmuxCommandBuilder.paneBootstrapCommand(for: spec).utf8.count > 18_500,
                "fixture must include the real bundled journal above tmux's argv ceiling")
        let create = try #require(HolyTmuxCommandBuilder.detachedCreateCommand(for: spec))
        let script = try #require(create.arguments.last)
        // The lexer keeps shell keywords (`if`) in argv; run from tmux on.
        let hasSessionCommand = try #require(Self.allCommands(in: script).first {
            Self.isTmux($0) && $0.contains("has-session")
        })
        let hasSession = Array(hasSessionCommand.drop { $0 != "tmux" })
        let support = try #require(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let configPath = support.appendingPathComponent("Holy Ghostty/managed-tmux.conf").path
        #expect(hasSession == ["tmux", "-L", socket, "-f", configPath, "has-session", "-t", Self.sessionTarget])

        // Control: the fixture reproduces the hazard the fix removes.
        #expect(tmux(["has-session", "-t", Self.sessionName]).status == 0,
                "bare has-session must hit lane-2 by prefix, or this fixture proves nothing")
        let builtProbe = run("/bin/zsh", ["-lc", quoted(hasSession)])
        #expect(builtProbe.status != 0, "the built has-session matched lane-2: \(builtProbe.output)")

        let created = run(create.executablePath, create.arguments)
        #expect(created.status == 0, "\(created.output)")
        #expect(!created.output.contains("command too long"))
        #expect(tmux(["has-session", "-t", Self.sessionTarget]).status == 0, "lane was never created")
        let sessions = tmux(["list-sessions", "-F", "#{session_name}"]).output
            .split(separator: "\n").map(String.init).sorted()
        #expect(sessions == ["lane", "lane-2"])

        func option(_ name: String, on session: String) -> String {
            tmux(["display-message", "-p", "-t", "=\(session):", "#{\(name)}"]).output
        }
        #expect(option("@holy_session_name", on: "lane") == Self.sessionName)
        #expect(option("@holy_session_name", on: "lane-2").isEmpty, "metadata leaked onto lane-2")
        #expect(option(HolyAgentStateTransport.tmuxOwnershipOption, on: "lane")
                == HolyAgentStateTransport.tmuxOwnershipValue)
        #expect(option(HolyAgentStateTransport.tmuxOwnershipOption, on: "lane-2").isEmpty,
                "ownership leaked onto lane-2")
    }
}
