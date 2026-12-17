import Foundation

/// Launch admission belongs to the host and runs again in the final pane.
/// Attach never calls this helper. Restore passes only a recorded native UUID.
enum HolyAntigravityLaunch {
    static func paneCommand(command: String, directory: String?) -> String {
        guard let helper = Bundle.main.url(forResource: "holy_host_antigravity", withExtension: "py"),
              let directory, directory.hasPrefix("/") else {
            return "printf '%s\\n' 'Antigravity not started: launch helper or project directory missing.' >&2; false"
        }
        return ["python3", helper.path, "launch", "--command", command, "--directory", directory]
            .map(HolyHarnessLaunchDraft.shellArgument).joined(separator: " ")
    }

    static func requireReady(
        command: String,
        directory: String,
        remoteHost: String?,
        environment: [String: String] = [:],
        socketName: String? = HolySessionTmuxSpec.defaultSocketName
    ) async throws {
        let trimmedSocket = socketName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSocket = trimmedSocket.flatMap { $0.isEmpty ? nil : $0 } ?? HolySessionTmuxSpec.defaultSocketName
        let invocation: HolyMannaProcessInvocation
        if let remoteHost {
            invocation = .init(executablePath: "", arguments: [], currentDirectoryPath: nil, environment: [:], stdin: nil,
                displayCommand: "Antigravity readiness on \(remoteHost)", remoteHost: remoteHost,
                remoteOperation: .init(kind: .workerPreflight,
                    arguments: ["runtime": "antigravity", "command": command, "directory": directory, "socket": resolvedSocket],
                    budgetMilliseconds: 60_000, body: try JSONEncoder().encode(environment)))
        } else {
            guard let helper = Bundle.main.url(forResource: "holy_host_antigravity", withExtension: "py") else {
                throw HolyMannaAskError.unavailable("Antigravity launch helper is missing from this app.")
            }
            invocation = .init(executablePath: "/usr/bin/env",
                arguments: ["python3", helper.path, "check", "--command", command, "--directory", directory],
                currentDirectoryPath: directory,
                environment: ProcessInfo.processInfo.environment.merging(environment) { _, override in override }, stdin: nil,
                displayCommand: "Antigravity readiness")
        }
        let output = try await HolyMannaProcessRunner.run(invocation, 60)
        struct Readiness: Decodable { let ready: Bool; let detail: String? }
        let ready = try? JSONDecoder().decode(Readiness.self, from: Data(output.stdout.utf8))
        guard output.exitCode == 0, ready?.ready == true else {
            throw HolyMannaAskError.unavailable(ready?.detail ?? "Antigravity readiness failed on the execution host. Check hooks, authentication, MCP configuration and native CLI support.")
        }
    }
}
