import Foundation
import Darwin

enum HolyTmuxSource {
    static func isValid(_ source: String) -> Bool {
        !source.isEmpty && source != "." && source != ".."
            && !source.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
            && (source.hasPrefix("/") || !source.contains("/"))
    }

    static func arguments(_ source: String) -> [String] {
        [source.hasPrefix("/") ? "-S" : "-L", source]
    }
}

/// Source enumeration is presentation evidence, never proof of session absence.
/// Only standard per-user directories are scanned. Explicit choices stay exact.
struct HolyTmuxSources: Codable, Sendable {
    var scopes: [String]
    var issues: [String: String]

    /// Sockets only Holy's own test fixtures create. An interrupted test run
    /// leaves them in the shared per-user directory.
    private static let testFixturePrefixes = [
        "holy-p1-test-", "holy-codex-daemon-test-", "holy-attach-locale-",
        "holy-fleet-", "holy-a7baaa-", "holy-test-",
    ]

    static func isTestFixture(_ source: String) -> Bool {
        let name = URL(fileURLWithPath: source).lastPathComponent
        return testFixturePrefixes.contains { name.hasPrefix($0) }
    }

    /// Fixture sockets are skipped on the production scan only. Tests pass
    /// `skipsTestFixtures` to exercise that scan against private `roots`.
    static func local(explicit: String?, known: Set<String> = [],
                      roots: [URL]? = nil, skipsTestFixtures: Bool? = nil) -> Self {
        if let explicit {
            return HolyTmuxSource.isValid(explicit)
                ? .init(scopes: [explicit], issues: [:])
                : .init(scopes: [], issues: [explicit: "Use a socket name or an absolute socket path."])
        }
        let skipsTestFixtures = skipsTestFixtures
            ?? (roots == nil && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil)
        let uid = String(getuid())
        let standard = URL(fileURLWithPath: "/tmp/tmux-" + uid)
        let extra = ProcessInfo.processInfo.environment["TMUX_TMPDIR"].map {
            [URL(fileURLWithPath: $0).appendingPathComponent("tmux-" + uid)]
        } ?? []
        let directories = roots ?? [standard] + extra
        var result = Self(scopes: [], issues: [:])
        var identities = Set<String>()
        let manager = FileManager.default
        for source in known.sorted() where !(skipsTestFixtures && isTestFixture(source)) {
            let path = source.hasPrefix("/") ? source : standard.appendingPathComponent(source).path
            if let attributes = try? manager.attributesOfItem(atPath: URL(fileURLWithPath: path).resolvingSymlinksInPath().path),
               let device = attributes[.systemNumber] as? NSNumber,
               let inode = attributes[.systemFileNumber] as? NSNumber {
                guard identities.insert("\(device):\(inode)").inserted else { continue }
            }
            result.scopes.append(source)
        }
        for directory in directories {
            do {
                let entries = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                for entry in entries.sorted(by: { $0.path < $1.path })
                where !(skipsTestFixtures && isTestFixture(entry.path)) {
                    let path = entry.resolvingSymlinksInPath()
                    let attributes = try manager.attributesOfItem(atPath: path.path)
                    guard attributes[.type] as? FileAttributeType == .typeSocket,
                          (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { continue }
                    guard !isUnused(path.path) else { continue }
                    guard let device = attributes[.systemNumber] as? NSNumber,
                          let inode = attributes[.systemFileNumber] as? NSNumber else { continue }
                    let identity = "\(device):\(inode)"
                    guard identities.insert(identity).inserted else { continue }
                    let scope = path.deletingLastPathComponent() == standard.resolvingSymlinksInPath()
                        ? path.lastPathComponent : path.path
                    result.scopes.append(scope)
                }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                continue
            } catch {
                result.issues[directory.path] = error.localizedDescription
            }
        }
        result.scopes.sort()
        return result
    }

    /// Only a missing/refused listener is unused. Nonblocking connect never
    /// waits for a busy server; permission and other errors remain candidates.
    static func isUnused(_ path: String) -> Bool {
        var address = sockaddr_un()
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return false }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result < 0 && (errno == ECONNREFUSED || errno == ENOENT)
    }
}
