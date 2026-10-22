import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyHostLinkInventoryTests {
    private let epoch = String(repeating: "a", count: 64)

    private func row(_ socket: String, epoch: String? = nil, name: String = "same") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "socket_id": socket, "server_epoch": epoch ?? self.epoch, "session_id": "$0", "session_created": "1",
            "pane_id": "%0", "window_id": "@0", "session_name": name, "session_windows": "1",
            "session_attached": "0", "socket_owner": "501", "socket_path": "/fixture/\(socket)",
        ], options: [.sortedKeys])
    }

    private func snapshot(_ rows: [Data], _ coverage: [String: HolyHostLinkSnapshot.Coverage]) throws -> HolyHostLinkSnapshot {
        .init(snapshotID: "1", identity: try .init(connectionID: "test", generation: "1"),
              startedAtNanoseconds: "1", finishedAtNanoseconds: "2", rows: rows, coverage: coverage)
    }

    @Test func partialScopeRetainsRowsWhileHealthyScopeUpdatesAndEpochReplacementIsExact() throws {
        var cache = HolyHostLinkInventoryCache()
        let complete = HolyHostLinkSnapshot.Coverage(serverEpoch: epoch, status: "complete", reason: nil)
        try cache.apply(snapshot([row("default"), row("holy")], ["default": complete, "holy": complete]))
        #expect(cache.panes.count == 2)
        #expect(Set(cache.panes.map(\.identity)).count == 2) // Same names/IDs, different sockets.
        try cache.apply(snapshot([row("default", name: "renamed")], [
            "default": complete, "holy": .init(serverEpoch: nil, status: "unavailable", reason: "tmux_exit_1"),
        ]))
        #expect(cache.panes.count == 2)
        #expect(cache.panes.contains { $0.identity.socket == "default" && $0["session_name"] == "renamed" })
        let replacement = String(repeating: "b", count: 64)
        try cache.apply(snapshot([row("holy", epoch: replacement)], [
            "holy": .init(serverEpoch: replacement, status: "complete", reason: nil),
        ]))
        #expect(cache.panes.count == 2)
        #expect(cache.panes.first { $0.identity.socket == "holy" }?.identity.serverEpoch == replacement)
        try cache.apply(snapshot([], ["holy": .init(serverEpoch: replacement, status: "complete", reason: nil)]))
        #expect(cache.panes.count == 1)
    }

    @Test func invalidIdentityCannotClearExistingRows() throws {
        var cache = HolyHostLinkInventoryCache()
        let coverage = ["holy": HolyHostLinkSnapshot.Coverage(serverEpoch: epoch, status: "complete", reason: nil)]
        try cache.apply(snapshot([row("holy")], coverage))
        #expect(throws: (any Error).self) { try cache.apply(snapshot([Data("{}".utf8)], coverage)) }
        #expect(cache.panes.count == 1)
        #expect(throws: (any Error).self) {
            try cache.apply(snapshot([row("holy", epoch: String(repeating: "b", count: 64))], coverage))
        }
        #expect(cache.panes.count == 1)
    }
}
