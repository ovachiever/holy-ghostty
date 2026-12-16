import Foundation
import Testing
@testable import Ghostty

/// Exercises discovery isolation and the fixture-only reload gate with synthetic
/// processes. Signed-in proofs are explicit commands, never automatic tests.
struct HolyNativeRuntimeProbeTests {
    @Test func boundedProtocolAndProcessIsolation() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let output = try await HolyMannaProcessRunner.run(.init(executablePath: "/opt/homebrew/bin/python3",
            arguments: ["-B", "-m", "unittest", "discover", "-s", fixture.path, "-p", "test_*.py", "-v"],
            currentDirectoryPath: fixture.path,
            environment: ProcessInfo.processInfo.environment, stdin: nil,
            displayCommand: "Native runtime probe isolation fixtures"), 60)
        #expect(output.exitCode == 0, "\(output.stdout)\n\(output.stderr)")
        #expect(output.stderr.contains("Ran 28 tests"))
    }
}
