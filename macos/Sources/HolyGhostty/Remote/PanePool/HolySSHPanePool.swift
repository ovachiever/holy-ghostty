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
        let lane: String?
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

    private var activeDirectory: URL
    var directory: URL { lock.withLock { activeDirectory } }
    let launches = HolySSHPaneLaunchQueue()
    private let observe: Observe
    private let sshPath: String
    private let sshConfig: String?
    private let lock = NSLock()
    private let replies = DispatchQueue(label: "holy.pane-pool.replies")
    private var process: Process?
    private var input: FileHandle?
    private var retired = false
    private var generation = UUID()
    private var drainingOwners: [UUID: Process] = [:]
    private var preparations: [UUID: (generation: UUID, route: String, identity: HolyHostLinkSessionIdentity)] = [:]
    private var foregroundViewers: Set<UUID> = []

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".holy/ssh/p" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()),
         sshPath: String = "/usr/bin/ssh", sshConfig: String? = nil, observe: @escaping Observe) {
        self.activeDirectory = directory
        self.sshPath = sshPath
        self.sshConfig = sshConfig
        self.observe = observe
    }

    func setForegroundLane(_ isForeground: Bool, for viewer: UUID) {
        lock.withLock {
            if isForeground {
                foregroundViewers.insert(viewer)
            } else {
                foregroundViewers.remove(viewer)
            }
        }
    }

    func command(route: String, identity: HolyHostLinkSessionIdentity, viewer: UUID, batch: Bool = false, foreground: Bool = false) throws -> String {
        let owner = try start(viewer: viewer, route: route, identity: identity)
        let usesForeground = foreground || lock.withLock { foregroundViewers.contains(viewer) }
        let payload = Launch(socket: owner.directory.appendingPathComponent("pool.sock").path,
            request: Pane(
                route: route,
                target: Target(identity),
                viewer: viewer,
                priority: (batch && !usesForeground) ? "batch" : "user",
                lane: usesForeground ? "foreground" : "shared"
            ))
        let json = try Self.json(payload)
        let scriptPath = owner.directory.appendingPathComponent("pool.py").path
        return ["/usr/bin/python3", "-B", "-u", scriptPath, "pane", json].map(Self.quote).joined(separator: " ") + " # Pane-only OpenSSH owner"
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

    private func start(viewer: UUID, route: String, identity: HolyHostLinkSessionIdentity) throws -> (directory: URL, generation: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard !retired else { throw failure("pane_pool_draining") }
        if let process {
            guard process.isRunning else { throw failure("pane_pool_owner_recovering") }
            preparations[viewer] = (generation, route, identity)
            return (activeDirectory, generation)
        }
        let directory = activeDirectory, ownerGeneration = generation
        var created = false, started = false
        defer {
            if created && !started { advanceGeneration() }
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
        created = true
        let scriptURL = directory.appendingPathComponent("pool.py")
        guard FileManager.default.createFile(
            atPath: scriptURL.path,
            contents: Data((try Self.program()).utf8),
            attributes: [.posixPermissions: 0o400]
        ) else {
            throw failure("pane_pool_script_write_failed")
        }
        var configuration = ["folder": path, "ssh": sshPath]
        configuration["config"] = sshConfig
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        launch.arguments = ["-B", "-u", scriptURL.path, "owner",
            try Self.json(configuration)]
        let requests = Pipe(), responses = Pipe()
        _ = fcntl(responses.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        launch.standardInput = responses
        launch.standardOutput = requests
        let errorURL = directory.appendingPathComponent("owner.log")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let errors = try FileHandle(forWritingTo: errorURL)
        launch.standardError = errors
        launch.terminationHandler = { [weak self] _ in self?.ownerExited(ownerGeneration) }
        try launch.run()
        try requests.fileHandleForWriting.close()
        try responses.fileHandleForReading.close()
        try errors.close()
        process = launch
        input = responses.fileHandleForWriting
        preparations[viewer] = (ownerGeneration, route, identity)
        started = true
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
                        guard line.count <= 65_536 else { self?.ownerFailed(ownerGeneration); return }
                        self?.receive(line, generation: ownerGeneration)
                    }
                    guard buffer.count <= 65_536 else { self?.ownerFailed(ownerGeneration); return }
                }
            } catch {
                self?.ownerFailed(ownerGeneration)
            }
            self?.ownerFailed(ownerGeneration)
        }
        return (directory, ownerGeneration)
    }

    /// Retire only admission/IPC, never an existing master or passenger. A new
    /// command gets a fresh private generation; the prior owner drains its own
    /// leases. Lost opening feedback is settled by exact viewer proof or the
    /// terminal's existing process-exit callback, not by an elapsed timer.
    func ownerFailed(_ generationID: UUID? = nil) {
        lock.lock()
        let failed = generationID ?? generation
        guard generation == failed, !retired else { lock.unlock(); return }
        if let process, process.isRunning { drainingOwners[failed] = process }
        let handle = input
        input = nil
        process = nil
        let pending = preparations.filter { $0.value.generation == failed }
        advanceGeneration()
        lock.unlock()
        replies.async { try? handle?.close() }
        for (viewer, preparation) in pending {
            Task { [weak self] in
                guard let self else { return }
                while await launches.isOpening(viewer), !lock.withLock({ retired }) {
                    if let proof = try? await observe(preparation.route, preparation.identity, viewer), proof["status"] == "attached" {
                        await launches.complete(viewer)
                        break
                    }
                    do { try await Task.sleep(for: .seconds(HolyHostLinkRegistry.observationReuseInterval)) } catch { break }
                }
                _ = lock.withLock { preparations.removeValue(forKey: viewer) }
            }
        }
    }

    /// Called only while holding the state lock. Old private directories are
    /// retained as ownership evidence and are never reused or unlinked.
    private func advanceGeneration() {
        generation = UUID()
        // Preserve the configured component's length so a valid short socket
        // root remains valid after recovery. The private parent and exclusive
        // directory creation remain the ownership/security boundary.
        let length = max(1, activeDirectory.lastPathComponent.utf8.count - 1)
        activeDirectory = activeDirectory.deletingLastPathComponent()
            .appendingPathComponent("p" + generation.uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(length))
    }

    private func ownerExited(_ exited: UUID) {
        ownerFailed(exited)
        _ = lock.withLock { drainingOwners.removeValue(forKey: exited) }
    }

    private func receive(_ line: Data, generation ownerGeneration: UUID) {
        if let event = try? JSONDecoder().decode([String: String].self, from: line) {
            if let finished = event["finished"], let id = UUID(uuidString: finished) {
                lock.withLock {
                    _ = preparations.removeValue(forKey: id)
                    foregroundViewers.remove(id)
                }
                Task { await launches.complete(id) }
                return
            }
            if event["owner_failed"] != nil { ownerFailed(ownerGeneration); return }
            if let route = event["blocked_route"], let reason = event["reason"], lock.withLock({ generation == ownerGeneration }) {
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
            write(data, generation: ownerGeneration)
        }
    }

    private func write(_ data: Data, generation ownerGeneration: UUID) {
        replies.async { [self] in
            lock.lock()
            let handle = generation == ownerGeneration ? input : nil
            lock.unlock()
            do { try handle?.write(contentsOf: data) } catch { ownerFailed(ownerGeneration) }
        }
    }

    private func failure(_ code: String) -> HolyHostLinkFailure { .init(code: code, stage: "pane_pool") }

    private static let cachedProgram: Result<String, any Error> = Result {
        let attach = try HolyHostLinkLaunch.attachmentSource()
        let literal = "__import__(\"base64\").b64decode(\"" + Data(attach.utf8).base64EncodedString() + "\").decode(\"utf-8\")"
        return try HolyHostLinkLaunch.bundledProgram("holy_ssh_pool")
            .replacingOccurrences(of: "ATTACH_PROGRAM = \"\"", with: "ATTACH_PROGRAM = " + literal)
    }

    static func program() throws -> String {
        try cachedProgram.get()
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
