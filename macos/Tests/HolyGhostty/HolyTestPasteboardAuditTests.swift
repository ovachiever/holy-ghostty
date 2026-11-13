import AppKit
import Testing
@testable import Ghostty

@MainActor
@Suite(.serialized)
struct HolyTestPasteboardAuditTests {
    @Test func observesNativeWritesWithoutRecordingContentsOrUnregisteredBoards() throws {
        let board = NSPasteboard.withUniqueName()
        let other = NSPasteboard.withUniqueName()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pasteboard-audit-\(UUID()).jsonl")
        #expect(FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]))
        defer {
            HolyTestPasteboardAudit.stop(pasteboard: board)
            board.releaseGlobally()
            other.releaseGlobally()
            try? FileManager.default.removeItem(at: url)
        }
        try HolyTestPasteboardAudit.start(path: url.path, pasteboard: board)
        let secret = "never-log-this-\(UUID())"
        board.clearContents()
        #expect(board.setString(secret, forType: .string))
        #expect(board.string(forType: .string) == secret)
        board.prepareForNewContents(with: .currentHostOnly)
        #expect(board.writeObjects([secret as NSString]))
        #expect(board.string(forType: .string) == secret)
        board.declareTypes([.string], owner: nil)
        board.addTypes([.html], owner: nil)
        #expect(board.setData(Data(secret.utf8), forType: .string))
        #expect(board.setPropertyList(secret, forType: .html))
        board.releaseGlobally()

        let beforeOtherWrite = try Data(contentsOf: url)
        other.clearContents()
        #expect(other.setString(secret, forType: .string))
        #expect(try Data(contentsOf: url) == beforeOtherWrite)
        let text = try #require(String(data: beforeOtherWrite, encoding: .utf8))
        #expect(!text.contains(secret))
        let rows = try text.split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        #expect(rows.first?["event"] as? String == "audit_ready")
        let writes = rows.filter { $0["phase"] as? String == "before" }
        let methods = Set(writes.compactMap { $0["method"] as? String })
        #expect(methods.isSuperset(of: ["clearContents", "prepareForNewContents", "writeObjects",
                                      "declareTypes", "addTypes", "setData", "setString", "setPropertyList", "releaseGlobally"]))
        #expect(writes.allSatisfy { $0["timestamp_unix"] is Double && $0["change_count"] is Int })
        #expect(rows.allSatisfy { $0["pasteboard"] as? String == board.name.rawValue })
    }
}
