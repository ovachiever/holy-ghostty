import Darwin
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyTmuxSourcesTests {
    @Test func explicitChoiceNeverBroadensAndMissingKnownSourceRemainsACandidate() {
        let missing = URL(fileURLWithPath: "/nonexistent/holy-sources-" + UUID().uuidString)
        let empty = HolyTmuxSources.local(explicit: nil, roots: [missing])
        #expect(empty.scopes.isEmpty)
        #expect(empty.issues.isEmpty)
        let explicit = HolyTmuxSources.local(explicit: "/custom/tmux.sock", known: ["holy"], roots: [missing])
        #expect(explicit.scopes == ["/custom/tmux.sock"])
        let known = HolyTmuxSources.local(explicit: nil, known: ["research"], roots: [missing])
        #expect(known.scopes == ["research"])
    }

    @Test func socketsBeyondDefaultAndHolyDeduplicateAliases() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("holy-src-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.currentDirectoryURL = root
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.arguments = ["-c", "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind('research'); s.listen(8); print('R',flush=True); sys.stdin.readline()"]
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
            try? FileManager.default.removeItem(at: root)
        }
        #expect(try output.fileHandleForReading.read(upToCount: 2) == Data("R\n".utf8))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("z-alias"),
                                                  withDestinationURL: root.appendingPathComponent("research"))
        try Data().write(to: root.appendingPathComponent("ordinary-file"))
        let result = HolyTmuxSources.local(explicit: nil, roots: [root, root])
        #expect(result.scopes == [root.appendingPathComponent("research").resolvingSymlinksInPath().path])
        #expect(result.issues.isEmpty)
        let path = root.appendingPathComponent("research").resolvingSymlinksInPath().path
        #expect(HolyTmuxSources.local(explicit: nil, known: [path], roots: [root]).scopes == [path])
        try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        process.waitUntilExit()
        #expect(HolyTmuxSources.local(explicit: nil, roots: [root]).scopes.isEmpty)
        #expect(HolyTmuxSources.local(explicit: nil, known: [path], roots: [root]).scopes == [path])
    }

    @Test func productionScanSkipsFixtureSocketsAndKeepsEveryOther() throws {
        let root = URL(fileURLWithPath: "/tmp/hs-" + UUID().uuidString.prefix(8)).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = ["default", "holy", "holy-work", "pair", "work"]
        let fixtures = ["holy-p1-test-1", "holy-codex-daemon-test-1", "holy-attach-locale-1",
                        "holy-fleet-1", "holy-a7baaa-1", "holy-test-1"]
        var listeners: [Int32] = []
        defer { listeners.forEach { close($0) } }
        for name in kept + fixtures {
            listeners.append(try listen(at: root.appendingPathComponent(name).path))
        }
        func names(_ skips: Bool?, known: Set<String> = []) -> [String] {
            HolyTmuxSources.local(explicit: nil, known: known, roots: [root], skipsTestFixtures: skips)
                .scopes.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
        }
        #expect(names(true) == kept)
        #expect(names(true, known: ["holy-fleet-lost", "/tmp/elsewhere/holy-test-lost", "research"])
            == (kept + ["research"]).sorted())
        #expect(names(nil) == (kept + fixtures).sorted(), "private roots are scanned whole by default")
        #expect(HolyTmuxSources.local(explicit: "holy-test-1", skipsTestFixtures: true).scopes == ["holy-test-1"])
    }

    private func listen(at path: String) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString.map { UInt8(bitPattern: $0) }
        try #require(bytes.count <= MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && Darwin.listen(descriptor, SOMAXCONN) == 0)
        return descriptor
    }

    @Test func sourceArgumentsPreserveAbsolutePathsAndRejectRelativePaths() {
        #expect(HolyTmuxSource.arguments("research") == ["-L", "research"])
        #expect(HolyTmuxSource.arguments("/custom/socket with spaces") == ["-S", "/custom/socket with spaces"])
        #expect(HolyTmuxSource.isValid("/custom/socket with spaces"))
        for invalid in ["", ".", "..", "relative/socket", "bad\nsource"] {
            #expect(!HolyTmuxSource.isValid(invalid))
        }
    }
}
