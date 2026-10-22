import CryptoKit
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyHostLinkWireTests {
    private func limits(_ bytes: Int = 65_536, depth: Int = 16) throws -> HolyHostLinkWireLimits {
        try .init(frameBytes: bytes, jsonDepth: depth)
    }

    private func identity() throws -> HolyHostLinkIdentity {
        try .init(connectionID: "connection-a", generation: "7")
    }

    private func frame(_ kind: String, _ values: [String: Any] = [:]) throws -> Data {
        var object: [String: Any] = ["v": 1, "kind": kind, "connection_id": "connection-a", "generation": "7"]
        object.merge(values) { _, new in new }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func row(_ session: Int = 0, pane: Int = 0, socket: String = "socket-a", epoch: String = "epoch-a") -> [String: Any] {
        ["socket_id": socket, "server_epoch": epoch, "session_id": "$\(session)",
         "pane_id": "%\(pane)", "title": "quotes \" slash \\ TAB\tLF\n雪🙂 #($(never-execute))"]
    }

    private func begin(_ id: String = "snapshot-a", scopes: [String] = ["socket-a"]) throws -> Data {
        try frame("snapshot_begin", ["snapshot_id": id, "component": "inventory", "schema": "inventory.v1",
                                     "started_at_ns": "100", "scopes": scopes])
    }

    private func chunk(_ rows: [[String: Any]], index: Int = 0, id: String = "snapshot-a") throws -> Data {
        try frame("snapshot_chunk", ["snapshot_id": id, "index": String(index), "rows": rows])
    }

    private func end(_ chunks: [Data], rows: Int, id: String = "snapshot-a", coverage: [[String: Any]]? = nil) throws -> Data {
        var hash = SHA256()
        for chunk in chunks { hash.update(data: chunk); hash.update(data: Data([10])) }
        return try frame("snapshot_end", [
            "snapshot_id": id, "chunks": String(chunks.count), "rows": String(rows),
            "finished_at_ns": "101",
            "sha256": hash.finalize().map { String(format: "%02x", $0) }.joined(),
            "coverage": coverage ?? [["socket_id": "socket-a", "server_epoch": "epoch-a", "status": "complete"]],
        ])
    }

    @Test func fragmentedUnicodeAndMultipleFramesRoundTrip() throws {
        let raw = try frame("result", ["text": "雪🙂\n\t\\\"", "value": ["a": [1, 2, 3]]])
        let wire = raw + Data([10]) + raw + Data([10])
        var decoder = HolyHostLinkFrameDecoder(limits: try limits())
        var decoded: [Data] = []
        for byte in wire { try decoder.consume(Data([byte])) { decoded.append($0) } }
        try decoder.finish()
        #expect(decoded == [raw, raw])
        #expect(decoder.bufferedBytes == 0)
    }

    @Test func exactFrameBoundaryAndFragmentedOverflow() throws {
        let raw = Data(#"{"n":1}"#.utf8)
        var exact = HolyHostLinkFrameDecoder(limits: try limits(raw.count))
        var count = 0
        try exact.consume(raw + Data([10])) { _ in count += 1 }
        #expect(count == 1)
        var tooSmall = HolyHostLinkFrameDecoder(limits: try limits(raw.count - 1))
        try tooSmall.consume(raw.dropLast()) { _ in Issue.record("incomplete frame delivered") }
        #expect(throws: HolyHostLinkWireError.frameTooLarge) {
            try tooSmall.consume(Data(raw.suffix(1))) { _ in }
        }
        #expect(tooSmall.bufferedBytes == 0)
        #expect(throws: HolyHostLinkWireError.failedDecoder) { try tooSmall.finish() }
    }

    @Test(arguments: [
        #"{"a":1,"a":2}"#, #"{"a":1,"\u0061":2}"#,
        #"{"nested":[{"x":1,"x":2}]}"#,
    ])
    func duplicateDecodedKeysAreRejected(json: String) throws {
        #expect(throws: HolyHostLinkWireError.duplicateKey) {
            _ = try HolyHostLinkFrameDecoder.object(Data(json.utf8), limits: limits())
        }
    }

    @Test(arguments: ["", "[]", "null", "42", "{}{}", "{", #"{"x":NaN}"#,
                      #"{"x":Infinity}"#, #"{"x":1e400}"#, #"{"x":"\uD800"}"#,
                      #"{"x":truefalse}"#, #"{"x":1,}"#, #"{"x":"bad\q"}"#])
    func malformedJSONCannotReachConsumers(json: String) throws {
        #expect(throws: (any Error).self) {
            _ = try HolyHostLinkFrameDecoder.object(Data(json.utf8), limits: limits())
        }
    }

    @Test func invalidUTF8AndDeepValuesFailBeforeDecode() throws {
        #expect(throws: HolyHostLinkWireError.invalidJSON) {
            _ = try HolyHostLinkFrameDecoder.object(Data([123, 34, 120, 34, 58, 34, 255, 34, 125]), limits: limits())
        }
        let nested = Data(("{\"x\":" + String(repeating: "[", count: 100) + "0" + String(repeating: "]", count: 100) + "}").utf8)
        #expect(throws: HolyHostLinkWireError.nestingTooDeep) {
            _ = try HolyHostLinkFrameDecoder.object(nested, limits: limits(depth: 8))
        }
    }

    @Test func eofAndConsumerFailurePoisonDecoder() throws {
        var decoder = HolyHostLinkFrameDecoder(limits: try limits())
        try decoder.consume(Data("{}".utf8)) { _ in }
        #expect(throws: HolyHostLinkWireError.truncatedFrame) { try decoder.finish() }
        #expect(throws: HolyHostLinkWireError.failedDecoder) { try decoder.consume(Data([10])) { _ in } }
        var failed = HolyHostLinkFrameDecoder(limits: try limits())
        #expect(throws: HolyHostLinkWireError.wrongGeneration) {
            try failed.consume(Data("{}\n{}\n".utf8)) { _ in throw HolyHostLinkWireError.wrongGeneration }
        }
        #expect(throws: HolyHostLinkWireError.failedDecoder) { try failed.finish() }
    }

    @Test func envelopeRejectsWrongVersionBooleanVersionAndOldGeneration() throws {
        let identity = try identity()
        for override: [String: Any] in [["v": 2], ["v": true], ["generation": "6"],
                                       ["generation": "07"], ["connection_id": "other"]] {
            let raw = try frame("result", override)
            #expect(throws: (any Error).self) {
                try identity.validate(HolyHostLinkFrameDecoder.object(raw, limits: limits()))
            }
        }
    }

    @Test func snapshotCommitsOnlyAtValidatedEndAndPreservesUnicode() throws {
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        let raw = try chunk([row()])
        try assembler.consume(begin())
        try assembler.consume(raw)
        #expect(assembler.committed == nil)
        #expect(assembler.isStale)
        try assembler.consume(end([raw], rows: 1))
        #expect(!assembler.isStale)
        let snapshot = try #require(assembler.committed)
        let decoded = try #require(JSONSerialization.jsonObject(with: snapshot.rows[0]) as? [String: Any])
        #expect(decoded["title"] as? String == row()["title"] as? String)
        #expect(snapshot.coverage["socket-a"]?.isComplete == true)
        #expect(assembler.permitsAbsence(socket: "socket-a", serverEpoch: "epoch-a"))
        #expect(!assembler.permitsAbsence(socket: "socket-a", serverEpoch: "other"))
    }

    @Test func truncationAtEachFrameRetainsLastCompleteInventory() throws {
        var saved = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        let firstChunk = try chunk([row()])
        try saved.consume(begin())
        try saved.consume(firstChunk)
        try saved.consume(end([firstChunk], rows: 1))
        let nextChunk = try chunk([row(1, pane: 1)], id: "next")
        let frames = [try begin("next"), nextChunk, try end([nextChunk], rows: 1, id: "next")]
        for frameCount in 0..<frames.count {
            var interrupted = saved
            for frame in frames.prefix(frameCount) { try interrupted.consume(frame) }
            interrupted.interrupted()
            #expect(interrupted.committed?.snapshotID == "snapshot-a")
            #expect(interrupted.committed?.rows.count == 1)
            #expect(interrupted.isStale)
            #expect(!interrupted.permitsAbsence(socket: "socket-a", serverEpoch: "epoch-a"))
        }
    }

    @Test func partialAndFailedCoverageCannotEraseOldFleet() throws {
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        let firstChunk = try chunk([row()])
        try assembler.consume(begin())
        try assembler.consume(firstChunk)
        try assembler.consume(end([firstChunk], rows: 1))
        try assembler.consume(begin("failed"))
        try assembler.consume(end([], rows: 0, id: "failed", coverage: [
            ["socket_id": "socket-a", "status": "unavailable", "reason": "connection_refused"],
        ]))
        #expect(assembler.committed?.rows.count == 1)
        #expect(assembler.committed?.snapshotID == "snapshot-a")
        #expect(assembler.latestObservation?.coverage["socket-a"]?.isComplete == false)
        #expect(!assembler.permitsAbsence(socket: "socket-a", serverEpoch: "epoch-a"))
        #expect(assembler.isStale)
    }

    @Test func verifiedEmptyInventoryHasDifferentAuthorityFromFailure() throws {
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        try assembler.consume(begin())
        try assembler.consume(end([], rows: 0))
        #expect(assembler.committed?.rows.isEmpty == true)
        #expect(assembler.permitsAbsence(socket: "socket-a", serverEpoch: "epoch-a"))
        #expect(!assembler.isStale)
    }

    @Test func oneFailedSocketCannotReplaceWholeFleetWithHealthySocketOnly() throws {
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        let scopes = ["socket-a", "socket-b"]
        let original = try chunk([row(), row(1, pane: 1, socket: "socket-b", epoch: "epoch-b")])
        try assembler.consume(begin(scopes: scopes))
        try assembler.consume(original)
        try assembler.consume(end([original], rows: 2, coverage: [
            ["socket_id": "socket-a", "server_epoch": "epoch-a", "status": "complete"],
            ["socket_id": "socket-b", "server_epoch": "epoch-b", "status": "complete"],
        ]))
        let healthyOnly = try chunk([row()], id: "next")
        try assembler.consume(begin("next", scopes: scopes))
        #expect(!assembler.permitsAbsence(socket: "socket-b", serverEpoch: "epoch-b"))
        try assembler.consume(healthyOnly)
        try assembler.consume(end([healthyOnly], rows: 1, id: "next", coverage: [
            ["socket_id": "socket-a", "server_epoch": "epoch-a", "status": "complete"],
            ["socket_id": "socket-b", "status": "unavailable", "reason": "socket_inaccessible"],
        ]))
        #expect(assembler.committed?.rows.count == 2)
        #expect(assembler.latestObservation?.rows.count == 1)
        #expect(assembler.latestObservation?.coverage["socket-a"]?.isComplete == true)
        #expect(!assembler.permitsAbsence(socket: "socket-b", serverEpoch: "epoch-b"))
        #expect(assembler.isStale)
    }

    @Test(arguments: ["rows", "chunks", "sha256", "coverage", "snapshot_id", "generation", "finished_at_ns"])
    func corruptedEndCannotCommit(field: String) throws {
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        let raw = try chunk([row()])
        try assembler.consume(begin())
        try assembler.consume(raw)
        var object = try #require(JSONSerialization.jsonObject(with: end([raw], rows: 1)) as? [String: Any])
        object[field] = field == "coverage" ? [] as [Any] : "wrong"
        let corrupted = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) { try assembler.consume(corrupted) }
        #expect(assembler.committed == nil)
        #expect(assembler.isStale)
    }

    @Test func wrongSchemaAndReversedCollectionTimeAreRejected() throws {
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        var wrongSchema = try #require(JSONSerialization.jsonObject(with: begin()) as? [String: Any])
        wrongSchema["schema"] = "unknown.v2"
        #expect(throws: HolyHostLinkWireError.invalidSnapshot) {
            try assembler.consume(JSONSerialization.data(withJSONObject: wrongSchema))
        }
        try assembler.consume(begin())
        var reversed = try #require(JSONSerialization.jsonObject(with: end([], rows: 0)) as? [String: Any])
        reversed["finished_at_ns"] = "99"
        #expect(throws: HolyHostLinkWireError.invalidSnapshot) {
            try assembler.consume(JSONSerialization.data(withJSONObject: reversed))
        }
        #expect(assembler.committed == nil)
        #expect(assembler.isStale)
    }

    @Test func duplicateRowsWrongEpochScopeAndSequenceFailClosed() throws {
        let cases = [try chunk([row(), row()]), try chunk([row(), row(1, pane: 1, epoch: "other")]),
                     try chunk([row(socket: "unrequested")]), try chunk([row()], index: 1)]
        for bad in cases {
            var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
            try assembler.consume(begin())
            #expect(throws: HolyHostLinkWireError.invalidSnapshot) { try assembler.consume(bad) }
            #expect(assembler.committed == nil)
            #expect(assembler.isStale)
        }
    }

    @Test func coverageMustMatchScopesEpochsAndStateReasons() throws {
        let cases: [[[String: Any]]] = [
            [["socket_id": "socket-a", "status": "complete"]],
            [["socket_id": "socket-a", "status": "partial", "server_epoch": "epoch-a"]],
            [["socket_id": "socket-a", "status": "complete", "server_epoch": "wrong"]],
            [["socket_id": "other", "status": "complete", "server_epoch": "epoch-a"]],
            [["socket_id": "socket-a", "status": "made_up", "server_epoch": "epoch-a", "reason": "bad"]],
        ]
        for coverage in cases {
            var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
            let raw = try chunk([row()])
            try assembler.consume(begin())
            try assembler.consume(raw)
            #expect(throws: HolyHostLinkWireError.invalidSnapshot) {
                try assembler.consume(end([raw], rows: 1, coverage: coverage))
            }
            #expect(assembler.isStale)
        }
    }

    @Test func multipartRowRequiresOrderedCompletePartsAndStrictRowJSON() throws {
        let bytes = try JSONSerialization.data(withJSONObject: row(), options: [.sortedKeys])
        func part(_ index: Int, final: Any, payload: Data) throws -> Data {
            try frame("snapshot_row_part", ["snapshot_id": "snapshot-a", "index": String(index),
                                            "part": String(index), "final": final, "data": payload.base64EncodedString()])
        }
        let halves = [Data(bytes.prefix(bytes.count / 2)), Data(bytes.dropFirst(bytes.count / 2))]
        let frames = try [part(0, final: false, payload: halves[0]), part(1, final: true, payload: halves[1])]
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
        try assembler.consume(begin())
        for raw in frames { try assembler.consume(raw) }
        try assembler.consume(end(frames, rows: 1))
        #expect(assembler.committed?.rows == [bytes])
        for invalid in [try part(1, final: true, payload: halves[1]),
                        try part(0, final: 1, payload: bytes),
                        try part(0, final: true, payload: Data(#"{"x":1,"x":2}"#.utf8))] {
            var rejected = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
            try rejected.consume(begin())
            #expect(throws: (any Error).self) { try rejected.consume(invalid) }
            #expect(rejected.committed == nil && rejected.isStale)
        }
        for invalid in [try end([frames[0]], rows: 0), try chunk([row()], index: 1)] {
            var rejected = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: try limits())
            try rejected.consume(begin())
            try rejected.consume(frames[0])
            #expect(throws: (any Error).self) { try rejected.consume(invalid) }
        }
    }

    @Test func thousandSessionsFourThousandPanesStreamAcrossFrames() throws {
        let bounds = try limits(16_384)
        var assembler = HolyHostLinkSnapshotAssembler(identity: try identity(), limits: bounds)
        var decoder = HolyHostLinkFrameDecoder(limits: bounds)
        var chunks: [Data] = []
        func deliver(_ raw: Data) throws {
            let wire = raw + Data([10])
            for start in stride(from: 0, to: wire.count, by: 137) {
                try decoder.consume(wire.subdata(in: start..<min(start + 137, wire.count))) {
                    try assembler.consume($0)
                }
            }
        }
        try deliver(begin())
        for session in 0..<1_000 {
            let raw = try chunk((0..<4).map { row(session, pane: session * 4 + $0) }, index: session)
            chunks.append(raw)
            try deliver(raw)
        }
        try deliver(end(chunks, rows: 4_000))
        try decoder.finish()
        #expect(assembler.committed?.rows.count == 4_000)
        #expect(!assembler.isStale)
        #expect(decoder.bufferedBytes == 0)
        #expect(chunks.reduce(0) { $0 + $1.count } > bounds.frameBytes)
    }
}
