import Foundation

extension HolyRestoreTmuxService {
    func target(for spec: HolySessionLaunchSpec) async -> HolyRestoreTarget {
        if !spec.transport.isRemote {
            guard let identity = HolyTmuxLiveIdentity(exactLaunchSpec: spec) else {
                return .init(liveness: nil, identity: nil)
            }
            let alive = await liveness(for: identity)
            guard alive == .present else { return .init(liveness: alive, identity: nil) }
            do {
                let values = try await localRecovery(spec: spec, arguments: ["target", "=" + identity.sessionName + ":"])
                return checkedTarget(identity: nil, values: values)
            } catch {
                return .init(liveness: .present, identity: nil, identityFailure: error.localizedDescription)
            }
        }
        do {
            try requireTestIsolation(spec)
            guard let route = spec.transport.normalized.sshDestination,
                  let socket = spec.tmux?.socketName, let name = spec.tmux?.sessionName else {
                throw HolyHostLinkFailure(code: "missing_target", stage: "admission")
            }
            let result = try await HolyHostLinkHostsAdapter.routes.perform(route: route,
                operation: .init(kind: .sessionRestoreTarget, arguments: ["socket": socket, "name": name], budgetMilliseconds: 10_000))
            if result.values["status"] == "absent" { return .init(liveness: .absent, identity: nil) }
            let observed = HolyRestoreObservation(values: result.values).identity
            guard result.values["status"] == "present", let observed,
                  spec.tmux?.observedIdentity.map({ $0 == observed }) ?? true else {
                throw HolyHostLinkFailure(code: "existing_target_changed", stage: "precondition")
            }
            return checkedTarget(identity: observed, values: result.values)
        } catch {
            return .init(liveness: .undetermined(.init(stage: .probe, socketName: spec.tmux?.socketName,
                target: spec.tmux?.sessionName ?? "", stderr: error.localizedDescription, underlyingDescription: nil)), identity: nil)
        }
    }

    private func checkedTarget(identity: HolyHostLinkSessionIdentity?, values: [String: String]) -> HolyRestoreTarget {
        let live = HolyRestoreLiveIdentity(values: values)
        return .init(liveness: .present, identity: identity, liveIdentity: live,
            identityFailure: live == nil ? (values["identity_failure"] ?? "The live pane has no verified native conversation identity.") : nil)
    }

    func rekey(spec: HolySessionLaunchSpec, confirmed: HolyRestoreLiveIdentity, attempt: HolyRestoreAttempt) async -> HolyRestoreRekeyResult {
        do {
            try requireTestIsolation(spec)
            guard attempt.route == .rekey, attempt.matches(spec), let name = spec.tmux?.sessionName,
                  let conversation = attempt.providerSessionID else {
                return .notApplied("The saved re-key attempt does not match this target.")
            }
            var arguments = ["token": confirmed.rekeyToken, "attempt": attempt.id.uuidString,
                "runtime": attempt.runtime.rawValue, "conversation": conversation,
                "directory": attempt.workingDirectory, "bootstrap": HolyTmuxCommandBuilder.paneBootstrapCommand(for: spec)]
            let values: [String: String]
            if spec.transport.isRemote, let route = spec.transport.normalized.sshDestination, let tmux = spec.tmux {
                let adapter = HolyHostLinkOperationsAdapter.shared
                let target = try await adapter.target(route: route, tmux: tmux)
                arguments.merge(target) { _, value in value }
                let key = try HolyHostLinkOperationsAdapter.key(route: route, kind: .sessionRestoreRekey, target: target)
                values = try await adapter.mutate(route: route,
                    operation: .init(kind: .sessionRestoreRekey, arguments: arguments, budgetMilliseconds: 20_000),
                    key: key).values
            } else {
                guard !spec.transport.isRemote else { return .notApplied("The execution host is unresolved.") }
                arguments["target"] = "=" + name + ":"
                let data = try JSONEncoder().encode(arguments)
                guard let encoded = String(bytes: data, encoding: .utf8) else { throw CocoaError(.coderInvalidValue) }
                values = try await localRecovery(spec: spec, arguments: ["rekey", encoded])
            }
            let reason = values["reason"] ?? "The re-key outcome is unknown. Check the saved attempt before taking further action."
            switch values["status"] {
            case "applied": return .dispatched
            case "not_applied": return .notApplied(reason)
            default: return .unknown(reason)
            }
        } catch let failure as HolyHostLinkFailure where ["admission", "precondition"].contains(failure.stage) {
            return .notApplied(failure.localizedDescription)
        } catch { return .unknown(error.localizedDescription) }
    }

    private func localRecovery(spec: HolySessionLaunchSpec, arguments: [String]) async throws -> [String: String] {
        try requireTestIsolation(spec)
        let prefix = ["tmux", "-N"] + (spec.tmux?.socketName.map { HolyTmuxSource.arguments($0) } ?? [])
        guard let encoded = String(bytes: try JSONEncoder().encode(prefix), encoding: .utf8) else {
            throw CocoaError(.coderInvalidValue)
        }
        let command = HolyRestoreCommandBuilder.shellCommand(fromArguments:
            ["python3", "-c", try HolyHostLinkLaunch.restoreSource(), encoded] + arguments)
        let result = await HolyRestoreProcessRunner.run(executablePath: "/bin/zsh", arguments: ["-lc", command],
            timeout: 20, environment: HolyTmuxLifecycleService.scrubbedTmuxEnvironment(ProcessInfo.processInfo.environment))
        guard case let .success(output) = result, output.exitCode == 0,
              let data = output.stdout.data(using: .utf8),
              let values = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw HolyHostLinkFailure(code: "recovery_evidence_unavailable", stage: "operation")
        }
        return values
    }

    func createRecovery(_ record: HolySessionRecord) async -> HolyRestoreCreation {
        let spec = record.launchSpec
        guard spec.transport.isRemote else {
            if let reason = await createDetached(for: spec) { return .unconfirmed(reason) }
            return .created(nil)
        }
        do {
            try requireTestIsolation(spec)
            let result = try await HolyHostLinkOperationsAdapter.create(record, restoringArchive: true)
            guard result.values["status"] == "applied", let identity = HolyRestoreObservation(values: result.values).identity else {
                return .unconfirmed("Host Link has not confirmed the creation intent.")
            }
            return .created(identity)
        } catch { return .unconfirmed(error.localizedDescription) }
    }

    func observeRecovery(spec: HolySessionLaunchSpec, attempt: HolyRestoreAttempt) async -> HolyRestoreObservation {
        do {
            try requireTestIsolation(spec)
            guard attempt.matches(spec), let name = spec.tmux?.sessionName else {
                return .init(outcome: .conflict, reason: "The saved recovery target changed after dispatch.")
            }
            if let route = spec.transport.normalized.sshDestination, let tmux = spec.tmux, spec.transport.isRemote {
                var arguments = try await HolyHostLinkOperationsAdapter.shared.target(route: route, tmux: tmux)
                arguments.merge(["attempt": attempt.id.uuidString, "runtime": attempt.runtime.rawValue,
                    "conversation": attempt.providerSessionID ?? "", "directory": attempt.workingDirectory]) { _, new in new }
                let result = try await HolyHostLinkHostsAdapter.routes.perform(route: route,
                    operation: .init(kind: .sessionRestoreObserve, arguments: arguments, budgetMilliseconds: 10_000))
                return .init(values: result.values)
            }
            guard !spec.transport.isRemote else { return .unconfirmed("The execution host is unresolved.") }
            let arguments = ["=" + name + ":",
                attempt.id.uuidString, attempt.runtime.rawValue, attempt.providerSessionID ?? "", attempt.workingDirectory]
            return .init(values: try await localRecovery(spec: spec, arguments: arguments))
        } catch { return .unconfirmed(error.localizedDescription) }
    }

    private func requireTestIsolation(_ spec: HolySessionLaunchSpec) throws {
        if let reason = HolyRestoreTestIsolation.refusal(isolation,
            socket: spec.tmux?.socketName, session: spec.tmux?.sessionName) {
            throw HolyHostLinkFailure(code: "test_isolation_required", stage: "admission", evidence: reason)
        }
        if HolyRestoreTestIsolation.isTesting, spec.transport.isRemote {
            throw HolyHostLinkFailure(code: "live_remote_route_forbidden_in_tests", stage: "admission")
        }
    }
}

extension HolyRestoreEnvironmentProbe {
    func directoryExists(_ path: String, on spec: HolySessionLaunchSpec) async throws -> Bool {
        guard spec.transport.isRemote else { return directoryExists(path) }
        let result = try await remotePreflight(["directory": path], spec: spec)
        guard ["true", "false"].contains(result.values["exists"] ?? "") else {
            throw HolyHostLinkFailure(code: "directory_unconfirmed", stage: "precondition")
        }
        return result.values["exists"] == "true"
    }

    func discoverExecutable(_ name: String, on spec: HolySessionLaunchSpec) async throws -> HolyRestoreExecutableDiscovery {
        let result = try await remotePreflight(["executable": name], spec: spec)
        guard let path = result.values["path"], path.hasPrefix("/") else { return .missing }
        return .wellKnownDirectory(path)
    }

    private func remotePreflight(_ arguments: [String: String], spec: HolySessionLaunchSpec) async throws -> HolyHostLinkOperationResult {
        guard !HolyRestoreTestIsolation.isTesting, let route = spec.transport.normalized.sshDestination else {
            throw HolyHostLinkFailure(code: "execution_host_unavailable", stage: "admission")
        }
        return try await HolyHostLinkHostsAdapter.routes.perform(route: route,
            operation: .init(kind: .workerPreflight, arguments: arguments, budgetMilliseconds: 15_000))
    }
}
