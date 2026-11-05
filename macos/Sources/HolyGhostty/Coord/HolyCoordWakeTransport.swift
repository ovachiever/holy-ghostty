import Foundation

/// Everything the delivery program re-checks on the host immediately before
/// it touches the runtime's inbox socket.
struct HolyCoordWakeDeliveryTarget: Equatable, Sendable {
    let sessionID: UUID
    let launchSpec: HolySessionLaunchSpec
    let pane: String
    let runtime: HolySessionRuntime
    let expectedPID: Int
    let expectedPIDStart: String
    /// The recipient's harness session id; empty when coord did not record one.
    let expectedSession: String
    let instruction: String
    let requestID: String
}

enum HolyCoordWakeDeliveryResult: Equatable, Sendable {
    /// One line reached the runtime's inbox socket. `deliveredToAgent` is the
    /// runtime's own UserPromptSubmit register advancing afterwards.
    case submitted(evidence: String, sentAtMilliseconds: Int64?, deliveredToAgent: Bool)
    /// A precondition failed on the host; nothing touched the transport.
    case notSent(reason: String)
    /// The transport was touched and no receipt settles what happened.
    case unknown(evidence: String)
}

protocol HolyCoordWakeTransport: Sendable {
    func deliver(_ target: HolyCoordWakeDeliveryTarget) async -> HolyCoordWakeDeliveryResult
    func reconcile(_ target: HolyCoordWakeDeliveryTarget, sentAtMilliseconds: Int64?) async -> HolyCoordWakeDeliveryResult
}

/// Local sessions run the bundled delivery program under Holy's login shell;
/// remote sessions run the same program through the typed `session.notify`
/// operation with Host Link's durable intent and reconciliation.
final class HolyCoordWakeHostTransport: HolyCoordWakeTransport, @unchecked Sendable {
    typealias LocalRunner = @Sendable (HolyMannaProcessInvocation, TimeInterval) async throws -> HolyMannaProcessOutput
    typealias RemoteTarget = @Sendable (HolySessionLaunchSpec) async throws -> (route: String, arguments: [String: String])
    typealias RemoteMutation = @Sendable (String, HolyHostLinkOperation, String) async throws -> HolyHostLinkOperationResult

    /// Delivery shares the lifecycle budget that already bounds verified probe,
    /// kill and detach (`HolyTmuxLifecycleService.defaultKillTimeout`).
    static var budget: TimeInterval { HolyTmuxLifecycleService.defaultKillTimeout }

    private let localRunner: LocalRunner
    private let remoteTarget: RemoteTarget
    private let remoteMutation: RemoteMutation

    init(
        localRunner: @escaping LocalRunner = { try await HolyMannaProcessRunner.run($0, $1) },
        remoteTarget: @escaping RemoteTarget = { try await HolyHostLinkOperationsAdapter.target($0) },
        remoteMutation: @escaping RemoteMutation = { try await HolyHostLinkOperationsAdapter.mutate(route: $0, operation: $1, key: $2) }
    ) {
        self.localRunner = localRunner
        self.remoteTarget = remoteTarget
        self.remoteMutation = remoteMutation
    }

    /// How long to watch the committed-prompt register after a send: one poll
    /// of the register monitor for that transport.
    static func confirmInterval(remote: Bool) -> TimeInterval {
        HolyTmuxAgentStateEndpoint(hostID: UUID(), hostLabel: "", location: remote ? .remote(sshDestination: "-") : .local, socketName: nil).pollInterval
    }

    func deliver(_ target: HolyCoordWakeDeliveryTarget) async -> HolyCoordWakeDeliveryResult {
        await perform(target, mode: "deliver", sentAtMilliseconds: nil)
    }

    func reconcile(_ target: HolyCoordWakeDeliveryTarget, sentAtMilliseconds: Int64?) async -> HolyCoordWakeDeliveryResult {
        await perform(target, mode: "reconcile", sentAtMilliseconds: sentAtMilliseconds)
    }

    static func requestFields(_ target: HolyCoordWakeDeliveryTarget, mode: String, sentAtMilliseconds: Int64?, remote: Bool) -> [String: String] {
        var fields = [
            "pane": target.pane, "runtime": target.runtime.rawValue,
            "expected_pid": String(target.expectedPID), "expected_pid_start": target.expectedPIDStart,
            "expected_session": target.expectedSession, "instruction": target.instruction,
            "request_id": target.requestID, "mode": mode,
            "confirm_ms": String(Int(confirmInterval(remote: remote) * 1000)),
        ]
        if let sentAtMilliseconds { fields["sent_at_ms"] = String(sentAtMilliseconds) }
        return fields
    }

    private func perform(_ target: HolyCoordWakeDeliveryTarget, mode: String, sentAtMilliseconds: Int64?) async -> HolyCoordWakeDeliveryResult {
        let transport = target.launchSpec.transport.normalized
        if transport.isRemote {
            do {
                let (route, arguments) = try await remoteTarget(target.launchSpec)
                var request = arguments
                request.merge(Self.requestFields(target, mode: mode, sentAtMilliseconds: sentAtMilliseconds, remote: true)) { _, new in new }
                let result = try await remoteMutation(route, .init(kind: .sessionNotify, arguments: request,
                    budgetMilliseconds: Int(Self.budget * 1000)), "host_link_notify_" + target.requestID)
                return Self.interpret(result.values)
            } catch let failure as HolyHostLinkFailure {
                if failure.stage == "precondition" || failure.stage == "admission" {
                    return .notSent(reason: failure.code)
                }
                return .unknown(evidence: "host link \(failure.stage): \(failure.code)")
            } catch {
                return .unknown(evidence: "host link: \(error)")
            }
        }
        guard let program = try? HolyHostLinkLaunch.notifySource() else {
            return .notSent(reason: "bundled_delivery_program_missing")
        }
        var fields: [String: Any] = Self.requestFields(target, mode: mode, sentAtMilliseconds: sentAtMilliseconds, remote: false)
        fields["budget_ms"] = String(Int(Self.budget * 1000))
        fields["tmux_prefix"] = ["tmux"] + (target.launchSpec.tmux?.normalized.socketName.map { ["-L", $0] } ?? [])
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let request = String(data: data, encoding: .utf8) else {
            return .notSent(reason: "invalid_notify_request")
        }
        // The login shell resolves python3 and tmux the way every other local
        // register writer does; the request is one quoted argument, never shell.
        let script = "unset TMUX TMUX_PANE TMUX_TMPDIR; exec python3 -c \(Self.quote(program)) \(Self.quote(request))"
        let invocation = HolyMannaProcessInvocation(executablePath: "/bin/zsh", arguments: ["-lc", script], currentDirectoryPath: nil,
                                                    environment: [:], stdin: nil, displayCommand: "holy notify \(target.requestID)")
        do {
            let output = try await localRunner(invocation, Self.budget)
            guard let object = try? JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any] else {
                return output.exitCode == 0
                    ? .unknown(evidence: "delivery program answered without a receipt")
                    : .notSent(reason: "delivery_program_failed:\(output.exitCode)")
            }
            let values = object.compactMapValues { $0 as? String }
            return Self.interpret(values)
        } catch {
            return .unknown(evidence: "local delivery: \(error)")
        }
    }

    /// Both runners return the program's own receipt vocabulary.
    static func interpret(_ values: [String: String]) -> HolyCoordWakeDeliveryResult {
        switch values["status"] {
        case "applied", "submitted":
            return .submitted(evidence: values["evidence"] ?? "", sentAtMilliseconds: values["sent_at_ms"].flatMap(Int64.init),
                              deliveredToAgent: values["delivered"] == "register" || values["reconciled"] == "register")
        case "not_sent", "error", "not_applied":
            return .notSent(reason: values["reason"] ?? values["status"] ?? "not_sent")
        default:
            return .unknown(evidence: values["evidence"] ?? values["reason"] ?? "no receipt")
        }
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
