import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

final class IntentFixture: @unchecked Sendable {
    let directory: URL
    private let lock = NSLock()
    var rejectWrites = false
    private var sends = 0

    init() throws {
        directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".dev/host-link-p4/intent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func load(_ key: String) throws -> HolyHostLinkMutationIntent? {
        try lock.withLock {
            let file = directory.appendingPathComponent(key)
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            return try JSONDecoder().decode(HolyHostLinkMutationIntent.self, from: Data(contentsOf: file))
        }
    }

    func save(_ key: String, _ value: HolyHostLinkMutationIntent) throws {
        try lock.withLock {
            if rejectWrites { throw CocoaError(.fileWriteNoPermission) }
            try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(key), options: .atomic)
        }
    }

    func dispatch(_ intent: HolyHostLinkMutationIntent) throws -> HolyHostLinkOperationResult {
        #expect(try load("intent")?.state == .dispatched)
        lock.withLock { sends += 1 }
        throw HolyHostLinkFailure(code: "outcome_unknown", stage: "transport")
    }

    var count: Int { lock.withLock { sends } }
    func recovery() -> HolyHostLinkMutationRecovery {
        .init(load: { try self.load($0) }, save: { try self.save($0, $1) })
    }
}

struct HolyHostLinkMutationTests {
    @Test func completedCreationCannotBecomeAnotherCreateWhenItsPayloadChanges() async throws {
        let fixture = try IntentFixture()
        let original = HolyHostLinkMutationIntent(id: UUID(), order: 42, route: "fixture", kind: .sessionCreate,
            arguments: ["name": "original"], state: .completed, result: ["status": "applied", "session_id": "$7"], body: Data("original".utf8))
        try fixture.save("intent", original)
        let recovery = fixture.recovery()
        let operation = HolyHostLinkOperation(kind: .sessionCreate, arguments: original.arguments,
                                             budgetMilliseconds: 1000, body: original.body)
        let result = try await recovery.perform(key: "intent", route: "fixture", operation: operation,
            dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { _, _ in nil })
        #expect(result.values["session_id"] == "$7")
        var changed = operation
        changed.body = Data("changed launch".utf8)
        await #expect(throws: HolyHostLinkFailure.self) {
            try await recovery.perform(key: "intent", route: "fixture", operation: changed,
                dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { _, _ in nil })
        }
        #expect(fixture.count == 0)
        #expect(try fixture.load("intent") == original)
    }

    @Test func provablySupersededMetadataAllowsANewIntentWithoutReplayingTheOldOne() async throws {
        let fixture = try IntentFixture()
        let original = HolyHostLinkMutationIntent(id: UUID(), order: 42, route: "fixture", kind: .metadata,
            arguments: ["title_stamp": "100"], state: .unknown)
        try fixture.save("intent", original)
        let result = try await fixture.recovery().perform(key: "intent", route: "fixture",
            operation: .init(kind: .metadata, arguments: ["title_stamp": "300"], budgetMilliseconds: 1000),
            dispatch: { intent, _ in
                #expect(intent.id != original.id && intent.arguments["title_stamp"] == "300")
                return .init(values: ["status": "applied"])
            }, reconcile: { intent, _ in
                #expect(intent.id == original.id && intent.arguments["title_stamp"] == "100")
                return .init(values: ["status": "superseded"])
            })
        #expect(result.values["status"] == "applied")
        #expect(try fixture.load("intent")?.arguments["title_stamp"] == "300")
    }

    @Test func interruptedIntentSurvivesRestartAndCannotReplayUntilReconciled() async throws {
        let fixture = try IntentFixture()
        let operation = HolyHostLinkOperation(kind: .metadata, arguments: ["note": "original", "claimant_token": "fixture-private-token"], budgetMilliseconds: 1000)
        let first = fixture.recovery()
        await #expect(throws: HolyHostLinkFailure.self) {
            try await first.perform(key: "intent", route: "fixture", operation: operation,
                dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { _, _ in nil })
        }
        let saved = try fixture.load("intent")
        let pending = try #require(saved)
        #expect(pending.state == .unknown && pending.arguments == ["note": "original"])
        let storedText = try String(contentsOf: fixture.directory.appendingPathComponent("intent"), encoding: .utf8)
        #expect(!storedText.contains("fixture-private-token"))
        let restarted = fixture.recovery()
        await #expect(throws: HolyHostLinkFailure.self) {
            try await restarted.perform(key: "intent", route: "fixture", operation: operation,
                dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { _, _ in nil })
        }
        #expect(fixture.count == 1)
        let reconciled = try await restarted.perform(key: "intent", route: "fixture", operation: operation,
            dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { intent, _ in
                #expect(intent.id == pending.id && intent.order == pending.order)
                return .init(values: ["status": "applied"])
            })
        #expect(reconciled.values["status"] == "applied" && fixture.count == 1)
        #expect(try fixture.load("intent")?.state == .completed)
    }

    @Test func originalMutationBodySurvivesRestartAndAReconciledRollbackAllowsTheNewIntent() async throws {
        let fixture = try IntentFixture()
        let firstBody = Data("original bridge manifest".utf8)
        let newBody = Data("new bridge manifest".utf8)
        let first = HolyHostLinkOperation(kind: .bridgeInstall, arguments: ["action_id": "first"],
            budgetMilliseconds: 1000, body: firstBody)
        await #expect(throws: HolyHostLinkFailure.self) {
            try await fixture.recovery().perform(key: "intent", route: "fixture", operation: first,
                dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { _, _ in nil })
        }
        let next = HolyHostLinkOperation(kind: .bridgeInstall, arguments: ["action_id": "second"],
            budgetMilliseconds: 1000, body: newBody)
        let recovered = try await fixture.recovery().perform(key: "intent", route: "fixture", operation: next,
            dispatch: { intent, _ in
                #expect(intent.body == newBody && intent.arguments == next.arguments)
                let saved = try fixture.load("intent")
                #expect(saved?.state == .dispatched)
                return .init(values: ["status": "applied"])
            }, reconcile: { original, _ in
                #expect(original.body == firstBody && original.arguments == first.arguments)
                return .init(values: ["status": "not_applied"])
            })
        #expect(recovered.values["status"] == "applied")
        #expect(try fixture.load("intent")?.body == newBody)
    }

    @Test func failedDurableIntentWriteBlocksDispatch() async throws {
        let fixture = try IntentFixture()
        fixture.rejectWrites = true
        let recovery = fixture.recovery()
        await #expect(throws: CocoaError.self) {
            try await recovery.perform(key: "intent", route: "fixture",
                operation: .init(kind: .metadata, arguments: ["note": "original"], budgetMilliseconds: 1000),
                dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { _, _ in nil })
        }
        #expect(fixture.count == 0)
    }

    @Test func preparedIntentKeepsItsIdentityAndConflictingPayloadCannotReplaceIt() async throws {
        let fixture = try IntentFixture()
        let original = HolyHostLinkMutationIntent(id: UUID(), order: 42, route: "fixture", kind: .metadata,
            arguments: ["note": "original"], state: .prepared)
        try fixture.save("intent", original)
        let recovery = fixture.recovery()
        await #expect(throws: HolyHostLinkFailure.self) {
            try await recovery.perform(key: "intent", route: "fixture",
                operation: .init(kind: .metadata, arguments: ["note": "different"], budgetMilliseconds: 1000),
                dispatch: { intent, _ in try fixture.dispatch(intent) }, reconcile: { _, _ in nil })
        }
        let retained = try fixture.load("intent")
        #expect(fixture.count == 0 && retained == original)
        let result = try await recovery.perform(key: "intent", route: "fixture",
            operation: .init(kind: .metadata, arguments: ["note": "original"], budgetMilliseconds: 1000),
            dispatch: { intent, _ in
                #expect(intent.id == original.id && intent.order == 42 && intent.state == .dispatched)
                return .init(values: ["status": "applied"])
            }, reconcile: { _, _ in nil })
        #expect(result.values["status"] == "applied")
    }
}
