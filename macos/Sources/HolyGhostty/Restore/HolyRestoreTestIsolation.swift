import Foundation

/// Real recovery tests require an explicit private socket, owned targets and
/// runner-created state directory. A test-like session name is not authority.
struct HolyRestoreTestIsolation: Sendable {
    let socketName: String
    let sessionNames: Set<String>
    let runID: String
    let stateDirectory: URL

    static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static func stateDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
        guard let path = environment["HOLY_TEST_STATE_DIRECTORY"], path.hasPrefix("/"),
              let run = environment["HOLY_TEST_RUN_ID"], UUID(uuidString: run) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }
        let root = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let marker = root.appendingPathComponent(".holy-test-run")
        let attributes = try FileManager.default.attributesOfItem(atPath: marker.path)
        guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == run else {
            throw CocoaError(.fileReadNoPermission)
        }
        return root
    }

    func refusal(socket: String?, session: String?) -> String? {
        guard socket == socketName, socketName.hasPrefix("holy-restore-test-"),
              !socketName.contains("/"), !sessionNames.isEmpty,
              let session, sessionNames.contains(session),
              UUID(uuidString: runID) != nil,
              let configured = try? Self.stateDirectory(), configured == stateDirectory,
              ProcessInfo.processInfo.environment["HOME"] == stateDirectory.appendingPathComponent("home").path,
              ProcessInfo.processInfo.environment["ZDOTDIR"] == stateDirectory.appendingPathComponent("home").path,
              ProcessInfo.processInfo.environment["HOLY_TEST_RUN_ID"] == runID else {
            return "Restore test refused: explicit private socket, owned target and isolated state are required."
        }
        return nil
    }

    static func refusal(_ isolation: Self?, socket: String?, session: String?) -> String? {
        guard isTesting else { return nil }
        guard let isolation else { return "Restore test refused: lifecycle isolation was not configured." }
        return isolation.refusal(socket: socket, session: session)
    }
}
