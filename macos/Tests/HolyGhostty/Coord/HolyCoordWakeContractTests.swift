import Foundation
import Testing
@testable import Ghostty

/// The 31 real `agent-do coord` payloads from the contract's isolated board
/// (agent-do 882291a, `tests/fixtures/coord-wake/`), vendored verbatim.
enum HolyCoordWakeFixtures {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/coord-wake", isDirectory: true)

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }

    static func list(_ name: String) throws -> HolyCoordWakeDemandList {
        try HolyCoordWakeDemandList.decode(data(name))
    }

    static func reply(_ name: String) throws -> HolyCoordWakeReply {
        try HolyCoordWakeReply.decode(data(name))
    }

    static func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(5)) }
            .sorted()
    }
}

struct HolyCoordWakeContractTests {
    @Test func everyRealFixtureDecodesByItsSuccessField() throws {
        let names = try HolyCoordWakeFixtures.names()
        #expect(names.count == 31)
        for name in names {
            let data = try HolyCoordWakeFixtures.data(name)
            if name.hasPrefix("demands-") {
                let list = try HolyCoordWakeDemandList.decode(data)
                #expect(list.success, "\(name)")
                #expect(list.contract == HolyCoordWakeContract.version, "\(name)")
            } else {
                let reply = try HolyCoordWakeReply.decode(data)
                if name.hasPrefix("refusal-") {
                    #expect(reply.refusal != nil, "\(name)")
                    #expect(reply.refusal?.success == false, "\(name)")
                } else {
                    #expect(reply.receipt != nil, "\(name)")
                    #expect(reply.receipt?.request?.id.hasPrefix("wrq-") == true, "\(name)")
                }
            }
        }
    }

    @Test func wantedDemandCarriesTheRecipientHarnessFacts() throws {
        let list = try HolyCoordWakeFixtures.list("demands-wanted")
        #expect(list.demands.count == 1 && list.held.count == 2)
        #expect(list.counts?.wanted == 1)
        #expect(list.instruction == HolyCoordWakeContract.fallbackInstruction)
        let demand = list.demands[0]
        #expect(demand.actionable && demand.wakeWanted == true)
        #expect(demand.notification.state == "wanted")
        #expect(demand.demandId == "drp-88440f5131eb:r1:c3b1196294d8")
        #expect(demand.drop.id == "drp-88440f5131eb" && demand.drop.revision == 1 && demand.drop.kind == "action")
        #expect(demand.assignment?.id == "mn-13754c")
        #expect(demand.assignment?.claimant == "claude-fixtureworker")
        #expect(demand.recipient.state == "resolved" && demand.recipient.agentId == "session-fixtureworke")
        let harness = try #require(demand.recipientHarness)
        #expect(harness.runtime == "claude")
        #expect(harness.session == "fixture-worker")
        #expect(harness.pid == 88879)
        #expect(harness.pidStart == "Tue Nov  3 11:05:03 2026")
        #expect(harness.host == "Alpha-Mac-Studio.local")
        #expect(harness.pane == nil)
        #expect(harness.process == "alive")
        #expect(list.held[0].recipient.state == "pending" && list.held[0].reason?.hasPrefix("recipient pending") == true)
        #expect(list.held[1].addressing == "broadcast" && list.held[1].demandId == nil)
    }

    @Test func receiptsExposePhaseChangeAndRequestRecords() throws {
        let requested = try #require(HolyCoordWakeFixtures.reply("request-requested").receipt)
        #expect(requested.change == "requested" && requested.duplicate == false)
        #expect(requested.request?.id == "wrq-2ace20b071f9" && requested.request?.dispatch == nil)
        #expect(requested.demand?.notification.state == "requested")
        #expect(requested.instruction == HolyCoordWakeContract.fallbackInstruction)

        let duplicate = try #require(HolyCoordWakeFixtures.reply("request-duplicate").receipt)
        #expect(duplicate.change == "unchanged" && duplicate.duplicate == true && duplicate.request?.id == "wrq-2ace20b071f9")

        let superseded = try #require(HolyCoordWakeFixtures.reply("request-superseded-lapsed-reservation").receipt)
        #expect(superseded.change == "superseded" && superseded.supersedes?.request != nil)

        let dispatching = try #require(HolyCoordWakeFixtures.reply("dispatch-started").receipt)
        #expect(dispatching.phase == "dispatch-started" && dispatching.change == "recorded")
        #expect(dispatching.request?.dispatch?.recipient?.pid == 88879)
        #expect(dispatching.request?.dispatch?.evidence == "tmux pane %7, server epoch 12, worker pid alive, composer empty")
        #expect(dispatching.demand?.notification.state == "dispatching")
        #expect(dispatching.demandActionable == true && dispatching.demandMoved == nil)

        let replay = try #require(HolyCoordWakeFixtures.reply("dispatch-started-replay").receipt)
        #expect(replay.change == "unchanged" && replay.duplicate == true)

        let submitted = try #require(HolyCoordWakeFixtures.reply("outcome-submitted").receipt)
        #expect(submitted.request?.outcome?.state == "submitted")
        #expect(submitted.request?.waiting?.reason == "session busy: a tool call is in flight")
        #expect(submitted.demand?.notification.state == "submitted")

        let waiting = try #require(HolyCoordWakeFixtures.reply("waiting-pending-readiness").receipt)
        #expect(waiting.demand?.notification.state == "pending readiness")
        #expect(waiting.demand?.notification.request?.waiting?.reason == "session busy: a tool call is in flight")

        let corrected = try #require(HolyCoordWakeFixtures.reply("outcome-failed-after-unknown").receipt)
        #expect(corrected.change == "corrected" && corrected.request?.outcome?.state == "failed")
        #expect(corrected.demand?.notification.state == "wanted")

        let unknown = try #require(HolyCoordWakeFixtures.reply("outcome-unknown").receipt)
        #expect(unknown.demand?.notification.state == "unknown" && unknown.demand?.notification.unknown?.how == "recorded")
    }

    @Test func refusalsNameWhoOrWhatStandsInTheWay() throws {
        let held = try #require(HolyCoordWakeFixtures.reply("refusal-held-by-other").refusal)
        #expect(held.isHeldByAnotherConsumer && held.heldBy?.consumer == "session-holyfixturea")
        #expect(held.code == 2)

        let outstanding = try #require(HolyCoordWakeFixtures.reply("refusal-unknown-outstanding").refusal)
        #expect(outstanding.isOutstandingUnknown && outstanding.outstanding?.id == "wrq-7eb55be4ff8a")

        let crash = try #require(HolyCoordWakeFixtures.reply("refusal-unknown-after-dispatch-crash").refusal)
        #expect(crash.isOutstandingUnknown && crash.error.contains("transport may have occurred"))

        let needsAfter = try #require(HolyCoordWakeFixtures.reply("refusal-submitted-needs-after").refusal)
        #expect(needsAfter.awaitsAcknowledgment && needsAfter.submitted?.outcome?.state == "submitted")

        let moved = try #require(HolyCoordWakeFixtures.reply("refusal-dispatch-demand-moved").refusal)
        #expect(moved.isDoNotSend && moved.demandMoved?.from != moved.demandMoved?.to)

        let notHolder = try #require(HolyCoordWakeFixtures.reply("refusal-dispatching-not-holder").refusal)
        #expect(notHolder.isHeldByAnotherConsumer)

        let acknowledged = try #require(HolyCoordWakeFixtures.reply("refusal-acknowledged").refusal)
        #expect(acknowledged.error.contains("acknowledged") && acknowledged.demand?.actionable == false)

        let afterDispatch = try #require(HolyCoordWakeFixtures.reply("refusal-waiting-after-dispatch").refusal)
        #expect(afterDispatch.dispatch?.at == "2026-11-03T21:16:30Z")
    }

    @Test func crashWindowsReadExactlyAsTheContractSays() throws {
        let afterDispatch = try HolyCoordWakeFixtures.list("demands-unknown-after-dispatch-crash")
        let unknown = try #require(afterDispatch.demands.first { $0.notification.state == "unknown" })
        #expect(unknown.notification.lapsed?.reclaimable == false)
        #expect(unknown.notification.unknown?.how == "lapsed after dispatch-started")
        #expect(unknown.notification.request?.phase == "dispatch-started")

        let lapsed = try HolyCoordWakeFixtures.list("demands-lapsed-reservation")
        let reclaimable = try #require(lapsed.demands.first { $0.notification.lapsed != nil })
        #expect(reclaimable.notification.state == "wanted" && reclaimable.notification.lapsed?.reclaimable == true)

        let acknowledged = try HolyCoordWakeFixtures.list("demands-acknowledged-held")
        #expect(acknowledged.demands.isEmpty)
        #expect(acknowledged.held.contains { $0.acknowledged != nil && $0.actionable == false })

        let stale = try HolyCoordWakeFixtures.list("demands-stale-reassigned")
        #expect(stale.held.filter { $0.stale != nil }.count == 4)

        let heldByConsumer = try HolyCoordWakeFixtures.list("demands-held-by-consumer")
        #expect(heldByConsumer.demands[0].notification.state == "pending readiness")
        #expect(heldByConsumer.demands[0].notification.request?.consumer == "session-holyfixturea")
    }

    @Test func consumerIdentityIsDistinctPerInstallInsideTheCharactersCoordKeeps() throws {
        // Coord keeps the first twelve alphanumerics of the pinned name. The old `holy:<hostname>`
        // scheme put the difference between two machines past that point: both read below fold to
        // `holyalphamac`, which is what the real CLI returned for each (identity-collision.json).
        let compacted: (String) -> String = { name in
            String(name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(HolyCoordWakeContract.coordConsumerKeyLength))
        }
        #expect(compacted("holy:alpha-mac-studio.local") == compacted("holy:alpha-macbook-pro-1.local"))

        var generator = SystemRandomNumberGenerator()
        // Enough draws to catch a constant or repeating generator; each has eight base-36 characters of its own.
        let draws = HolyCoordWakeContract.consumerIdentityAlphabet.count
        let minted = (0..<draws).map { _ in HolyCoordWakeContract.mintConsumerIdentity(using: &generator) }
        for identity in minted {
            #expect(HolyCoordWakeContract.isConsumerIdentity(identity), "\(identity)")
            #expect(identity.count == HolyCoordWakeContract.coordConsumerKeyLength && identity.hasPrefix("holy"))
            // Coord's compaction is the identity function on it: nothing is cut and nothing folds.
            #expect(compacted(identity) == identity)
            // The helper's `coord.wake` validator and the delivery grammar both accept it.
            #expect(identity.range(of: "^[A-Za-z0-9._:/-]{1,128}$", options: .regularExpression) != nil)
        }
        #expect(Set(minted).count == minted.count, "installs must not share an identity")
        for rejected in ["holy:alpha-mac-studio.local", "holy1a2b3c4", "holy1a2b3c4d5", "HOLY1A2B3C4D", "moly1a2b3c4d", "holy1a2b-c4d", ""] {
            #expect(!HolyCoordWakeContract.isConsumerIdentity(rejected), "\(rejected)")
        }
    }

    @Test func aDispatchReceiptPinsTheWholeRecipientAndEveryPartIsRequired() throws {
        // The real dispatch-started receipt (agent-do 882291a).
        let receipt = try #require(try HolyCoordWakeFixtures.reply("dispatch-started").receipt)
        #expect(receipt.phase == "dispatch-started")
        let mark = try #require(receipt.request?.dispatch)
        let recipient = try #require(mark.recipient)
        #expect(recipient.pid != nil && recipient.pidStart != nil && recipient.session != nil && recipient.agentId != nil)
        #expect(mark.instruction == HolyCoordWakeContract.fallbackInstruction)
        // That fixture worker registered outside tmux: Coord pinned no pane, so no delivery can be bound.
        #expect(recipient.pane == nil)
        #expect(HolyCoordWakeIncarnation(pinned: recipient) == nil)
        #expect(HolyCoordWakeIncarnation.missingParts(of: recipient) == ["pane"])
        var complete = recipient
        complete.pane = "%5"
        let pinned = try #require(HolyCoordWakeIncarnation(pinned: complete))
        #expect(pinned.pid == recipient.pid && pinned.pane == "%5" && pinned.session == recipient.session)
        #expect(pinned.differences(from: pinned).isEmpty)
        var moved = complete
        moved.pid = (recipient.pid ?? 0) + 1
        #expect(HolyCoordWakeIncarnation(pinned: moved)?.differences(from: pinned) == ["pid \(pinned.pid) → \(pinned.pid + 1)"])
        #expect(HolyCoordWakeIncarnation.missingParts(of: nil) == ["session", "pid", "process start", "pane"])
    }
}
