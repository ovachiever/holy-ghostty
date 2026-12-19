import Foundation
import Testing
@testable import Ghostty

// The one non-negotiable of crash restore: Claude resumes with exact
// `--resume <id>`, Codex with exact `resume <id>`, OpenCode with exact
// `--standalone --session <id>` — as argument arrays. Never `--last`, never `--continue`,
// never a picker, never an id smuggled through shell interpolation.
struct HolyRestoreCommandBuilderTests {
    private let claudeID = "ae3d63af-e0b6-40b2-8dfa-cbc64d2e456c"

    @Test(arguments: [HolySessionRuntime.claude, .codex, .opencode, .antigravity, .shoggoth, .droid, .cursor, .amp])
    func siblingKeepsExecutionContextWithoutInheritingArchiveIdentity(runtime: HolySessionRuntime) throws {
        var primary = HolySessionLaunchSpec.interactiveTmuxShell(title: "Human title")
        primary.runtime = runtime
        primary.note = "Human note"
        primary.isFocused = true
        primary.isLead = true
        primary.initialInput = "Do not replay"
        primary.rosterOrder = 3
        primary.tmux = .init(socketName: "custom", sessionName: "original", createIfMissing: false)
        primary.environment = ["PROJECT_SETTING": "value"]
        let sibling = try #require(HolyRestoreCommandBuilder.siblingLaunchSpec(
            primary: primary, providerSessionID: claudeID, workingDirectory: "/project",
            executablePath: "/tools/provider"
        ))
        #expect(sibling.runtime == runtime && sibling.transport == primary.transport)
        #expect(sibling.command == HolyRestoreCommandBuilder.renderedResumeCommand(
            runtime: runtime, providerSessionID: claudeID, executablePath: "/tools/provider"))
        #expect(sibling.workingDirectory == "/project")
        #expect(sibling.environment == primary.environment)
        #expect(sibling.providerSessionID == claudeID)
        #expect(sibling.tmux?.socketName == "custom" && sibling.tmux?.sessionName == nil)
        #expect(sibling.tmux?.createIfMissing == true)
        #expect(sibling.title != primary.title)
        #expect(sibling.note == nil && sibling.isFocused == nil && sibling.isLead == nil)
        #expect(sibling.rosterOrder == nil && sibling.initialInput == nil)
        #expect(sibling.restoreAttempt == nil && sibling.recoveryIdentity == nil)
    }

    @Test func shoggothRestoresOnlyTheExactConversationWithPinnedExecutable() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .shoggoth, providerSessionID: claudeID)
                == ["holy-shoggoth", "--session", claudeID])
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .shoggoth, providerSessionID: claudeID,
            executablePath: "/app/holy-shoggoth.py") == ["/app/holy-shoggoth.py", "--session", claudeID])
    }


    @Test func newRuntimesKeepExactNativeIDsAndQuotedExecutables() throws {
        let id = "T-11111111-1111-4111-8111-111111111111"
        for (runtime, executable, prefix) in [
            (HolySessionRuntime.droid, "droid", ["--resume"]),
            (.cursor, "cursor-agent", ["--resume"]),
            (.amp, "amp", ["--no-ide", "threads", "continue"]),
        ] {
            #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: runtime, providerSessionID: id) == [executable] + prefix + [id])
            let path = "/fixture/Tools with 'quotes'/" + executable
            let rendered = try #require(HolyRestoreCommandBuilder.renderedResumeCommand(
                runtime: runtime, providerSessionID: id, executablePath: path))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "printf '%s\\n' \(rendered)"]
            let stdout = Pipe()
            process.standardOutput = stdout
            try process.run()
            process.waitUntilExit()
            let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(output == ([path] + prefix + [id]).joined(separator: "\n") + "\n")
            #expect(process.terminationStatus == 0)
            #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: runtime, providerSessionID: "bad;id") == nil)
        }
    }

    // MARK: - Per-runtime argument arrays

    @Test func claudeResumesWithExactResumeFlag() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .claude,
            providerSessionID: claudeID
        ) == ["claude", "--resume", claudeID])
    }

    @Test func codexResumesWithExactResumeSubcommand() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .codex,
            providerSessionID: "0198c5c1-a2b3"
        ) == ["codex", "--config", "check_for_update_on_startup=false", "--no-daemon", "resume", "0198c5c1-a2b3"])
    }

    @Test func codexUnattendedLaunchesSuppressTheStartupUpdatePrompt() throws {
        // Receipt 2026-09-26: every crash-restored Codex pane sat on
        // "Update available · 0.156.1 → 0.157.0 … enter continue · esc skip".
        // Codex 0.157.1 `codex -c check_for_update_on_startup=false doctor`
        // reports "startup update check false"; the override is a global
        // option and must precede the subcommand.
        let arguments = try #require(HolyRestoreCommandBuilder.resumeArguments(runtime: .codex, providerSessionID: "0198c5c1-a2b3"))
        #expect(HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides == ["--config", "check_for_update_on_startup=false", "--no-daemon"])
        #expect(Array(arguments[1...3]) == HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides)
        #expect(arguments.firstIndex(of: "resume")! > arguments.firstIndex(of: "--config")!)
        // Receipt 2026-10-07: a resume attached to the shared daemon sat on
        // "Background server has incompatible feature settings" (Cancel
        // preselected), and daemon-side hooks reported to the spawning pane.
        // `--no-daemon` is a global option too and must precede `resume`.
        #expect(arguments.firstIndex(of: "resume")! > arguments.firstIndex(of: "--no-daemon")!)
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .claude, providerSessionID: "0198c5c1-a2b3")?.contains("--no-daemon") == false)
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .claude, providerSessionID: "0198c5c1-a2b3")?.contains("--config") == false)
    }

    @Test func opencodeResumesExactSessionInThePanesOwnProcess() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .opencode,
            providerSessionID: "ses_4f2"
        ) == ["opencode", "--standalone", "--session", "ses_4f2"])
    }

    @Test func shellRuntimeHasNoResumeCommand() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .shell,
            providerSessionID: claudeID
        ) == nil)
    }

    @Test func forbiddenFlagsNeverAppear() {
        for runtime in HolySessionRuntime.allCases {
            let arguments = HolyRestoreCommandBuilder.resumeArguments(
                runtime: runtime,
                providerSessionID: claudeID
            ) ?? []
            #expect(!arguments.contains("--continue"))
            #expect(!arguments.contains("--last"))
            #expect(!arguments.contains("-c"))
        }
    }

    // MARK: - Provider id validation (defense in depth on top of quoting)

    @Test func providerIDsWithSafeCharactersAreAccepted() {
        for id in [claudeID, "0198c5c1", "ses_4f2-abc.DEF"] {
            #expect(HolyRestoreCommandBuilder.isSafeProviderSessionID(id))
        }
    }

    @Test func providerIDsWithShellMetacharactersAreRejected() {
        for id in [
            "",
            " ",
            "id; rm -rf ~",
            "id$(whoami)",
            "id'quote",
            "id\"quote",
            "id id",
            "id\nnewline",
            "id`tick`",
            String(repeating: "a", count: 300),
        ] {
            #expect(!HolyRestoreCommandBuilder.isSafeProviderSessionID(id))
        }
    }

    @Test func unsafeProviderIDProducesNoResumeArguments() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .claude,
            providerSessionID: "bad; rm -rf ~"
        ) == nil)
    }

    // MARK: - Absolute executable paths (login-shell PATH blindness)

    @Test func executablePathOverrideReplacesArgvZeroForEveryProviderRuntime() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .codex,
            providerSessionID: "0198c5c1-a2b3",
            executablePath: "/Users/u/.nvm/versions/node/v22.16.0/bin/codex"
        ) == ["/Users/u/.nvm/versions/node/v22.16.0/bin/codex", "--config", "check_for_update_on_startup=false", "--no-daemon", "resume", "0198c5c1-a2b3"])
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .opencode,
            providerSessionID: "ses_4f2",
            executablePath: "/Users/u/.opencode/bin/opencode"
        ) == ["/Users/u/.opencode/bin/opencode", "--standalone", "--session", "ses_4f2"])
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .claude,
            providerSessionID: claudeID,
            executablePath: "/opt/homebrew/bin/claude"
        ) == ["/opt/homebrew/bin/claude", "--resume", claudeID])
    }

    @Test func renderedCommandQuotesAnExecutablePathWithSpacesAsOneToken() throws {
        let rendered = try #require(HolyRestoreCommandBuilder.renderedResumeCommand(
            runtime: .claude,
            providerSessionID: claudeID,
            executablePath: "/Users/u/My Tools/claude"
        ))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", "printf '%s\\n' \(rendered)"]
        let stdout = Pipe()
        process.standardOutput = stdout
        try process.run()
        process.waitUntilExit()
        let output = String(
            bytes: stdout.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        #expect(output == "/Users/u/My Tools/claude\n--resume\n\(claudeID)\n")
    }

    @Test func unsafeProviderIDStillRefusesWithAnExecutablePath() {
        #expect(HolyRestoreCommandBuilder.resumeArguments(
            runtime: .codex,
            providerSessionID: "bad; rm -rf ~",
            executablePath: "/opt/homebrew/bin/codex"
        ) == nil)
    }

    // MARK: - Shell rendering for tmux bootstrap

    @Test func shellCommandQuotesEveryArgumentAsOneToken() {
        let rendered = HolyRestoreCommandBuilder.shellCommand(
            fromArguments: ["claude", "--resume", claudeID]
        )
        #expect(rendered == "'claude' '--resume' '\(claudeID)'")
    }

    @Test func renderedResumeCommandSurvivesShellParsingAsExactTokens() throws {
        let rendered = try #require(HolyRestoreCommandBuilder.renderedResumeCommand(
            runtime: .claude,
            providerSessionID: claudeID
        ))

        // Ground truth: hand the rendered string to a real shell and read the
        // argv it would deliver. The id must arrive as one untouched token.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", "printf '%s\\n' \(rendered)"]
        let stdout = Pipe()
        process.standardOutput = stdout
        try process.run()
        process.waitUntilExit()
        let output = String(
            bytes: stdout.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        #expect(output == "claude\n--resume\n\(claudeID)\n")
    }
}
