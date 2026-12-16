import Darwin
import Foundation

enum HolyRemoteAgentStateBridgeState: Equatable, Sendable {
    case notInstalled
    case partial
    case installed
    case blocked(String)

    var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }
}

struct HolyRemoteAgentStateBridgeResult: Equatable, Sendable {
    let state: HolyRemoteAgentStateBridgeState
    let manualTrustHarnesses: [String]
}

enum HolyRemoteAgentStateBridgeServiceError: Error, Equatable, LocalizedError {
    case invalidDestination
    case launchFailed(String)
    case timedOut
    case commandFailed(String)
    case outputTooLarge
    case malformedResponse
    case invalidRemoteHome

    var errorDescription: String? {
        switch self {
        case .invalidDestination:
            "The SSH destination is not safe to use. Save a normal host alias or user@host value first."
        case let .launchFailed(description):
            "Could not start SSH: \(description)"
        case .timedOut:
            "The remote indicator setup timed out, so Holy could not verify a complete result. Check this host again before retrying."
        case let .commandFailed(description):
            "Remote indicator setup failed: \(description)"
        case .outputTooLarge:
            "The remote host returned too much output, so Holy stopped without trusting it."
        case .malformedResponse:
            "The remote host returned an invalid indicator-setup response."
        case .invalidRemoteHome:
            "The remote account reported an invalid home directory."
        }
    }
}

/// Consent is owned by the caller. This service performs one bounded,
/// transactional operation on one explicitly selected SSH host.
///
/// Existing harness configuration is parsed and merged by the remote process;
/// its contents never cross SSH. The only stdin payload is Holy's generated
/// adapter manifest, and stdout contains status codes only.
actor HolyRemoteAgentStateBridgeService {
    static let shared = HolyRemoteAgentStateBridgeService()

    enum Action: String, Equatable, Sendable {
        case inspect
        case install
        case remove
    }

    private static let probeTimeout: TimeInterval = 10
    private static let transactionTimeout: TimeInterval = 20
    private static let maximumResponseBytes = 64 * 1_024
    private static let maximumRequestBytes = 1 * 1_024 * 1_024

    func inspect(_ host: HolyRemoteHostRecord) async throws -> HolyRemoteAgentStateBridgeResult {
        try await perform(.inspect, on: host)
    }

    func install(on host: HolyRemoteHostRecord) async throws -> HolyRemoteAgentStateBridgeResult {
        try await perform(.install, on: host)
    }

    func remove(from host: HolyRemoteHostRecord) async throws -> HolyRemoteAgentStateBridgeResult {
        try await perform(.remove, on: host)
    }

    func install(runtime: String, on host: HolyRemoteHostRecord) async throws -> HolyRemoteAgentStateBridgeResult {
        try await perform(.install, on: host, runtime: runtime)
    }

    func remove(runtime: String, from host: HolyRemoteHostRecord) async throws -> HolyRemoteAgentStateBridgeResult {
        try await perform(.remove, on: host, runtime: runtime)
    }

    func readiness(on host: HolyRemoteHostRecord, directory: String?) async throws -> Data {
        try await performData(.inspect, on: host, readiness: true, directory: directory)
    }

    private func perform(
        _ action: Action,
        on host: HolyRemoteHostRecord,
        runtime: String? = nil
    ) async throws -> HolyRemoteAgentStateBridgeResult {
        let data = try await performData(action, on: host, runtime: runtime)
        return try Self.decodeTransactionResult(.completed(stdout: data, stderr: Data(), exitCode: 0, overflowed: false))
    }

    private func performData(
        _ action: Action,
        on host: HolyRemoteHostRecord,
        runtime: String? = nil,
        readiness: Bool = false,
        directory: String? = nil
    ) async throws -> Data {
        let destination = try Self.validatedDestination(host.normalized().sshDestination)
        let identity = try await HolyHostLinkHostsAdapter.routes.perform(route: destination, operation: .init(
            kind: .bridgeHome, arguments: [:], budgetMilliseconds: Int(Self.probeTimeout * 1000)))
        let home = try identity.require("home")
        guard Self.isValidRemoteHome(home) else { throw HolyRemoteAgentStateBridgeServiceError.invalidRemoteHome }
        let helperURL = URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".local/share/holy-ghostty", isDirectory: true)
            .appendingPathComponent("agent-state-hook.sh")
        let manifest = try HolyAgentStateBridge.remoteInstallationManifest(helperURL: helperURL, runtime: runtime)
        let request = try Self.requestData(action: action, expectedHome: home, manifest: manifest,
                                          readiness: readiness, directory: directory,
                                          readinessSocket: host.normalized().tmuxSocketName ?? "default")
        guard request.count <= Self.maximumRequestBytes else { throw HolyRemoteAgentStateBridgeServiceError.outputTooLarge }
        let kind: HolyHostLinkOperation.Kind = switch action {
        case .inspect: .bridgeProbe
        case .install: .bridgeInstall
        case .remove: .bridgeRemove
        }
        var arguments = ["expected_home": home, "uid": try identity.require("uid"), "host_boot_id": try identity.require("host_boot_id")]
        if action != .inspect { arguments["action_id"] = UUID().uuidString }
        let operation = HolyHostLinkOperation(kind: kind, arguments: arguments,
            budgetMilliseconds: Int(Self.transactionTimeout * 1000), body: request)
        let result: HolyHostLinkOperationResult
        if operation.isMutation {
            let data = try JSONSerialization.data(withJSONObject: ["route": destination, "home": home], options: [.sortedKeys])
            result = try await HolyHostLinkOperationsAdapter.mutate(route: destination, operation: operation,
                key: "host_link_bridge_" + HolyHostLinkLaunch.hash(data))
        } else {
            result = try await HolyHostLinkHostsAdapter.routes.perform(route: destination, operation: operation)
        }
        guard let code = Int32(try result.require("exit_code")) else { throw HolyRemoteAgentStateBridgeServiceError.malformedResponse }
        return try Self.completedStdout(from: .completed(stdout: Data(try result.require("stdout").utf8),
            stderr: Data(try result.require("stderr").utf8), exitCode: code, overflowed: false))
    }

    private static func decodeTransactionResult(
        _ outcome: RunOutcome
    ) throws -> HolyRemoteAgentStateBridgeResult {
        let data = try completedStdout(from: outcome)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["protocolVersion"] as? Int == 1,
              let ok = object["ok"] as? Bool,
              let stateValue = object["state"] as? String else {
            throw HolyRemoteAgentStateBridgeServiceError.malformedResponse
        }

        let manualTrust = (object["manualTrust"] as? [String] ?? []).filter {
            !$0.isEmpty && $0.utf8.count <= 48
        }
        if ok {
            switch stateValue {
            case "not-installed":
                return .init(state: .notInstalled, manualTrustHarnesses: manualTrust)
            case "partial":
                return .init(state: .partial, manualTrustHarnesses: manualTrust)
            case "installed":
                return .init(state: .installed, manualTrustHarnesses: manualTrust)
            default:
                throw HolyRemoteAgentStateBridgeServiceError.malformedResponse
            }
        }

        guard stateValue == "blocked",
              let message = object["message"] as? String,
              !message.isEmpty,
              message.utf8.count <= 1_024 else {
            throw HolyRemoteAgentStateBridgeServiceError.malformedResponse
        }
        return .init(state: .blocked(message), manualTrustHarnesses: manualTrust)
    }

    private static func completedStdout(from outcome: RunOutcome) throws -> Data {
        switch outcome {
        case let .completed(stdout, stderr, exitCode, overflowed):
            guard !overflowed else {
                throw HolyRemoteAgentStateBridgeServiceError.outputTooLarge
            }
            guard exitCode == 0 else {
                let detail = String(data: stderr, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw HolyRemoteAgentStateBridgeServiceError.commandFailed(
                    detail?.isEmpty == false ? String(detail!.prefix(1_024)) : "SSH exited \(exitCode)"
                )
            }
            return stdout
        case let .launchFailed(description):
            throw HolyRemoteAgentStateBridgeServiceError.launchFailed(description)
        case .timedOut:
            throw HolyRemoteAgentStateBridgeServiceError.timedOut
        }
    }

    static func requestData(
        action: Action,
        expectedHome: String,
        manifest: Data,
        readiness: Bool = false,
        directory: String? = nil,
        readinessSocket: String = "holy"
    ) throws -> Data {
        guard let manifestObject = try JSONSerialization.jsonObject(with: manifest) as? [String: Any] else {
            throw HolyRemoteAgentStateBridgeServiceError.malformedResponse
        }
        return try JSONSerialization.data(
            withJSONObject: [
                "action": action.rawValue,
                "expectedHome": expectedHome,
                "manifest": manifestObject,
                "readiness": readiness,
                "readinessSocket": readinessSocket,
                "directory": directory ?? expectedHome,
            ],
            options: [.sortedKeys]
        )
    }

    private static func validatedDestination(_ value: String) throws -> String {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty,
              bytes.count <= 512,
              bytes.first != 45,
              bytes.allSatisfy({ byte in
                  switch byte {
                  case 37, 43, 45, 46, 48 ... 58, 64 ... 90, 91, 93, 95, 97 ... 122:
                      true
                  default:
                      false
                  }
              }) else {
            throw HolyRemoteAgentStateBridgeServiceError.invalidDestination
        }
        return value
    }

    private static func isValidRemoteHome(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return value.hasPrefix("/")
            && !value.contains("\n")
            && !value.contains("\0")
            && bytes.count <= 2_048
    }

    #if DEBUG
    // The production remote transaction uses Host Link. This local process
    // plan exists only for isolated helper transaction regression tests.
    struct CommandPlan: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
    }

    private static var transactionProgram: String {
        get throws { try HolyHostLinkLaunch.bundledProgram("holy_host_bridge") }
    }
    #endif

}

// MARK: - Bounded process execution

private extension HolyRemoteAgentStateBridgeService {
    enum RunOutcome {
        case completed(stdout: Data, stderr: Data, exitCode: Int32, overflowed: Bool)
        case launchFailed(String)
        case timedOut
    }

    #if DEBUG
    static func run(
        plan: CommandPlan,
        stdin: Data?,
        timeout: TimeInterval,
        environment: [String: String]? = nil
    ) async -> RunOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: plan.executablePath)
        process.arguments = plan.arguments
        process.environment = environment

        let standardInput = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = standardInput
        process.standardOutput = stdout
        process.standardError = stderr

        let stdoutBuffer = HolyRemoteAgentStateBridgeOutputBuffer(limit: maximumResponseBytes)
        let stderrBuffer = HolyRemoteAgentStateBridgeOutputBuffer(limit: maximumResponseBytes)
        stdout.fileHandleForReading.readabilityHandler = { stdoutBuffer.append($0.availableData) }
        stderr.fileHandleForReading.readabilityHandler = { stderrBuffer.append($0.availableData) }

        let resumeBox = HolyRemoteAgentStateBridgeResumeBox()
        return await withCheckedContinuation { continuation in
            resumeBox.store(continuation)
            process.terminationHandler = { finished in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                stdoutBuffer.append(stdout.fileHandleForReading.readDataToEndOfFile())
                stderrBuffer.append(stderr.fileHandleForReading.readDataToEndOfFile())
                let out = stdoutBuffer.snapshot()
                let error = stderrBuffer.snapshot()
                resumeBox.resume(returning: .completed(
                    stdout: out.data,
                    stderr: error.data,
                    exitCode: finished.terminationStatus,
                    overflowed: out.overflowed || error.overflowed
                ))
            }

            do {
                try process.run()
            } catch {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                try? standardInput.fileHandleForWriting.close()
                resumeBox.resume(returning: .launchFailed(error.localizedDescription))
                return
            }

            // A future adapter manifest may exceed a pipe buffer. Feed stdin
            // off the actor so an SSH peer that never reads cannot prevent the
            // timeout task below from terminating the process.
            DispatchQueue.global(qos: .utility).async {
                if let stdin {
                    try? standardInput.fileHandleForWriting.write(contentsOf: stdin)
                }
                try? standardInput.fileHandleForWriting.close()
            }

            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, timeout) * 1_000_000_000))
                if resumeBox.resume(returning: .timedOut), process.isRunning {
                    process.terminate()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if process.isRunning {
                        _ = Darwin.kill(process.processIdentifier, SIGKILL)
                    }
                }
            }
        }
    }
    #endif
}

#if DEBUG
private final class HolyRemoteAgentStateBridgeOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()
    private var overflowed = false

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ next: Data) {
        guard !next.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let remaining = max(0, limit - data.count)
        if next.count > remaining { overflowed = true }
        if remaining > 0 { data.append(next.prefix(remaining)) }
    }

    func snapshot() -> (data: Data, overflowed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (data, overflowed)
    }
}

private final class HolyRemoteAgentStateBridgeResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HolyRemoteAgentStateBridgeService.RunOutcome, Never>?
    private var didResume = false

    func store(_ continuation: CheckedContinuation<HolyRemoteAgentStateBridgeService.RunOutcome, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    @discardableResult
    func resume(returning value: HolyRemoteAgentStateBridgeService.RunOutcome) -> Bool {
        lock.lock()
        guard !didResume, let continuation else {
            lock.unlock()
            return false
        }
        didResume = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: value)
        return true
    }
}

extension HolyRemoteAgentStateBridgeService {
    static var transactionProgramForTesting: String { get throws { try transactionProgram } }

    static func validatedDestinationForTesting(_ destination: String) throws -> String {
        try validatedDestination(destination)
    }

    static func runTransactionForTesting(
        action: Action,
        home: URL,
        failAt: Int? = nil,
        runtime: String? = nil
    ) async throws -> (result: HolyRemoteAgentStateBridgeResult, stdout: Data) {
        guard let resolvedPointer = Darwin.realpath(home.path, nil) else {
            throw HolyRemoteAgentStateBridgeServiceError.invalidRemoteHome
        }
        defer { free(resolvedPointer) }
        let resolvedHome = URL(fileURLWithPath: String(cString: resolvedPointer), isDirectory: true)
        let helperURL = resolvedHome
            .appendingPathComponent(".local/share/holy-ghostty", isDirectory: true)
            .appendingPathComponent("agent-state-hook.sh")
        let manifest = try HolyAgentStateBridge.remoteInstallationManifest(helperURL: helperURL, runtime: runtime)
        let original = try requestData(action: action, expectedHome: resolvedHome.path, manifest: manifest)
        guard var object = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
            throw HolyRemoteAgentStateBridgeServiceError.malformedResponse
        }
        object["operationID"] = UUID().uuidString
        object["payloadDigest"] = HolyHostLinkLaunch.hash(original)
        object["budgetMs"] = Int(transactionTimeout * 1000)
        let request = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = resolvedHome.path
        // Each fixture owns its configuration roots, independently of the test host.
        for key in ["CODEX_HOME", "CLAUDE_CONFIG_DIR", "XDG_CONFIG_HOME", "OPENCODE_CONFIG_DIR"] {
            environment.removeValue(forKey: key)
        }
        if let failAt {
            environment["HOLY_AGENT_STATE_TEST_FAIL_AT"] = String(failAt)
        } else {
            environment.removeValue(forKey: "HOLY_AGENT_STATE_TEST_FAIL_AT")
        }
        let plan = CommandPlan(
            executablePath: "/usr/bin/env",
            arguments: ["python3", "-c", try transactionProgram]
        )
        let outcome = await run(plan: plan, stdin: request, timeout: transactionTimeout, environment: environment)
        let stdout = try completedStdout(from: outcome)
        let result = try decodeTransactionResult(.completed(
            stdout: stdout,
            stderr: Data(),
            exitCode: 0,
            overflowed: false
        ))
        return (result, stdout)
    }
}
#endif
