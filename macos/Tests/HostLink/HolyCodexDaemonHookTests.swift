import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

/// Executes the generated producer against private tmux and recorded-shape
/// native processes. No desktop app, installed Codex, or model request runs.
struct HolyCodexDaemonHookTests {
    @Test func daemonBirthPaneDoesNotOwnEitherClientsLifecycle() throws {
        let fixture = try CodexDaemonFixture()
        defer { fixture.stop() }
        try fixture.prompt("thread-a", pane: "a")
        let firstOwner = try fixture.option("a", "@holy_hook_owner_v1")
        #expect(firstOwner.contains("|codex|"))
        let clientPID = try fixture.tmux(["display-message", "-p", "-t", "a", "#{pane_pid}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(firstOwner.components(separatedBy: "|")[5] == clientPID)
        #expect(try fixture.option("a", "@holy_agent_state_v1").contains("|codex|working|"))
        #expect(try fixture.option("a", "@holy_agent_last_used_v1").contains("|thread-a|user-prompt"))
        #expect(try fixture.option("b", "@holy_agent_state_v1").isEmpty)

        try fixture.prompt("thread-b", pane: "b")
        let secondState = try fixture.option("b", "@holy_agent_state_v1")
        let completion = #"{"type":"agent-turn-complete","thread-id":"thread-a","turn-id":"turn-a","input-messages":["PRIVATE"],"last-assistant-message":"PRIVATE"}"#
        try fixture.daemon([fixture.adapter.path, completion])
        #expect(try fixture.option("a", "@holy_agent_state_v1").contains("|codex|finished|"))
        #expect(try fixture.option("a", "@holy_agent_last_finished_v1").contains("|thread-a:turn-a|turn-finished"))
        #expect(try fixture.option("b", "@holy_agent_state_v1") == secondState)
        #expect(try fixture.option("a", "@holy_hook_owner_v1") == firstOwner)
        #expect(try fixture.option("b", "@holy_hook_owner_v1").hasSuffix("|thread-b"))
        #expect(try Data(contentsOf: fixture.database).range(of: Data("PRIVATE".utf8)) == nil)

        let finished = try fixture.option("a", "@holy_agent_state_v1")
        let identity = try fixture.option("a", "@holy_harness_identity_v1")
        _ = try fixture.tmux(["set-option", "-p", "-t", "b", "@holy_harness_identity_v1", identity])
        let observerOutput = try fixture.daemon([fixture.adapter.path, completion], expected: 0)
        #expect(observerOutput.isEmpty)
        #expect(try fixture.diagnosticsLog().contains("REFUSED|"))
        #expect(try fixture.option("a", "@holy_agent_state_v1") == finished)
        #expect(try fixture.option("b", "@holy_agent_state_v1") == secondState)

        _ = try fixture.daemon([fixture.adapter.path, completion], expected: 1, strict: true)
        #expect(try fixture.option("a", "@holy_agent_state_v1") == finished)
        #expect(try fixture.option("b", "@holy_agent_state_v1") == secondState)
    }

    @Test func twoForegroundClientsAtOneDirectoryRefuseUnboundCallbacks() throws {
        let fixture = try CodexDaemonFixture(sharedDirectory: true)
        defer { fixture.stop() }
        let observerFirst = try fixture.prompt("ambiguous-thread", pane: "a", expected: 0)
        #expect(observerFirst.isEmpty)
        #expect(try fixture.diagnosticsLog().contains("more than one foreground client"))

        let first = try fixture.prompt("ambiguous-thread", pane: "a", expected: 1, strict: true)
        let repeated = try fixture.prompt("ambiguous-thread", pane: "a", expected: 1, strict: true)
        #expect(first.contains("more than one foreground client"))
        #expect(repeated.isEmpty)
        for pane in ["a", "b"] {
            #expect(try fixture.option(pane, "@holy_agent_state_v1").isEmpty)
            #expect(try fixture.option(pane, "@holy_hook_owner_v1").isEmpty)
        }
    }

    @Test func inProcessCodexStillPublishesThroughItsOwnTerminalAncestry() throws {
        let fixture = try CodexDaemonFixture()
        defer { fixture.stop() }
        try fixture.directPrompt()
        #expect(try fixture.option("direct", "@holy_agent_state_v1").contains("|codex|working|"))
        #expect(try fixture.option("direct", "@holy_agent_last_used_v1").contains("|direct-thread|user-prompt"))
        #expect(try fixture.option("a", "@holy_agent_state_v1").isEmpty)
    }
}

private final class CodexDaemonFixture {
    let root: URL
    let helper: URL
    let adapter: URL
    let native: URL
    let database: URL
    let socket = "holy-codex-daemon-test-" + UUID().uuidString
    let tmuxPath = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/tmux")
        ? "/opt/homebrew/bin/tmux" : "/usr/local/bin/tmux"
    var environment: [String: String]
    var directories: [String: URL] = [:]

    init(sharedDirectory: Bool = false) throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        root = repo.appendingPathComponent(".dev/mn-0a8206/daemon-" + UUID().uuidString)
        helper = root.appendingPathComponent("producer.sh")
        adapter = root.appendingPathComponent("notify.py")
        native = root.appendingPathComponent("codex")
        database = root.appendingPathComponent("host.sqlite3")
        environment = ProcessInfo.processInfo.environment
        for key in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR", "CODEX_HOME", "CLAUDE_CONFIG_DIR"] {
            environment.removeValue(forKey: key)
        }
        for key in ["HOME", "CFFIXED_USER_HOME", "ZDOTDIR", "AGENT_DO_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"] {
            environment[key] = root.path
        }
        environment["HOLY_HOST_STATE_DATABASE"] = database.path
        environment["HOLY_AGENT_STATE_TTY"] = root.appendingPathComponent("no-tty").path
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try HolyAgentStateBridge.helperScript.write(to: helper, atomically: true, encoding: .utf8)
        try HolyAgentStateBridge.codexNotifyAdapter(helperURL: helper).write(to: adapter, atomically: true, encoding: .utf8)
        for file in [helper, adapter] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let source = root.appendingPathComponent("native.c")
        try """
        #include <unistd.h>
        #include <sys/wait.h>
        #include <string.h>
        int main(int argc, char **argv) {
            if (argc == 2 && strcmp(argv[1], "client") == 0) { for (;;) pause(); }
            if (argc < 3) return 64;
            if (strcmp(argv[1], "app-server") == 0) setsid();
            else if (strcmp(argv[1], "direct") != 0) return 64;
            pid_t child = fork();
            if (child < 0) return 70;
            if (child == 0) { execv(argv[2], argv + 2); _exit(71); }
            int status; if (waitpid(child, &status, 0) < 0) return 72;
            return WIFEXITED(status) ? WEXITSTATUS(status) : 73;
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        _ = try run("/usr/bin/clang", [source.path, "-o", native.path])
        do {
            _ = try tmux(["-f", "/dev/null", "new-session", "-d", "-s", "birth", "/bin/sleep 300"])
            let birth = try tmux(["display-message", "-p", "-t", "birth", "#{pane_id}"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let address = try tmux(["display-message", "-p", "-t", "birth", "#{socket_path},#{pid},0"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for name in ["a", "b"] {
                let directory = root.appendingPathComponent(sharedDirectory ? "shared" : name)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                directories[name] = directory
                _ = try tmux(["new-session", "-d", "-s", name, "-c", directory.path,
                              "exec " + HolyHostStateMirror.quote(native.path) + " client"])
                _ = try tmux(["set-option", "-p", "-t", name, "@holy_agent_state_owner_v1", "holy"])
                _ = try tmux(["set-option", "-p", "-t", name, "@holy_runtime", "shell"])
            }
            _ = try tmux(["kill-session", "-t", "birth"])
            environment["TMUX"] = address
            environment["TMUX_PANE"] = birth
        } catch {
            stop()
            throw error
        }
    }

    @discardableResult
    func prompt(_ conversation: String, pane: String, expected: Int32 = 0, strict: Bool = false) throws -> String {
        let payload = try JSONSerialization.data(withJSONObject: ["session_id": conversation,
            "hook_event_name": "UserPromptSubmit", "cwd": try #require(directories[pane]).path])
        return try daemon([helper.path, "codex", "working", "user-prompt", "--native"], input: payload, expected: expected, strict: strict)
    }

    @discardableResult
    func daemon(_ arguments: [String], input: Data = Data(), expected: Int32 = 0, strict: Bool = false) throws -> String {
        try run(native.path, ["app-server"] + arguments, input: input, expected: expected,
                extraEnvironment: strict ? ["HOLY_HOOK_STRICT_EXIT": "1"] : [:])
    }

    func diagnosticsLog() throws -> String {
        let candidates = [
            root.appendingPathComponent("Library/Application Support/Holy Ghostty/hook-diagnostics.log"),
            root.appendingPathComponent(".local/share/holy-ghostty/hook-diagnostics.log"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        return ""
    }

    func option(_ pane: String, _ key: String) throws -> String {
        try tmux(["show-options", "-pqv", "-t", pane, key]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func tmux(_ arguments: [String]) throws -> String {
        try run(tmuxPath, ["-L", socket] + arguments)
    }

    func directPrompt() throws {
        let ready = root.appendingPathComponent("direct-ready")
        let finished = root.appendingPathComponent("direct-finished")
        let quote = HolyHostStateMirror.quote
        let command = "while [ ! -f " + quote(ready.path) + " ]; do sleep 0.02; done; "
            + quote(native.path) + " direct " + quote(helper.path) + " codex working user-prompt direct-thread; "
            + "echo $? > " + quote(finished.path) + "; exec /bin/sleep 300"
        _ = try tmux(["new-session", "-d", "-s", "direct", "-c", root.path, command])
        _ = try tmux(["set-option", "-p", "-t", "direct", "@holy_agent_state_owner_v1", "holy"])
        _ = try tmux(["set-option", "-p", "-t", "direct", "@holy_runtime", "shell"])
        try Data().write(to: ready)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: finished.path), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(try String(contentsOf: finished, encoding: .utf8) == "0\n")
    }

    private func run(_ executable: String, _ arguments: [String], input: Data = Data(), expected: Int32 = 0,
                     extraEnvironment: [String: String] = [:]) throws -> String {
        let outputURL = root.appendingPathComponent("output-" + UUID().uuidString)
        let inputURL = root.appendingPathComponent("input-" + UUID().uuidString)
        try Data().write(to: outputURL)
        try input.write(to: inputURL)
        let output = try FileHandle(forWritingTo: outputURL)
        let stdin = try FileHandle(forReadingFrom: inputURL)
        defer { try? output.close(); try? stdin.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var mergedEnvironment = environment
        for (key, value) in extraEnvironment {
            mergedEnvironment[key] = value
        }
        process.environment = mergedEnvironment
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let text = try String(contentsOf: outputURL, encoding: .utf8)
        try #require(process.terminationStatus == expected, Comment(rawValue: text))
        return text
    }

    func stop() {
        _ = try? tmux(["kill-server"])
        // tmux leaves the socket file behind. The environment has no TMUX_TMPDIR.
        try? FileManager.default.removeItem(atPath: "/tmp/tmux-\(getuid())/\(socket)")
    }
}
