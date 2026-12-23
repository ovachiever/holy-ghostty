import Foundation

/// Everything the delivery program re-checks on the host immediately before
/// it touches the runtime's inbox socket or respawns its pane. The process, session and pane come
/// from Coord's dispatch receipt, never from an earlier listing.
struct HolyCoordWakeDeliveryTarget: Equatable, Sendable {
    let sessionID: UUID
    let launchSpec: HolySessionLaunchSpec
    let pane: String
    let runtime: HolySessionRuntime
    let expectedPID: Int
    let expectedPIDStart: String
    /// The recipient's harness session id, as Coord pinned it.
    let expectedSession: String
    let instruction: String
    let requestID: String
    /// Identity of the host's send-record store read before dispatch.
    var sendStore: String?
    var allowFailedReload: Bool = false
}

/// What the transport establishes about one request. Three facts stay apart
/// from it and are never implied here: whether the runtime accepted the frame
/// (it returns no receipt), the worker's own acknowledgment, and resolution.
enum HolyCoordWakeDeliveryResult: Equatable, Sendable {
    /// The host recorded a socket write or conversation reload. This does
    /// not establish that the runtime or worker accepted the instruction.
    case submitted(evidence: String, sentAtMilliseconds: Int64?)
    /// Positive non-delivery: the host refused before the transport was touched,
    /// or its send record is sealed unsent for this request.
    case notSent(reason: String)
    /// The transport may have been touched and nothing establishes what
    /// happened. Never grounds for another send.
    case unknown(evidence: String)
}

protocol HolyCoordWakeTransport: Sendable {
    /// Identity of the send-record store on the host a route reaches (nil
    /// route: this machine), or nil when the host cannot say.
    func sendStore(route: String?) async -> String?
    func deliver(_ target: HolyCoordWakeDeliveryTarget) async -> HolyCoordWakeDeliveryResult
    /// What the host's own send record says about a request. The recipient is
    /// never consulted and need not exist any more. `sendStore` is the store
    /// identity pinned before dispatch; without it absence proves nothing.
    func receipt(requestID: String, route: String?, sendStore: String?) async -> HolyCoordWakeDeliveryResult
}

/// Local sessions run the bundled delivery program under Holy's login shell;
/// remote sessions run the same program through the typed `session.notify`
/// mutation and the `session.notifyReceipt` read.
final class HolyCoordWakeHostTransport: HolyCoordWakeTransport, @unchecked Sendable {
    typealias LocalRunner = @Sendable (HolyMannaProcessInvocation, TimeInterval) async throws -> HolyMannaProcessOutput
    typealias RemoteTarget = @Sendable (HolySessionLaunchSpec) async throws -> (route: String, arguments: [String: String])
    typealias RemoteMutation = @Sendable (String, HolyHostLinkOperation, String) async throws -> HolyHostLinkOperationResult
    typealias RemoteRead = @Sendable (String, HolyHostLinkOperation) async throws -> HolyHostLinkOperationResult

    /// Delivery shares the lifecycle budget that already bounds verified probe,
    /// kill and detach (`HolyTmuxLifecycleService.defaultKillTimeout`).
    static var budget: TimeInterval { HolyTmuxLifecycleService.defaultKillTimeout }

    private let localRunner: LocalRunner
    private let remoteTarget: RemoteTarget
    private let remoteMutation: RemoteMutation
    private let remoteRead: RemoteRead

    init(
        localRunner: @escaping LocalRunner = { try await HolyMannaProcessRunner.run($0, $1) },
        remoteTarget: @escaping RemoteTarget = { try await HolyHostLinkOperationsAdapter.target($0) },
        remoteMutation: @escaping RemoteMutation = { try await HolyHostLinkOperationsAdapter.mutate(route: $0, operation: $1, key: $2) },
        remoteRead: @escaping RemoteRead = { try await HolyHostLinkHostsAdapter.routes.perform(route: $0, operation: $1) }
    ) {
        self.localRunner = localRunner
        self.remoteTarget = remoteTarget
        self.remoteMutation = remoteMutation
        self.remoteRead = remoteRead
    }

    static func deliveryFields(_ target: HolyCoordWakeDeliveryTarget) -> [String: String] {
        var fields = [
            "pane": target.pane, "runtime": target.runtime.rawValue,
            "expected_pid": String(target.expectedPID), "expected_pid_start": target.expectedPIDStart,
            "expected_session": target.expectedSession, "instruction": target.instruction,
            "request_id": target.requestID, "mode": "deliver",
        ]
        if target.allowFailedReload { fields["allow_failed_reload"] = "1" }
        if let sendStore = target.sendStore { fields["expected_store"] = sendStore }
        return fields
    }

    static func receiptFields(requestID: String, sendStore: String?) -> [String: String] {
        var fields = ["mode": "receipt", "request_id": requestID]
        if let sendStore { fields["expected_store"] = sendStore }
        return fields
    }

    func sendStore(route: String?) async -> String? {
        let values = await read(["mode": "store"], route: route)
        guard values?["status"] == "ready", let store = values?["store"], !store.isEmpty else { return nil }
        return store
    }

    func deliver(_ target: HolyCoordWakeDeliveryTarget) async -> HolyCoordWakeDeliveryResult {
        guard HolyCoordWakeReadinessPolicy.inboxRuntimes.contains(target.runtime)
            || HolyCoordWakeReadinessPolicy.reloadRuntimes.contains(target.runtime) else {
            return .notSent(reason: "\(target.runtime.displayName) has no supported wake delivery channel")
        }
        var deliveryFields = Self.deliveryFields(target)
        if HolyCoordWakeReadinessPolicy.reloadRuntimes.contains(target.runtime) {
            guard let directory = target.launchSpec.workingDirectory, directory.hasPrefix("/"),
                  !directory.contains("\0") else {
                return .notSent(reason: "conversation reload requires an absolute working directory")
            }
            let reloadSpec = Self.reloadSpec(for: target)
            guard var reload = reloadSpec else {
                return .notSent(reason: "could not construct conversation reload command")
            }
            deliveryFields["working_directory"] = directory
            if target.launchSpec.transport.isRemote && target.runtime == .antigravity {
                guard let command = reload.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !command.contains("\0"), command.utf8.count <= 32768 else {
                    return .notSent(reason: "Antigravity reload command is invalid")
                }
                deliveryFields["antigravity_command"] = command
            } else {
                reload.transport = .init(kind: .local)
                let bootstrap = HolyTmuxCommandBuilder.paneBootstrapCommand(for: reload)
                guard !bootstrap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !bootstrap.contains("\0"), bootstrap.utf8.count <= 131072,
                      !bootstrap.contains("Antigravity not started: launch helper or project directory missing.") else {
                    return .notSent(reason: "conversation reload bootstrap unavailable")
                }
                deliveryFields["bootstrap_command"] = bootstrap
            }
        }
        let transport = target.launchSpec.transport.normalized
        if transport.isRemote {
            do {
                let (route, arguments) = try await remoteTarget(target.launchSpec)
                var request = arguments
                request.merge(deliveryFields) { _, new in new }
                let result = try await remoteMutation(route, .init(kind: .sessionNotify, arguments: request,
                    budgetMilliseconds: Int(Self.budget * 1000)), "host_link_notify_" + target.requestID)
                return Self.interpret(result.values, delivering: true)
            } catch let failure as HolyHostLinkFailure {
                // The helper answers `admission` and `precondition` before it
                // opens the socket; every other stage may follow a send.
                if failure.stage == "precondition" || failure.stage == "admission" {
                    return .notSent(reason: failure.code)
                }
                return .unknown(evidence: "host link \(failure.stage): \(failure.code)")
            } catch {
                return .unknown(evidence: "host link: \(error)")
            }
        }
        var fields: [String: Any] = deliveryFields
        fields["tmux_prefix"] = ["tmux"] + (target.launchSpec.tmux?.normalized.socketName.map { HolyTmuxSource.arguments($0) } ?? [])
        guard let invocation = Self.localInvocation(fields, label: "deliver \(target.requestID)") else {
            // Nothing was started.
            return .notSent(reason: "bundled_delivery_program_unavailable")
        }
        do {
            let output = try await localRunner(invocation, Self.budget)
            guard let values = Self.receiptValues(output.stdout) else {
                // The program may have written the frame and died before it
                // printed. An exit status alone never proves non-delivery.
                return .unknown(evidence: "the delivery program exited \(output.exitCode) without a receipt")
            }
            return Self.interpret(values, delivering: true)
        } catch {
            return .unknown(evidence: "local delivery: \(error)")
        }
    }

    /// Command composition does not admit delivery. The runtime registry stays
    /// closed until the host can verify that runtime's empty composer.
    static func reloadSpec(for target: HolyCoordWakeDeliveryTarget) -> HolySessionLaunchSpec? {
        switch target.runtime {
        case .antigravity:
            HolyFreshLeadFollowUp.antigravityReloadSpec(from: target.launchSpec,
                conversationID: target.expectedSession, prompt: target.instruction)
        case .codex:
            HolyFreshLeadFollowUp.codexReloadSpec(from: target.launchSpec,
                sessionID: target.expectedSession, prompt: target.instruction)
        case .opencode:
            HolyFreshLeadFollowUp.opencodeReloadSpec(from: target.launchSpec,
                sessionID: target.expectedSession, prompt: target.instruction)
        case .droid, .cursor:
            HolyFreshLeadFollowUp.cliReloadSpec(from: target.launchSpec, runtime: target.runtime,
                sessionID: target.expectedSession, prompt: target.instruction)
        case .claude, .shoggoth, .amp, .shell:
            nil
        }
    }

    func receipt(requestID: String, route: String?, sendStore: String?) async -> HolyCoordWakeDeliveryResult {
        guard let values = await read(Self.receiptFields(requestID: requestID, sendStore: sendStore), route: route) else {
            return .unknown(evidence: "the host's send record for \(requestID) could not be read")
        }
        return Self.interpret(values, delivering: false)
    }

    /// One read of the host's send-record store. nil when the host did not answer with a receipt.
    private func read(_ fields: [String: String], route: String?) async -> [String: String]? {
        if let route {
            return try? await remoteRead(route, .init(kind: .sessionNotifyReceipt, arguments: fields,
                                                      budgetMilliseconds: Int(Self.budget * 1000))).values
        }
        guard let invocation = Self.localInvocation(fields, label: fields["mode"] ?? "read"),
              let output = try? await localRunner(invocation, Self.budget) else { return nil }
        return Self.receiptValues(output.stdout)
    }

    /// The login shell resolves python3 and tmux the way every other local
    /// register writer does; the request is one quoted argument, never shell.
    static func localInvocation(_ fields: [String: Any], label: String) -> HolyMannaProcessInvocation? {
        var request = fields
        request["budget_ms"] = String(Int(budget * 1000))
        guard let program = try? HolyHostLinkLaunch.notifySource(),
              let data = try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let script = "unset TMUX TMUX_PANE TMUX_TMPDIR; exec python3 -c \(quote(program)) \(quote(text))"
        return .init(executablePath: "/bin/zsh", arguments: ["-lc", script], currentDirectoryPath: nil,
                     environment: [:], stdin: nil, displayCommand: "holy notify \(label)")
    }

    static func receiptValues(_ stdout: String) -> [String: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any],
              object["status"] is String else { return nil }
        return object.compactMapValues { $0 as? String }
    }

    /// The program's own receipt vocabulary. `error` is its refusal of a
    /// request before anything ran: nothing sent when delivering, and nothing
    /// learned when reading a receipt.
    static func interpret(_ values: [String: String], delivering: Bool) -> HolyCoordWakeDeliveryResult {
        switch values["status"] {
        case "applied", "submitted":
            return .submitted(evidence: values["evidence"] ?? "", sentAtMilliseconds: values["sent_at_ms"].flatMap(Int64.init))
        case "not_sent", "not_applied":
            return .notSent(reason: values["evidence"] ?? values["reason"] ?? "not sent")
        case "error" where delivering:
            return .notSent(reason: "the delivery program refused the request: \(values["reason"] ?? "invalid")")
        default:
            return .unknown(evidence: values["evidence"] ?? values["reason"] ?? "no receipt")
        }
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
