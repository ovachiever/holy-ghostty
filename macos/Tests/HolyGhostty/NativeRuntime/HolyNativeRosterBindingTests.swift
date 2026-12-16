import Darwin
import Foundation
import Testing
@testable import Ghostty

/// Explicit native proof only. The external driver owns all disposable runtimes
/// and keeps them idle while this test persists/reopens their actual bindings.
struct HolyNativeRosterBindingTests {
    struct Binding: Codable {
        var runtime: String
        var conversation: String
        var pid: Int32
        var socket: String
        var pane: String
        var workspace: String
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOLY_NATIVE_ROSTER_MANIFEST"] != nil))
    func durableNativeBindingsPrecedeAssignment() async throws {
        let manifestPath = try #require(ProcessInfo.processInfo.environment["HOLY_NATIVE_ROSTER_MANIFEST"])
        let manifest = URL(fileURLWithPath: manifestPath)
        let bindings = try JSONDecoder().decode([Binding].self, from: Data(contentsOf: manifest))
        #expect(Set(bindings.map(\.runtime)) == Set(["codex", "claude", "antigravity"]))
        let databaseURL = manifest.deletingLastPathComponent().appendingPathComponent("roster.sqlite3")
        let writer = HolyWorkspaceDatabaseWriter(databaseURL: databaseURL)
        try HolyDatabaseMigrator.migrate(try writer.openConnection())
        var records: [HolySessionRecord] = []
        for binding in bindings {
            #expect(kill(binding.pid, 0) == 0)
            let output = try await HolyMannaProcessRunner.run(.init(executablePath: "/opt/homebrew/bin/tmux",
                arguments: ["-S", binding.socket, "display-message", "-p", "-t", binding.pane, "#{pane_id}"],
                currentDirectoryPath: binding.workspace,
                environment: ProcessInfo.processInfo.environment, stdin: nil,
                displayCommand: "Observe owned private native pane"), 5)
            #expect(output.exitCode == 0)
            #expect(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == binding.pane)
            var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Native fixture \(binding.runtime)")
            spec.runtime = try #require(HolySessionRuntime(rawValue: binding.runtime))
            spec.providerSessionID = binding.conversation
            spec.workingDirectory = binding.workspace
            spec.tmux = .init(socketName: URL(fileURLWithPath: binding.socket).lastPathComponent,
                              sessionName: "fixture", createIfMissing: false)
            // Use a representable fixture date: the persistence timestamp
            // format does not promise sub-millisecond Date precision.
            let fixtureDate = Date(timeIntervalSince1970: 1_800_000_000)
            records.append(.init(launchSpec: spec, harnessSessionID: binding.conversation,
                                 createdAt: fixtureDate, updatedAt: fixtureDate))
        }
        let receipt = try writer.save(.init(snapshot: .init(sessions: records, selectedSessionID: records[0].id)))
        #expect(receipt.sessionRowsWritten == 3)
        writer.closeConnection()
        let reopened = try HolyDatabase.open(at: databaseURL)
        defer { reopened.close() }
        let snapshot = try #require(try HolyWorkspaceDatabasePersistence.load(from: reopened))
        #expect(snapshot.sessions == records)
        for (record, binding) in zip(snapshot.sessions, bindings) {
            #expect(record.matchesHarnessSessionIdentity(binding.conversation))
            #expect(!record.matchesHarnessSessionIdentity(UUID().uuidString))
            #expect(record.launchSpec.tmux?.createIfMissing == false)
            #expect(record.launchSpec.tmux?.sessionName == "fixture")
        }
        // This proof admission is written only after the durable production
        // save/load and live private-pane checks. No assignment is sent here.
        let admitted = Dictionary(uniqueKeysWithValues: zip(bindings, records).map {
            ($0.0.runtime, ["conversation": $0.0.conversation, "holy_session_id": $0.1.id.uuidString])
        })
        let output = manifest.deletingLastPathComponent().appendingPathComponent("admitted.json")
        try JSONEncoder().encode(admitted).write(to: output, options: .atomic)
    }
}
