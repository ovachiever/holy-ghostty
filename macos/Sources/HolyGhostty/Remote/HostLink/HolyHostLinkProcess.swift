import CryptoKit
import Darwin
import Foundation

/// All tuning is named here and in POLICY.md. None limits total fleet bytes.
struct HolyHostLinkPolicy: Sendable {
    var frameBytes = 65_536
    var jsonDepth = 3 // envelope -> rows/coverage array -> flat row object
    var connectSeconds: TimeInterval = 5 // Existing control-lane connect contract.
    var heartbeatSeconds: TimeInterval = 1
    var silenceSeconds: TimeInterval = 10
    var termSeconds: TimeInterval = 0.25
    var reapSeconds: TimeInterval = 1
    var retryBaseSeconds: TimeInterval = 1
    var retryMaxSeconds: TimeInterval = 30
    var stableSeconds: TimeInterval = 10
    static let production = Self()

    var wire: HolyHostLinkWireLimits {
        // Only validated, positive policy values are constructed by production.
        get throws { try .init(frameBytes: frameBytes, jsonDepth: jsonDepth) }
    }
}

struct HolyHostLinkFailure: Error, Sendable, LocalizedError, Equatable {
    let code: String
    let stage: String
    var blocked = false
    var evidence = ""
    var errorDescription: String? {
        "Host Link \(stage): \(code)" + (evidence.isEmpty ? "" : ". \(evidence)")
    }
}

enum HolyHostLinkRemoteHelperCache {
    private static let defaultsKey = "holy.hostLink.cachedHelperDigests.v1"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded = false
    nonisolated(unsafe) private static var digestsByDestination: [String: String] = [:]

    private static func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        if let stored = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] {
            digestsByDestination = stored
        }
    }

    static func has(destination: String, digest: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return digestsByDestination[destination] == digest
    }

    static func markCached(destination: String, digest: String) {
        lock.lock()
        let changed: Bool
        ensureLoadedLocked()
        if digestsByDestination[destination] != digest {
            digestsByDestination[destination] = digest
            changed = true
        } else {
            changed = false
        }
        let snapshot = digestsByDestination
        lock.unlock()
        if changed {
            UserDefaults.standard.set(snapshot, forKey: defaultsKey)
        }
    }

    static func invalidate(destination: String) {
        lock.lock()
        ensureLoadedLocked()
        let removed = digestsByDestination.removeValue(forKey: destination) != nil
        let snapshot = digestsByDestination
        lock.unlock()
        if removed {
            UserDefaults.standard.set(snapshot, forKey: defaultsKey)
        }
    }
}

struct HolyHostLinkLaunch: Sendable {
    let executable: URL
    let arguments: [String]
    var environment: [String: String]?
    let source: Data
    let digest: String
    var cacheDestination: String?

    private struct CachedResources: Sendable {
        let loader: String
        let source: Data
        let digest: String
    }

    private static let cachedResourcesResult: Result<CachedResources, any Error> = Result {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let loader = bundle.url(forResource: "holy_host_bootstrap", withExtension: "py"),
              let agent = bundle.url(forResource: "holy_host_agent", withExtension: "py") else {
            throw HolyHostLinkFailure(code: "bundled_helper_missing", stage: "bootstrap", blocked: true)
        }
        let journal = try journalSource()
        var programs = "JOURNAL_PROGRAM = __import__('base64').b64decode('"
            + Data(journal.utf8).base64EncodedString() + "').decode('utf-8')\n"
            + "exec(compile(JOURNAL_PROGRAM, '<holy-host-journal>', 'exec'), globals())\n"
        for (name, ext, symbol) in [("holy_host_archive", "py", "ARCHIVE_PROGRAM"), ("holy_host_bridge", "py", "BRIDGE_PROGRAM"), ("holy_host_inspect", "zsh", "INSPECT_PROGRAM"),
                                    ("holy_managed_tmux", "conf", "CREATE_MANAGED_CONFIG"),
                                    ("holy_host_antigravity", "py", "ANTIGRAVITY_PROGRAM")] {
            programs += symbol + " = __import__('base64').b64decode('"
                + (try Data(bundledProgram(name, extension: ext).utf8)).base64EncodedString() + "').decode('utf-8')\n"
        }
        programs += "REAP_PROGRAM = __import__('base64').b64decode('"
            + Data(try reapSource().utf8).base64EncodedString() + "').decode('utf-8')\n"
        programs += try bundledProgram("holy_host_roster") + "\n" + bundledProgram("holy_host_identity") + "\n" + bundledProgram("holy_host_create") + "\n"
            + bundledProgram("holy_host_notify") + "\n"
            + bundledProgram("holy_host_hook") + "\n" + bundledProgram("holy_host_restore") + "\n"
        let combinedSource = try Data(programs.utf8) + Data(contentsOf: agent)
        return CachedResources(loader: try String(contentsOf: loader, encoding: .utf8),
                               source: combinedSource,
                               digest: hash(combinedSource))
    }

    static func resources() throws -> (loader: String, source: Data) {
        let cached = try cachedResourcesResult.get()
        return (cached.loader, cached.source)
    }

    static func attachmentSource() throws -> String {
        try bundledProgram("holy_host_identity") + "\n" + bundledProgram("holy_host_attach")
    }

    static func journalSource() throws -> String { try bundledProgram("holy_host_journal") }

    /// The shared reap implementation with the sibling sources it loads, for
    /// the helper's `roster.reap` subprocess (which receives the helper's own
    /// census on stdin). Worktree mutations load the same collector themselves
    /// to refresh occupancy inside their filesystem lock.
    static func reapSource() throws -> String {
        var embedded = "HOLY_REAP_EMBEDDED = {\n"
        for (name, ext) in [("holy_host_roster", "py"), ("holy_host_journal", "py"), ("holy_worker_reap_policy", "json"),
                            ("holy_host_agent", "py"), ("holy_host_identity", "py")] {
            embedded += "    '" + name + "." + ext + "': __import__('base64').b64decode('"
                + Data(try bundledProgram(name, extension: ext).utf8).base64EncodedString() + "').decode('utf-8'),\n"
        }
        return embedded + "}\n" + (try bundledProgram("holy_host_reap"))
    }

    static func restoreSource() throws -> String {
        try bundledProgram("holy_host_hook") + "\n" + bundledProgram("holy_host_restore") + "\nrestore_main()\n"
    }

    /// The same inbox delivery implementation the helper runs for `session.notify`,
    /// executed locally by Holy with its own tmux prefix (local execution stays local).
    static func notifySource() throws -> String { try bundledProgram("holy_host_notify") + "\nraise SystemExit(notify_main())\n" }

    static func bundledProgram(_ name: String, extension resourceExtension: String = "py") throws -> String {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let resource = bundle.url(forResource: name, withExtension: resourceExtension) else {
            throw HolyHostLinkFailure(code: "bundled_resource_missing", stage: "bootstrap", blocked: true, evidence: name)
        }
        return try String(contentsOf: resource, encoding: .utf8)
    }

    static func isValidDestination(_ destination: String) -> Bool {
        let bytes = Array(destination.utf8)
        func alphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        return !bytes.isEmpty && bytes.count <= 512 && alphanumeric(bytes[0])
            && bytes.allSatisfy { alphanumeric($0) || [37, 45, 46, 58, 64, 91, 93, 95].contains($0) }
    }

    static func ssh(destination: String, policy: HolyHostLinkPolicy = .production) throws -> Self {
        guard isValidDestination(destination) else {
            throw HolyHostLinkFailure(code: "invalid_destination", stage: "route", blocked: true)
        }
        let cached = try cachedResourcesResult.get()
        let script = "unset TMUX TMUX_PANE TMUX_TMPDIR; "
            + "command -v python3 >/dev/null || { printf 'holy_host_link: python3_missing\\n' >&2; exit 127; }; "
            + "exec python3 -u -c \(quote(cached.loader)) \(cached.source.count) cache"
        let options = [
            "ControlMaster=no", "ControlPath=none", "ControlPersist=no", "BatchMode=yes",
            "Compression=yes", "IPQoS=ef",
            "ConnectionAttempts=1", "ConnectTimeout=\(Int(policy.connectSeconds))",
            "ForwardAgent=no", "ForwardX11=no", "ClearAllForwardings=yes", "PermitLocalCommand=no",
            "RequestTTY=no", "RemoteCommand=none", "SessionType=default", "StdinNull=no",
            "ForkAfterAuthentication=no", "EscapeChar=none",
        ]
        return .init(executable: URL(fileURLWithPath: "/usr/bin/ssh"),
                     arguments: ["-T"] + options.flatMap { ["-o", $0] }
                        + ["--", destination, "exec /bin/zsh -lc \(quote(script))"],
                     source: cached.source, digest: cached.digest, cacheDestination: destination)
    }

    static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

struct HolyHostLinkProcessMetrics: Sendable {
    var foregroundPID: Int32?
    var started = 0
    var reaped = 0
    var cleanExits = 0
    var signaledExits = 0
    var lastExitStatus: Int32?
    var requests = 0
    var completed = 0
    var failed = 0
    var receivedBytes = 0
    var sentBytes = 0
    var openDescriptors = 0
    var remoteStarted = "0"
    var remoteReaped = "0"
    var remoteLive = "0"
}

private final class HostLinkCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var canceled = false
    func cancel() { lock.withLock { canceled = true } }
    var isCanceled: Bool { lock.withLock { canceled } }
}

/// One foreground process, one generation. All mutable state, I/O callbacks,
/// timers and continuations are confined to `queue`, never the UI actor.
final class HolyHostLinkProcess: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.holyghostty.host-link", qos: .userInitiated)
    private let launch: HolyHostLinkLaunch
    private let policy: HolyHostLinkPolicy
    let identity: HolyHostLinkIdentity
    private let process = Process()
    private var decoder: HolyHostLinkFrameDecoder
    private var assembler: HolyHostLinkSnapshotAssembler
    private var sources: [DispatchSourceRead] = []
    private var writer: DispatchSourceWrite?
    private var timer: DispatchSourceTimer?
    private var input: FileHandle?
    private var output = Data()
    private var stderr = Data()
    private var diagnosticDescriptor: Int32?
    private var counters = HolyHostLinkProcessMetrics()
    private var welcome: CheckedContinuation<Void, any Error>?
    private var request: CheckedContinuation<HolyHostLinkSnapshot, any Error>?
    private var requestNumber = 0
    private var inventoryRequestID = ""
    private var operationReplies: [String: HolyHostLinkOperationReply] = [:]
    private struct Upload {
        let data: Data
        var offset = 0
        var index = 0
    }
    private var uploads: [String: Upload] = [:]
    private var lastUploadID: String?
    private var requestToken: UUID?
    private var requestedScopes = Set<String>()
    private var authenticatedUID: String?
    private var closing = false
    private var stopRequested = false
    private var launched = false
    private var exited = false
    private var welcomed = false
    private var failure: HolyHostLinkFailure?
    private var stops: [CheckedContinuation<Void, Never>] = []
    private var lastRead = ProcessInfo.processInfo.systemUptime
    private var lastPing = ProcessInfo.processInfo.systemUptime
    private var closingAt: TimeInterval?
    private var onLoss: (@Sendable (HolyHostLinkFailure) -> Void)?
    private var onJournal: (@Sendable (HolyHostLinkJournalStatus) -> Void)?
    private var journalTimeoutMilliseconds: Int?

    init(launch: HolyHostLinkLaunch, identity: HolyHostLinkIdentity, policy: HolyHostLinkPolicy = .production) throws {
        self.launch = launch
        self.identity = identity
        self.policy = policy
        decoder = HolyHostLinkFrameDecoder(limits: try policy.wire)
        assembler = HolyHostLinkSnapshotAssembler(identity: identity, limits: try policy.wire)
    }

    func start(onJournal: (@Sendable (HolyHostLinkJournalStatus) -> Void)? = nil,
               onLoss: @escaping @Sendable (HolyHostLinkFailure) -> Void) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.onJournal = onJournal; self.begin(continuation, onLoss: onLoss) }
            }
        } onCancel: { self.queue.async { self.close(.init(code: "canceled", stage: "connect")) } }
    }

    func inventory(scopes: [String], budgetMilliseconds: Int, journalTimeoutMilliseconds: Int? = nil) async throws -> HolyHostLinkSnapshot {
        let cancellation = HostLinkCancellation()
        let token = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard !cancellation.isCanceled else { continuation.resume(throwing: CancellationError()); return }
                    guard self.welcomed, !self.closing, !self.stopRequested, self.request == nil else {
                        continuation.resume(throwing: self.failure ?? HolyHostLinkFailure(code: "not_ready", stage: "admission"))
                        return
                    }
                    self.requestNumber += 1
                    self.inventoryRequestID = String(self.requestNumber)
                    self.requestedScopes = Set(scopes)
                    self.counters.requests += 1
                    self.request = continuation
                    self.requestToken = token
                    do {
                        var args: [String: Any] = ["scopes": scopes]
                        if let baseSnapshotID = self.assembler.deltaBaseSnapshotID {
                            args["base_snapshot_id"] = baseSnapshotID
                        }
                        if let journalTimeoutMilliseconds {
                            args["journal_timeout_ms"] = journalTimeoutMilliseconds
                            self.journalTimeoutMilliseconds = journalTimeoutMilliseconds
                        }
                        try self.send("request", ["request_id": self.inventoryRequestID, "op": "inventory.read",
                                                  "args": args, "budget_ms": budgetMilliseconds])
                    } catch { self.close(self.protocolFailure(error)) }
                }
            }
        } onCancel: {
            cancellation.cancel()
            self.queue.async {
                guard self.request != nil, self.requestToken == token else { return }
                do { try self.send("cancel", ["request_id": self.inventoryRequestID]) } catch { self.close(self.protocolFailure(error)) }
            }
        }
    }

    func perform(_ operation: HolyHostLinkOperation) async throws -> HolyHostLinkOperationResult {
        let cancellation = HostLinkCancellation()
        let token = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard !cancellation.isCanceled else { continuation.resume(throwing: CancellationError()); return }
                    guard self.welcomed, !self.closing, !self.stopRequested else {
                        continuation.resume(throwing: self.failure ?? HolyHostLinkFailure(code: "not_ready", stage: "admission"))
                        return
                    }
                    self.requestNumber += 1
                    let id = String(self.requestNumber)
                    self.operationReplies[id] = .init(continuation, token: token, isMutation: operation.isMutation,
                                                       maximumBytes: operation.maximumResultBytes)
                    self.counters.requests += 1
                    do {
                        var payload: [String: Any] = ["request_id": id, "op": operation.kind.rawValue,
                                                    "args": operation.arguments, "budget_ms": operation.budgetMilliseconds]
                        if let operationID = operation.operationID { payload["operation_id"] = operationID.uuidString }
                        if let order = operation.operationOrder { payload["operation_order"] = String(order) }
                        if let body = operation.body {
                            payload["body_bytes"] = String(body.count)
                            payload["body_sha256"] = HolyHostLinkLaunch.hash(body)
                            self.uploads[id] = Upload(data: body)
                            try self.send("request_start", payload)
                        } else {
                            try self.send("request", payload)
                        }
                    } catch { self.close(self.protocolFailure(error)) }
                }
            }
        } onCancel: {
            cancellation.cancel()
            self.queue.async {
                guard let id = self.operationReplies.first(where: { $0.value.token == token })?.key else { return }
                self.uploads.removeValue(forKey: id)
                do { try self.send("cancel", ["request_id": id]) } catch { self.close(self.protocolFailure(error)) }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.stops.append(continuation)
                self.onLoss = nil
                if self.welcomed, !self.closing, !self.stopRequested {
                    do { try self.send("shutdown") } catch { self.close(self.protocolFailure(error)) }
                    self.stopRequested = true
                    let journalWait = Double(self.journalTimeoutMilliseconds ?? 0) / 1000
                    self.queue.asyncAfter(deadline: .now() + journalWait + self.policy.termSeconds + self.policy.reapSeconds) { [weak self] in
                        self?.close(.init(code: "stopped", stage: "transport"))
                    }
                } else if !self.stopRequested {
                    self.close(.init(code: "stopped", stage: "transport"))
                }
                self.finishStop()
            }
        }
    }

    func metrics() async -> HolyHostLinkProcessMetrics {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: self.counters) } }
    }

    private func begin(_ continuation: CheckedContinuation<Void, any Error>, onLoss: @escaping @Sendable (HolyHostLinkFailure) -> Void) {
        guard !launched, !closing else {
            continuation.resume(throwing: HolyHostLinkFailure(code: "generation_retired", stage: "connect"))
            return
        }
        welcome = continuation
        self.onLoss = onLoss
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = launch.environment
        let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.terminationHandler = { [weak self] _ in self?.queue.async { [weak self] in self?.didExit() } }
        do {
            try process.run()
            launched = true
            counters.started += 1
            counters.foregroundPID = process.processIdentifier
            input = stdinPipe.fileHandleForWriting
            try stdinPipe.fileHandleForReading.close()
            try stdoutPipe.fileHandleForWriting.close()
            try stderrPipe.fileHandleForWriting.close()
            try nonblocking(stdinPipe.fileHandleForWriting)
            try nonblocking(stdoutPipe.fileHandleForReading)
            try nonblocking(stderrPipe.fileHandleForReading)
            // Ignore SIGPIPE for this descriptor only, not process-wide.
            _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            read(stdoutPipe.fileHandleForReading, diagnostic: false)
            read(stderrPipe.fileHandleForReading, diagnostic: true)
            counters.openDescriptors += 1
            let writeSource = DispatchSource.makeWriteSource(fileDescriptor: stdinPipe.fileHandleForWriting.fileDescriptor, queue: queue)
            writer = writeSource
            writeSource.setEventHandler { [weak self] in self?.flush() }
            writeSource.setCancelHandler { [weak self] in
                try? stdinPipe.fileHandleForWriting.close()
                self?.counters.openDescriptors -= 1
                self?.finishStop()
            }
            // A suspended source avoids a writable-pipe busy loop. Enqueue
            // resumes it and a fully drained queue suspends it again.
            if let cacheDestination = launch.cacheDestination,
               HolyHostLinkRemoteHelperCache.has(destination: cacheDestination, digest: launch.digest) {
                output = Data("HL1 CACHED \(launch.digest)\n".utf8)
            } else {
                output = Data("HL1 \(launch.source.count) \(launch.digest)\n".utf8) + launch.source
            }
            try send("hello", ["helper_sha256": launch.digest,
                               "limits": ["frame_bytes": policy.frameBytes, "json_depth": policy.jsonDepth]])
            lastRead = ProcessInfo.processInfo.systemUptime
            let timer = DispatchSource.makeTimerSource(queue: queue)
            self.timer = timer
            timer.schedule(deadline: .now() + policy.heartbeatSeconds, repeating: policy.heartbeatSeconds)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
        } catch { close(.init(code: "launch_failed", stage: "connect", evidence: String(describing: error))) }
    }

    private var writerResumed = false

    private func nonblocking(_ handle: FileHandle) throws {
        let flags = fcntl(handle.fileDescriptor, F_GETFL)
        guard flags >= 0, fcntl(handle.fileDescriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    private func send(_ kind: String, _ values: [String: Any] = [:]) throws {
        guard !closing else { return }
        var frame: [String: Any] = ["v": 1, "kind": kind, "connection_id": identity.connectionID, "generation": identity.generation]
        frame.merge(values) { _, new in new }
        let bytes = try JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys])
        guard bytes.count <= policy.frameBytes,
              output.count + bytes.count + 1 <= launch.source.count + 5 * (policy.frameBytes + 1) else {
            throw HolyHostLinkFailure(code: "output_queue_overloaded", stage: "transport")
        }
        output.append(bytes)
        output.append(10)
        if welcomed { lastPing = ProcessInfo.processInfo.systemUptime }
        if !writerResumed { writerResumed = true; writer?.resume() }
    }

    private func flush() {
        guard !closing, let input, !output.isEmpty else { return }
        let written = output.withUnsafeBytes { bytes in Darwin.write(input.fileDescriptor, bytes.baseAddress, min(bytes.count, 16_384)) }
        if written > 0 {
            counters.sentBytes += written
            output.removeFirst(written)
            if output.isEmpty {
                do { try sendNextBodyPart() } catch { close(protocolFailure(error)); return }
                if output.isEmpty { writer?.suspend(); writerResumed = false }
            }
        } else if written < 0 && errno != EAGAIN && errno != EINTR {
            if errno == EPIPE, !welcomed {
                // SSH can close stdin before its exit callback and stderr are
                // delivered. Preserve the actual host-key/auth/bootstrap reason.
                // The existing handshake deadline still bounds a child which
                // closes stdin but does not exit.
                output.removeAll(keepingCapacity: false)
                writer?.suspend()
                writerResumed = false
                return
            }
            close(.init(code: "write_failed", stage: "transport", evidence: "errno=\(errno)"))
        }
    }

    private func sendNextBodyPart() throws {
        let ids = uploads.keys.sorted()
        guard let id = ids.first(where: { $0 > (lastUploadID ?? "") }) ?? ids.first,
              var upload = uploads[id] else { return }
        lastUploadID = id
        if upload.offset == upload.data.count {
            uploads.removeValue(forKey: id)
            try send("request_commit", ["request_id": id, "parts": String(upload.index)])
            return
        }
        let end = min(upload.data.count, upload.offset + policy.frameBytes / 2)
        let data = upload.data.subdata(in: upload.offset..<end)
        try send("request_part", ["request_id": id, "index": String(upload.index), "data": data.base64EncodedString()])
        upload.offset = end
        upload.index += 1
        uploads[id] = upload
    }

    private func read(_ handle: FileHandle, diagnostic: Bool) {
        if diagnostic { diagnosticDescriptor = handle.fileDescriptor }
        let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
        counters.openDescriptors += 1
        sources.append(source)
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            var bytes = [UInt8](repeating: 0, count: 16_384)
            let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
            if count == 0 { source?.cancel(); return }
            guard count > 0 else {
                if errno != EAGAIN && errno != EINTR { self.close(.init(code: "read_failed", stage: "transport", evidence: "errno=\(errno)")) }
                return
            }
            if diagnostic {
                self.stderr.append(contentsOf: bytes.prefix(min(count, 4096 - self.stderr.count)))
            } else if !self.closing {
                self.counters.receivedBytes += count
                do { try self.decoder.consumeDecoded(Data(bytes.prefix(count))) { try self.receive($0, parsed: $1) } } catch { self.close(self.protocolFailure(error)) }
            }
        }
        source.setCancelHandler { [weak self] in
            if diagnostic { self?.diagnosticDescriptor = nil }
            try? handle.close()
            self?.counters.openDescriptors -= 1
            self?.finishStop()
        }
        source.resume()
    }

    private func receive(_ raw: Data, parsed: [String: Any]? = nil) throws {
        let frame = try parsed ?? HolyHostLinkFrameDecoder.object(raw, limits: policy.wire)
        try identity.validate(frame)
        lastRead = ProcessInfo.processInfo.systemUptime
        if let children = frame["children"] as? [String: String] {
            counters.remoteStarted = children["started"] ?? "unknown"
            counters.remoteReaped = children["reaped"] ?? "unknown"
            counters.remoteLive = children["live"] ?? "unknown"
        }
        if let journal = frame["journal"] as? [String: Any] {
            onJournal?(try HolyHostLinkJournalStatus(journal))
        }
        if let id = frame["request_id"] as? String, let reply = operationReplies[id],
           frame["kind"] as? String != "cancel_result" {
            if frame["kind"] as? String == "error" {
                counters.failed += 1
                uploads.removeValue(forKey: id)
                operationReplies.removeValue(forKey: id)
                reply.continuation.resume(throwing: HolyHostLinkFailure.operationFrame(frame))
            } else if let value = try reply.consume(frame) {
                counters.completed += 1
                operationReplies.removeValue(forKey: id)
                reply.continuation.resume(returning: value)
            }
            return
        }
        switch frame["kind"] as? String {
        case "welcome":
            guard !welcomed, frame["helper_sha256"] as? String == launch.digest,
                  let capabilities = frame["capabilities"] as? [String],
                  ["inventory.v1", "inventory.row_parts", "registers.v1", "journal.v1", "operations.v1", "cancel", "heartbeat"].allSatisfy(capabilities.contains),
                  let limits = frame["limits"] as? [String: Int], limits["frame_bytes"] == policy.frameBytes,
                  limits["json_depth"] == policy.jsonDepth,
                  let uid = frame["uid"] as? String, UInt32(uid) != nil,
                  let boot = frame["boot_id"] as? String, UUID(uuidString: boot) != nil,
                  let tmux = frame["tmux"] as? String, tmux.hasPrefix("/"),
                  let python = frame["python"] as? String, python.hasPrefix("/") else {
                throw HolyHostLinkFailure(code: "incompatible_handshake", stage: "handshake", blocked: true)
            }
            welcomed = true
            authenticatedUID = uid
            if let cacheDestination = launch.cacheDestination {
                HolyHostLinkRemoteHelperCache.markCached(destination: cacheDestination, digest: launch.digest)
            }
            welcome?.resume()
            welcome = nil
        case "heartbeat": break
        case "accepted":
            guard frame["request_id"] as? String == inventoryRequestID else { throw HolyHostLinkWireError.invalidEnvelope }
        case "cancel_result":
            // A canceled caller may already have submitted its next request
            // when the preceding cancellation acknowledgement reaches us.
            guard let id = frame["request_id"] as? String, HolyHostLinkIdentity.isCounter(id),
                  let number = Int(id), number > 0, number <= requestNumber else { throw HolyHostLinkWireError.invalidEnvelope }
        case "snapshot_begin", "snapshot_chunk", "snapshot_row_part", "snapshot_removed", "snapshot_end":
            guard welcomed, request != nil, frame["request_id"] as? String == inventoryRequestID else {
                throw HolyHostLinkWireError.invalidEnvelope
            }
            if frame["kind"] as? String == "snapshot_begin" {
                guard let scopes = frame["scopes"] as? [String], Set(scopes) == requestedScopes else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
            }
            try assembler.consume(raw, parsed: frame)
            if frame["kind"] as? String == "snapshot_end", let snapshot = assembler.latestObservation {
                for rawRow in assembler.latestReceivedRows {
                    let pane = try HolyHostLinkPane(rawRow)
                    guard pane["socket_owner"] == authenticatedUID else { throw HolyHostLinkWireError.invalidSnapshot }
                }
                counters.completed += 1
                request?.resume(returning: snapshot)
                request = nil
            }
        case "error":
            let failure = HolyHostLinkFailure(code: frame["code"] as? String ?? "remote_error",
                                              stage: frame["stage"] as? String ?? "protocol",
                                              blocked: frame["retry"] as? String == "blocked")
            if !welcomed { close(failure) } else {
                guard request != nil, frame["request_id"] as? String == inventoryRequestID else {
                    throw HolyHostLinkWireError.invalidEnvelope
                }
                assembler.interrupted()
                counters.failed += 1
                request?.resume(throwing: failure)
                request = nil
            }
        default: throw HolyHostLinkWireError.invalidEnvelope
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if closing {
            if let closingAt, now - closingAt >= policy.termSeconds, launched, !exited, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
            return
        }
        if stopRequested { return }
        let silence = welcomed ? policy.silenceSeconds : policy.connectSeconds + policy.silenceSeconds
        if now - lastRead > silence { close(.init(code: "peer_silent", stage: welcomed ? "transport" : "handshake")); return }
        if welcomed, now - lastPing >= policy.heartbeatSeconds {
            do { try send("heartbeat"); lastPing = now } catch { close(protocolFailure(error)) }
        }
    }

    private func protocolFailure(_ error: any Error) -> HolyHostLinkFailure {
        (error as? HolyHostLinkFailure) ?? .init(code: String(describing: error), stage: "protocol", blocked: true)
    }

    private func didExit() {
        guard !exited else { return }
        exited = true
        counters.reaped += 1
        counters.lastExitStatus = process.terminationStatus
        if process.terminationReason == .exit && process.terminationStatus == 0 { counters.cleanExits += 1 }
        if process.terminationReason == .uncaughtSignal { counters.signaledExits += 1 }
        counters.foregroundPID = nil
        if !closing {
            // Termination and pipe-read callbacks can arrive in either order.
            // Capture the bounded diagnostic prefix before classifying exit.
            if let descriptor = diagnosticDescriptor, stderr.count < 4096 {
                var bytes = [UInt8](repeating: 0, count: 4096 - stderr.count)
                let count = Darwin.read(descriptor, &bytes, bytes.count)
                if count > 0 { stderr.append(contentsOf: bytes.prefix(count)) }
            }
            let text = String(data: stderr, encoding: .utf8) ?? "Non-UTF8 SSH diagnostics"
            let lower = text.lowercased()
            let code: String
            if lower.contains("holy_host_cache_miss") {
                if let cacheDestination = launch.cacheDestination {
                    HolyHostLinkRemoteHelperCache.invalidate(destination: cacheDestination)
                }
                code = "helper_cache_miss"
            } else if lower.contains("host key verification failed") || lower.contains("remote host identification has changed") { code = "host_key_rejected" } else if lower.contains("permission denied") || lower.contains("authentication failed") { code = "auth_required" } else if lower.contains("python3_missing") { code = "dependency_missing" } else if lower.contains("holy_host_bootstrap:") || lower.contains("unsupported_version") || lower.contains("incompatible_limits_or_digest") { code = "incompatible_handshake" } else { code = "transport_exited_\(process.terminationStatus)" }
            close(.init(code: code, stage: welcomed ? "transport" : "connect",
                        blocked: ["host_key_rejected", "auth_required", "dependency_missing", "incompatible_handshake"].contains(code), evidence: text))
        }
        finishStop()
    }

    private func close(_ error: HolyHostLinkFailure) {
        guard !closing else { return }
        closing = true
        closingAt = ProcessInfo.processInfo.systemUptime
        failure = error
        assembler.interrupted()
        welcome?.resume(throwing: error)
        welcome = nil
        if request != nil { counters.failed += 1 }
        request?.resume(throwing: error)
        request = nil
        counters.failed += operationReplies.count
        operationReplies.values.forEach {
            $0.continuation.resume(throwing: $0.isMutation
                ? HolyHostLinkFailure(code: "outcome_unknown", stage: "transport") : error)
        }
        operationReplies.removeAll()
        uploads.removeAll()
        output.removeAll()
        sources.forEach { $0.cancel() }
        if !writerResumed { writer?.resume(); writerResumed = true }
        writer?.cancel()
        if launched, !exited, process.isRunning { process.terminate() }
        queue.asyncAfter(deadline: .now() + policy.termSeconds) { [weak self] in
            guard let self, self.closing, self.launched, !self.exited, self.process.isRunning else { return }
            _ = Darwin.kill(self.process.processIdentifier, SIGKILL)
        }
        onLoss?(error)
        onLoss = nil
        finishStop()
    }

    private func finishStop() {
        guard closing, !launched || exited, counters.openDescriptors == 0 else { return }
        timer?.cancel()
        timer = nil
        sources = []
        writer = nil
        input = nil
        process.terminationHandler = nil
        stops.forEach { $0.resume() }
        stops = []
    }
}
