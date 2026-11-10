import Foundation
import Testing
@testable import Ghostty

struct HolyGitProcessTests {
    @Test func drainsBothPipesBeyondTheirCapacityAndPreservesExitCode() async throws {
        let result = try await HolyGitProcess.run(executable: "/usr/bin/perl", arguments: ["-e",
            "print STDOUT 'o' x 262144; print STDERR 'e' x 262144; exit 7;"], timeout: 5)
        #expect(result.stdout == String(repeating: "o", count: 262144))
        #expect(result.stderr == String(repeating: "e", count: 262144))
        #expect(result.exitCode == 7)
    }

    @Test func timeoutReleasesCallerAndSubsequentCommandsWork() async throws {
        do {
            _ = try await HolyGitProcess.run(executable: "/bin/sleep", arguments: ["5"], timeout: 0.05)
            Issue.record("expected timeout")
        } catch HolyGitProcess.Failure.timedOut { }
        let next = try await HolyGitProcess.run(executable: "/usr/bin/printf", arguments: ["next"])
        #expect(next.stdout == "next" && next.exitCode == 0)
    }

    @Test func cancellationStopsOnlyTheInvocationsOwnChild() async throws {
        let task = Task { try await HolyGitProcess.run(executable: "/bin/sleep", arguments: ["5"]) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do { _ = try await task.value; Issue.record("expected cancellation") }
        catch HolyGitProcess.Failure.cancelled { }
        let next = try await HolyGitProcess.run(arguments: ["--version"])
        #expect(next.stdout.hasPrefix("git version "))
    }

    @Test func cancellationBeforeLaunchIsObserved() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await HolyGitProcess.run(executable: "/bin/sleep", arguments: ["5"])
        }
        do { _ = try await task.value; Issue.record("expected cancellation") }
        catch HolyGitProcess.Failure.cancelled { }
        catch { Issue.record("unexpected error: \(error)") }
    }
}
