import Foundation
import Testing
@testable import Ghostty

enum HolyMannaDispatchFixture {
    static func plan(_ request: HolyMannaWorkerDispatch, executablePath: String? = nil) -> HolyMannaWorkerPlan {
        let profile = request.profile
        let executable = executablePath ?? "/synthetic/\(profile.runtime.executableName)"
        let brief = "Claim and build \(request.item.id) in \(request.context.boardRoot ?? "").\n"
            + "First run: agent-do manna claim \(request.item.id)\n"
            + "sealed handoff at \(request.item.prompt ?? "") (expected binding \(request.item.handoffDigest ?? ""))\n"
            + "Canonical fixture brief: '$HOME; Ω'."
        var arguments = [executable]
        if !profile.resolvedModel.isEmpty { arguments += ["--model", profile.resolvedModel] }
        if profile.runtime == .codex {
            arguments += ["-c", "model_reasoning_effort=\"\(profile.level.effort)\""]
                + HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides
        } else { arguments += ["--effort", profile.level.effort] }
        arguments += [profile.runtime == .antigravity ? "--prompt-interactive" : "--", brief]
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = "export PATH=\(quote(URL(fileURLWithPath: executable).deletingLastPathComponent().path)):\"$PATH\"; exec "
            + arguments.map(quote).joined(separator: " ")
        return .init(id: request.item.id, prompt: request.item.prompt ?? "", handoffDigest: request.item.handoffDigest ?? "",
                     runtime: profile.runtime.rawValue, model: profile.resolvedModel, level: profile.level.rawValue,
                     isolation: request.effectiveIsolation, executable: executable,
                     workingDirectory: request.workingDirectory ?? "", command: command, brief: brief, argv: arguments)
    }
}

extension HolyMannaWorkerPlanner {
    static var fixture: Self { .init(plan: { HolyMannaDispatchFixture.plan($0) }) }
}

extension HolyMannaWorkerDispatch {
    var fixtureBrief: String { HolyMannaDispatchFixture.plan(self).brief }
    func fixtureLaunchSpec(executablePath: String) throws -> HolySessionLaunchSpec {
        try launchSpec(plan: HolyMannaDispatchFixture.plan(self, executablePath: executablePath))
    }
}

struct HolyMannaDispatchPlanTests {
    private func request() throws -> HolyMannaWorkerDispatch {
        let item = try JSONDecoder().decode(HolyMannaBoardItem.self, from: Data(#"{"id":"mn-123456","kind":"item","title":"Fixture","title_plain":"Fixture","decision":false,"status":"open","effective":"ready","prompt":".handoff/work.md","handoff_exists":true,"handoff_digest":"sha256:fixture","blocked_by":[],"blockers":[],"dependents":[],"commits":[]}"#.utf8))
        return .init(item: item, context: .init(boardRoot: "/repo", remoteHost: nil),
                     profile: .init(runtime: .codex, model: "chosen", level: .high))
    }

    @Test func plannerPassesExplicitPickerAndIsolationValuesAsArguments() throws {
        #expect(HolyMannaWorkerPlanner.arguments(for: try request()) ==
            ["manna", "dispatch", "mn-123456", "--plan-only", "--json", "--runtime", "codex",
             "--model", "chosen", "--level", "high", "--isolation", "worktree"])
    }

    @Test func consumesExactCanonicalCommandAndRejectsChangedBinding() throws {
        let request = try request()
        let value: [String: Any] = ["contract": "manna-dispatch/1", "mode": "plan", "board_root": "/repo", "items": [[
            "id": "mn-123456", "prompt": ".handoff/work.md", "handoff_digest": "sha256:fixture",
            "runtime": "codex", "model": "chosen", "level": "high", "isolation": "worktree",
            "executable": "/bin/codex", "working_directory": "/repo/.dev/worktrees/manna-mn-123456",
            "brief": "Canonical brief including 'quotes' and $HOME", "command": "exact canonical command '$HOME'",
            "argv": ["/bin/codex", "--", "Canonical brief including 'quotes' and $HOME"]
        ]]]
        let json = try #require(String(data: JSONSerialization.data(withJSONObject: value), encoding: .utf8))
        let output = HolyMannaProcessOutput(stdout: json, stderr: "", exitCode: 0)
        let plan = try HolyMannaWorkerPlanner.decode(output, root: "/repo")
        let spec = try request.launchSpec(plan: plan)
        #expect(spec.command == plan.command && spec.initialInput == nil)
        #expect(spec.workingDirectory == plan.workingDirectory && spec.note == "mn-123456")
        #expect(throws: (any Error).self) { try HolyMannaWorkerPlanner.decode(output, root: "/other") }
        let changed = HolyMannaProcessOutput(stdout: json.replacingOccurrences(of: "sha256:fixture", with: "sha256:changed"), stderr: "", exitCode: 0)
        #expect(throws: (any Error).self) { try request.launchSpec(plan: HolyMannaWorkerPlanner.decode(changed, root: "/repo")) }
        #expect(throws: (any Error).self) { try HolyMannaWorkerPlanner.decode(.init(stdout: "refused", stderr: "", exitCode: 2), root: "/repo") }
    }

    @Test func antigravityUsesCanonicalNativeArgvForItsExistingAdapter() throws {
        let original = try request()
        let request = HolyMannaWorkerDispatch(item: original.item, context: original.context,
            profile: .init(runtime: .antigravity, model: "chosen'$(touch forbidden)", level: .high))
        let plan = HolyMannaDispatchFixture.plan(request)
        #expect(plan.command.hasPrefix("export PATH="))
        let spec = try request.launchSpec(plan: plan)
        #expect(HolyFreshLeadLaunchPlan.shellSplit(try #require(spec.command)) == plan.argv)
        #expect(spec.command?.hasPrefix("'/synthetic/agy'") == true)
        #expect(!spec.command!.contains("export PATH="))
        #expect(HolyFreshLeadFollowUp.antigravityReloadSpec(from: spec,
            conversationID: "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", prompt: "next") != nil)
    }
}
