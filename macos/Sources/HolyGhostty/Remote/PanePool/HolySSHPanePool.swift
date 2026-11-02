import Darwin
import Foundation

/// One app-generation owner for pane masters. Terminal passengers retain their
/// native PTYs; this pipe carries only typed viewer evidence and diagnostics.
final class HolySSHPanePool: @unchecked Sendable {
    typealias Observe = @Sendable (String, HolyHostLinkSessionIdentity, UUID) async throws -> [String: String]
    private struct Request: Decodable {
        let id: String
        let request: Pane
    }
    private struct Pane: Codable {
        let route: String
        let target: Target
        let viewer: UUID
        let priority: String
    }
    private struct Target: Codable {
        let socket: String
        let server_epoch: String
        let session_id: String
        let created: String

        init(_ identity: HolyHostLinkSessionIdentity) {
            socket = identity.socket
            server_epoch = identity.serverEpoch
            session_id = identity.sessionID
            created = identity.created
        }

        var identity: HolyHostLinkSessionIdentity {
            .init(socket: socket, serverEpoch: server_epoch, sessionID: session_id, created: created)
        }
    }
    private struct Launch: Encodable {
        let socket: String
        let request: Pane
    }

    let directory: URL
    let launches = HolySSHPaneLaunchQueue()
    private let observe: Observe
    private let sshPath: String
    private let sshConfig: String?
    private let lock = NSLock()
    private let replies = DispatchQueue(label: "holy.pane-pool.replies")
    private var process: Process?
    private var input: FileHandle?
    private var retired = false

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".holy/ssh/p" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()),
         sshPath: String = "/usr/bin/ssh", sshConfig: String? = nil, observe: @escaping Observe) {
        self.directory = directory
        self.sshPath = sshPath
        self.sshConfig = sshConfig
        self.observe = observe
    }

    func command(route: String, identity: HolyHostLinkSessionIdentity, viewer: UUID, batch: Bool = false) throws -> String {
        try start()
        let payload = Launch(socket: directory.appendingPathComponent("pool.sock").path,
            request: Pane(route: route, target: Target(identity), viewer: viewer, priority: batch ? "batch" : "user"))
        let json = try Self.json(payload)
        return ["/usr/bin/python3", "-u", "-c", try Self.program(), "pane", json].map(Self.quote).joined(separator: " ")
    }

    /// Draining stops new opens. The owner stays alive for existing/uncertain
    /// passengers; app exit is never permission to terminate their masters.
    func drain() {
        lock.lock()
        retired = true
        let handle = input
        input = nil
        lock.unlock()
        replies.sync { try? handle?.close() }
        Task { await launches.stop("pane_pool_draining") }
    }

    var ownerPID: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return process?.processIdentifier
    }

    private func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !retired else { throw failure("pane_pool_draining") }
        if let process {
            guard process.isRunning else { throw failure("pane_pool_owner_exited") }
            return
        }
        // New unpredictable generation, never reuse or unlink an old socket.
        let path = directory.path
        guard path.utf8.count + 18 <= 86, !FileManager.default.fileExists(atPath: path) else {
            throw failure("pane_pool_private_path_invalid")
        }
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        let parent = try directory.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey])
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.deletingLastPathComponent().path)
        guard parent.isSymbolicLink != true,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o022 == 0 else {
            throw failure("pane_pool_parent_not_private")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        var configuration = ["folder": path, "ssh": sshPath]
        configuration["config"] = sshConfig
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        launch.arguments = ["-u", "-c", try Self.program(), "owner",
            try Self.json(configuration)]
        let requests = Pipe(), responses = Pipe()
        _ = fcntl(responses.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        launch.standardInput = responses
        launch.standardOutput = requests
        let errorURL = directory.appendingPathComponent("owner.log")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let errors = try FileHandle(forWritingTo: errorURL)
        launch.standardError = errors
        try launch.run()
        try requests.fileHandleForWriting.close()
        try responses.fileHandleForReading.close()
        try errors.close()
        process = launch
        input = responses.fileHandleForWriting
        let handle = requests.fileHandleForReading
        DispatchQueue(label: "holy.pane-pool.requests").async { [weak self] in
            var buffer = Data()
            defer { try? handle.close() }
            do {
                while true {
                    var bytes = [UInt8](repeating: 0, count: 4096)
                    let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
                    if count == 0 { break }
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    buffer.append(contentsOf: bytes.prefix(count))
                    while let newline = buffer.firstIndex(of: 10) {
                        let line = Data(buffer[..<newline])
                        buffer.removeSubrange(...newline)
                        guard line.count <= 65_536 else { self?.drain(); return }
                        self?.receive(line)
                    }
                    guard buffer.count <= 65_536 else { self?.drain(); return }
                }
            } catch {
                self?.drain()
            }
            if let self { Task { await self.launches.stop("pane_pool_owner_exited") } }
        }
    }

    private func receive(_ line: Data) {
        if let event = try? JSONDecoder().decode([String: String].self, from: line) {
            if let finished = event["finished"], let id = UUID(uuidString: finished) {
                Task { await launches.complete(id) }
                return
            }
            if let route = event["blocked_route"], let reason = event["reason"] {
                Task { await launches.rejectQueued(route: route, reason: reason) }
                return
            }
        }
        guard let request = try? JSONDecoder().decode(Request.self, from: line) else { return }
        Task { [self] in
            let response: [String: Any]
            do {
                let result = try await observe(request.request.route, request.request.target.identity, request.request.viewer)
                response = ["id": request.id, "result": result]
            } catch {
                response = ["id": request.id, "error": String(describing: error)]
            }
            guard var data = try? JSONSerialization.data(withJSONObject: response), data.count < 65_536 else { return }
            data.append(10)
            write(data)
        }
    }

    private func write(_ data: Data) {
        replies.async { [self] in
            lock.lock()
            let handle = input
            lock.unlock()
            try? handle?.write(contentsOf: data)
        }
    }

    private func failure(_ code: String) -> HolyHostLinkFailure { .init(code: code, stage: "pane_pool") }

    static func program() throws -> String {
        let attach = try HolyHostLinkLaunch.attachmentSource()
        let literal = "__import__(\"base64\").b64decode(\"" + Data(attach.utf8).base64EncodedString() + "\").decode(\"utf-8\")"
        return try HolyHostLinkLaunch.bundledProgram("holy_ssh_pool")
            .replacingOccurrences(of: "ATTACH_PROGRAM = \"\"", with: "ATTACH_PROGRAM = " + literal)
    }

    private static func json<Value: Encodable>(_ value: Value) throws -> String {
        guard let result = String(data: try JSONEncoder().encode(value), encoding: .utf8) else {
            throw HolyHostLinkWireError.invalidEnvelope
        }
        return result
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
