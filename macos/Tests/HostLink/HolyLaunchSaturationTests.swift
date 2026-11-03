import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

@MainActor
struct HolyLaunchSaturationTests {
    @Test func fleetBurstUsesOneMainQueueDeliveryAndReadsFinalValues() async {
        let ids = (0..<1000).map { _ in UUID() }
        var latest: [UUID: Int] = [:]
        var received: [UUID: Int] = [:]
        var deliveries = 0
        let batch = HolySessionMutationBatch { changed in
            deliveries += 1
            for id in changed { received[id] = latest[id] }
        }
        await withCheckedContinuation { continuation in
            for value in 0..<12 {
                for id in ids {
                    // Published sends before the setter. Delivery must observe
                    // all completed setters without a task for every property.
                    batch.enqueue(id)
                    latest[id] = value
                }
            }
            #expect(deliveries == 0)
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(deliveries == 1)
        #expect(received.count == ids.count)
        #expect(received.values.allSatisfy { $0 == 11 })
    }

    @Test func mutationsProducedDuringDeliveryWaitForAnotherTurn() {
        var scheduled: [@MainActor @Sendable () -> Void] = []
        var received: [[UUID]] = []
        let first = UUID(), second = UUID()
        var batch: HolySessionMutationBatch!
        batch = HolySessionMutationBatch(schedule: { scheduled.append($0) }, receive: { ids in
            received.append(ids)
            if ids == [first] { batch.enqueue(second) }
        })
        batch.enqueue(first)
        scheduled.removeFirst()()
        #expect(received == [[first]])
        #expect(scheduled.count == 1)
        scheduled.removeFirst()()
        #expect(received == [[first], [second]])
        #expect(scheduled.isEmpty)
        batch = nil
    }

    @Test func rebindingInvalidatesOldDeliveryWithoutDroppingNewRows() {
        var scheduled: [@MainActor @Sendable () -> Void] = []
        var received: [[UUID]] = []
        let old = UUID(), replacement = UUID()
        let batch = HolySessionMutationBatch(schedule: { scheduled.append($0) }, receive: { received.append($0) })
        batch.enqueue(old)
        batch.reset()
        batch.enqueue(replacement)
        scheduled.removeFirst()()
        #expect(received.isEmpty)
        scheduled.removeFirst()()
        #expect(received == [[replacement]])
    }

    @Test func coordinationKeepsExactFileValuesAndEveryBehavioralInput() {
        let id = UUID()
        let paths = (0..<10_000).map {
            HolyGitFileChange(path: "source/\($0)/quote\"\\newline\n雪", category: .modified,
                              stagedStatus: " ", unstagedStatus: "M")
        }
        func input(files: [HolyGitFileChange]? = paths, namespace: String = "ssh:host",
                   phase: String = "working", title: String = "worker", drift: Bool = false,
                   ownership: String = "main", activity: String = "active") -> HolyCoordinationInput {
            .init(id: id, runtime: "codex", namespace: namespace, repositoryRoot: "/repo",
                  worktreePath: "/repo", branchName: "main", snapshotRepositoryRoot: "/repo",
                  changedFiles: files, phase: phase, title: title, hasOwnershipDrift: drift,
                  ownershipStatusText: ownership, runtimeActivityKind: activity)
        }
        let baseline = input()
        #expect((0..<168).map { _ in input() }.allSatisfy { $0 == baseline })
        var changed = paths
        changed[9999] = .init(path: "different", category: .modified, stagedStatus: " ", unstagedStatus: "M")
        for candidate in [input(files: changed), input(files: nil), input(namespace: "ssh:other"),
                          input(phase: "failed"), input(title: "renamed"), input(drift: true),
                          input(ownership: "detached"), input(activity: "stalled")] {
            #expect(candidate != baseline)
        }
    }

    @Test func alreadyDurableFleetDoesNotSaveWorkspaceAgain() throws {
        let fixture = try DurableIntentFixture()
        defer { fixture.close() }
        let expected = Data("{\"target\":\"same\"}".utf8)
        var saves = 0
        for _ in 0..<168 {
            let id = UUID()
            try fixture.write(id, data: expected)
            try fixture.adapter.ensurePersisted(sessionID: id, matches: { $0 == expected }, persist: { saves += 1 })
        }
        #expect(saves == 0)
    }

    @Test func missingAndChangedIntentSaveThenVerifyTheActualDatabase() throws {
        let fixture = try DurableIntentFixture()
        defer { fixture.close() }
        let id = UUID()
        var saves = 0
        for target in ["first", "replacement"] {
            let expected = Data("{\"target\":\"\(target)\"}".utf8)
            try fixture.adapter.ensurePersisted(sessionID: id, matches: { $0 == expected }, persist: {
                saves += 1
                try fixture.write(id, data: expected)
            })
            #expect(try fixture.adapter.persistedLaunchSpec(sessionID: id) == expected)
        }
        #expect(saves == 2)
    }

    @Test func failedOrIneffectiveSaveCannotAuthorizeAnAttachment() throws {
        let fixture = try DurableIntentFixture()
        defer { fixture.close() }
        let id = UUID()
        #expect(throws: HolyHostLinkFailure.self) {
            try fixture.adapter.ensurePersisted(sessionID: id, matches: { _ in true }, persist: {})
        }
        #expect(throws: CocoaError.self) {
            try fixture.adapter.ensurePersisted(sessionID: id, matches: { _ in true }, persist: {
                throw CocoaError(.fileWriteOutOfSpace)
            })
        }
        try fixture.write(id, data: Data("{}".utf8))
        var saves = 0
        #expect(throws: CocoaError.self) {
            try fixture.adapter.ensurePersisted(sessionID: id, matches: { _ in
                throw CocoaError(.coderReadCorrupt)
            }, persist: { saves += 1 })
        }
        #expect(saves == 0)
    }
}

private struct DurableIntentFixture {
    let folder: URL
    let database: HolyDatabase
    let adapter: HolyHostLinkOperationsAdapter

    init() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        folder = root.appendingPathComponent(".dev/launch-intent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("test.sqlite3")
        database = try HolyDatabase.openDurableWriter(at: url)
        try database.execute("CREATE TABLE sessions(id TEXT PRIMARY KEY, launch_spec_json TEXT, archived_at TEXT, purge_pending_at TEXT)")
        let registry = HolyHostLinkRegistry()
        adapter = .init(databaseURL: url, registry: registry, hosts: .init(registry: registry))
    }

    func write(_ id: UUID, data: Data) throws {
        let text = try #require(String(bytes: data, encoding: .utf8))
        try database.execute("INSERT INTO sessions(id, launch_spec_json) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET launch_spec_json = excluded.launch_spec_json",
                             bindings: [.text(id.uuidString), .text(text)])
    }

    func close() {
        database.close()
        try? FileManager.default.removeItem(at: folder)
    }
}
