import CryptoKit
import CoreFoundation
import Foundation

enum HolyHostLinkWireError: Error, Equatable {
    case invalidPolicy
    case invalidJSON
    case duplicateKey
    case frameTooLarge
    case nestingTooDeep
    case truncatedFrame
    case failedDecoder
    case invalidEnvelope
    case wrongGeneration
    case invalidSnapshot
}

/// Operational bounds are supplied by the transport policy, never inferred from
/// fleet size. This layer deliberately has no total-inventory size ceiling.
struct HolyHostLinkWireLimits: Sendable {
    let frameBytes: Int
    let jsonDepth: Int

    init(frameBytes: Int, jsonDepth: Int) throws {
        guard frameBytes > 0, jsonDepth > 0 else { throw HolyHostLinkWireError.invalidPolicy }
        self.frameBytes = frameBytes
        self.jsonDepth = jsonDepth
    }
}

struct HolyHostLinkIdentity: Equatable, Sendable {
    let connectionID: String
    let generation: String

    init(connectionID: String, generation: String) throws {
        guard !connectionID.isEmpty, Self.isCounter(generation) else {
            throw HolyHostLinkWireError.invalidEnvelope
        }
        self.connectionID = connectionID
        self.generation = generation
    }

    static func isCounter(_ value: String) -> Bool {
        !value.isEmpty && (value == "0" || value.first != "0")
            && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    func validate(_ object: [String: Any]) throws {
        guard let version = object["v"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version == 1,
              let kind = object["kind"] as? String, !kind.isEmpty,
              let connection = object["connection_id"] as? String,
              let generation = object["generation"] as? String,
              Self.isCounter(generation) else { throw HolyHostLinkWireError.invalidEnvelope }
        guard connection == connectionID, generation == self.generation else {
            throw HolyHostLinkWireError.wrongGeneration
        }
    }
}

/// Incremental LF framing. A callback consumes each frame before the next is
/// buffered, even when a read contains a whole fleet. Any failure poisons this
/// decoder; callers must discard the transport generation, not resume mid-frame.
struct HolyHostLinkFrameDecoder {
    private let limits: HolyHostLinkWireLimits
    private var pending = Data()
    private var failed = false
    var bufferedBytes: Int { pending.count }

    init(limits: HolyHostLinkWireLimits) { self.limits = limits }

    mutating func consume(_ bytes: Data, onFrame: (Data) throws -> Void) throws {
        try consumeDecoded(bytes) { raw, _ in try onFrame(raw) }
    }

    mutating func consumeDecoded(_ bytes: Data, onFrame: (Data, [String: Any]) throws -> Void) throws {
        guard !failed else { throw HolyHostLinkWireError.failedDecoder }
        do {
            var start = bytes.startIndex
            while start < bytes.endIndex {
                let newline = bytes[start...].firstIndex(of: 10)
                let end = newline ?? bytes.endIndex
                let count = bytes.distance(from: start, to: end)
                guard count <= limits.frameBytes - pending.count else {
                    throw HolyHostLinkWireError.frameTooLarge
                }
                pending.append(contentsOf: bytes[start..<end])
                guard let newline else { break }
                let parsed = try Self.object(pending, limits: limits)
                try onFrame(pending, parsed)
                pending.removeAll(keepingCapacity: true)
                start = bytes.index(after: newline)
            }
        } catch {
            failed = true
            pending.removeAll()
            throw error
        }
    }

    mutating func finish() throws {
        guard !failed else { throw HolyHostLinkWireError.failedDecoder }
        guard pending.isEmpty else {
            failed = true
            pending.removeAll()
            throw HolyHostLinkWireError.truncatedFrame
        }
    }

    static func object(_ data: Data, limits: HolyHostLinkWireLimits) throws -> [String: Any] {
        guard data.count <= limits.frameBytes else { throw HolyHostLinkWireError.frameTooLarge }
        // Validate UTF-8 and depth/duplicate keys before Foundation allocates a
        // recursively decoded object. Foundation alone silently accepts duplicates.
        guard String(data: data, encoding: .utf8) != nil else { throw HolyHostLinkWireError.invalidJSON }
        var scanner = JSONBoundaryScanner(bytes: Array(data), depthLimit: limits.jsonDepth)
        try scanner.scan()
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HolyHostLinkWireError.invalidJSON
        }
        try finiteNumbers(object)
        return object
    }

    private static func finiteNumbers(_ value: Any) throws {
        if let number = value as? NSNumber, !number.doubleValue.isFinite {
            throw HolyHostLinkWireError.invalidJSON
        } else if let object = value as? [String: Any] {
            for member in object.values { try finiteNumbers(member) }
        } else if let array = value as? [Any] {
            for member in array { try finiteNumbers(member) }
        }
    }
}

private struct JSONBoundaryScanner {
    let bytes: [UInt8]
    let depthLimit: Int
    var position = 0

    mutating func scan() throws {
        try value(depth: 0)
        whitespace()
        guard position == bytes.count else { throw HolyHostLinkWireError.invalidJSON }
    }

    mutating func whitespace() {
        while position < bytes.count && [9, 10, 13, 32].contains(bytes[position]) { position += 1 }
    }

    mutating func take(_ byte: UInt8) -> Bool {
        whitespace()
        guard position < bytes.count, bytes[position] == byte else { return false }
        position += 1
        return true
    }

    mutating func string() throws -> String {
        whitespace()
        let start = position
        guard take(34) else { throw HolyHostLinkWireError.invalidJSON }
        while position < bytes.count {
            let byte = bytes[position]
            position += 1
            if byte == 92 {
                guard position < bytes.count else { throw HolyHostLinkWireError.invalidJSON }
                position += 1
            } else if byte == 34 {
                let data = Data(bytes[start..<position])
                guard let text = try? JSONDecoder().decode(String.self, from: data) else {
                    throw HolyHostLinkWireError.invalidJSON
                }
                return text
            }
        }
        throw HolyHostLinkWireError.invalidJSON
    }

    mutating func value(depth: Int) throws {
        whitespace()
        guard position < bytes.count else { throw HolyHostLinkWireError.invalidJSON }
        switch bytes[position] {
        case 123, 91:
            guard depth < depthLimit else { throw HolyHostLinkWireError.nestingTooDeep }
            let object = bytes[position] == 123
            position += 1
            let close: UInt8 = object ? 125 : 93
            if take(close) { return }
            var keys = Set<String>()
            while true {
                if object {
                    let key = try string()
                    guard keys.insert(key).inserted else { throw HolyHostLinkWireError.duplicateKey }
                    guard take(58) else { throw HolyHostLinkWireError.invalidJSON }
                }
                try value(depth: depth + 1)
                if take(close) { return }
                guard take(44) else { throw HolyHostLinkWireError.invalidJSON }
            }
        case 34:
            _ = try string()
        default:
            let start = position
            while position < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[position]) {
                position += 1
            }
            guard position > start else { throw HolyHostLinkWireError.invalidJSON }
            // Foundation below validates scalar grammar and finite numbers.
        }
    }
}

/// Snapshot rows are retained as JSON data, so they can cross actor boundaries
/// without sharing Foundation's untyped mutable containers. Consumer models are
/// decoded only after this transaction validates its scope and completion.
struct HolyHostLinkSnapshot: Sendable {
    struct Coverage: Sendable {
        let serverEpoch: String?
        let status: String
        let reason: String?
        var isComplete: Bool { status == "complete" && serverEpoch != nil }
    }
    let snapshotID: String
    let identity: HolyHostLinkIdentity
    let startedAtNanoseconds: String
    let finishedAtNanoseconds: String
    let rows: [Data]
    let coverage: [String: Coverage]
}

struct HolyHostLinkSnapshotAssembler {
    private struct RowKey: Hashable {
        let socket: String
        let epoch: String
        let session: String
        let pane: String
    }
    private struct DeltaBase {
        let snapshotID: String
        let scopes: [String: (epoch: String, rows: [(key: RowKey, data: Data)])]
    }
    private struct Pending {
        let id: String
        let scopes: Set<String>
        let startedAt: String
        let isDelta: Bool
        var rows: [(key: RowKey, data: Data)] = []
        var keys = Set<RowKey>()
        var removedKeys = Set<RowKey>()
        var epochs: [String: String] = [:]
        var chunks = 0
        var hash = SHA256()
        var rowParts = Data()
        var nextPart = 0
    }
    private let identity: HolyHostLinkIdentity
    private let limits: HolyHostLinkWireLimits
    private var pending: Pending?
    private var deltaBase: DeltaBase?
    private(set) var committed: HolyHostLinkSnapshot?
    private(set) var latestObservation: HolyHostLinkSnapshot?
    private(set) var latestReceivedRows: [Data] = []
    private(set) var isStale = true

    var deltaBaseSnapshotID: String? { deltaBase?.snapshotID }

    init(identity: HolyHostLinkIdentity, limits: HolyHostLinkWireLimits) {
        self.identity = identity
        self.limits = limits
    }

    /// Coverage alone is insufficient: a previously complete snapshot loses
    /// deletion authority on interruption or while its replacement is pending.
    func permitsAbsence(socket: String, serverEpoch: String) -> Bool {
        guard !isStale, let scope = committed?.coverage[socket] else { return false }
        return scope.isComplete && scope.serverEpoch == serverEpoch
    }

    /// EOF, cancellation or timeout retains committed rows and revokes authority.
    mutating func interrupted() {
        pending = nil
        latestObservation = nil
        latestReceivedRows = []
        isStale = true
    }

    mutating func consume(_ raw: Data, parsed: [String: Any]? = nil) throws {
        do { try apply(raw, parsed: parsed) } catch { interrupted(); throw error }
    }

    private mutating func apply(_ raw: Data, parsed: [String: Any]? = nil) throws {
        let frame = try parsed ?? HolyHostLinkFrameDecoder.object(raw, limits: limits)
        try identity.validate(frame)
        let id = try text(frame, "snapshot_id")
        switch frame["kind"] as? String {
        case "snapshot_begin":
            let mode = frame["mode"] as? String
            let isDelta: Bool
            if mode == nil || mode == "full" {
                guard frame["base_snapshot_id"] == nil else { throw HolyHostLinkWireError.invalidSnapshot }
                isDelta = false
            } else if mode == "delta" {
                guard let baseID = frame["base_snapshot_id"] as? String, !baseID.isEmpty,
                      deltaBase?.snapshotID == baseID else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
                isDelta = true
            } else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            guard pending == nil, frame["component"] as? String == "inventory",
                  frame["schema"] as? String == "inventory.v1",
                  let startedAt = frame["started_at_ns"] as? String,
                  HolyHostLinkIdentity.isCounter(startedAt),
                  let scopes = frame["scopes"] as? [String], !scopes.isEmpty,
                  scopes.allSatisfy({ !$0.isEmpty }), Set(scopes).count == scopes.count else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            pending = Pending(id: id, scopes: Set(scopes), startedAt: startedAt, isDelta: isDelta)
            latestObservation = nil
            latestReceivedRows = []
            isStale = true
        case "snapshot_chunk", "snapshot_row_part":
            guard var current = pending, current.id == id,
                  frame["index"] as? String == String(current.chunks) else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            // Remove the stored copy before appending, avoiding a growing COW
            // copy of the fleet on every chunk. Failure discards this candidate.
            pending = nil
            let rows: [[String: Any]]
            if frame["kind"] as? String == "snapshot_row_part" {
                guard frame["part"] as? String == String(current.nextPart),
                      let encoded = frame["data"] as? String,
                      let part = Data(base64Encoded: encoded), !part.isEmpty,
                      let final = frame["final"] as? NSNumber,
                      CFGetTypeID(final) == CFBooleanGetTypeID() else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
                current.rowParts.append(part)
                current.nextPart += 1
                if final.boolValue {
                    // A row may span bounded frames. Its retained bytes are
                    // inventory data, not a new total-result or fleet ceiling.
                    let rowLimits = try HolyHostLinkWireLimits(
                        frameBytes: current.rowParts.count, jsonDepth: limits.jsonDepth
                    )
                    rows = [try HolyHostLinkFrameDecoder.object(current.rowParts, limits: rowLimits)]
                    current.rowParts = Data()
                    current.nextPart = 0
                } else {
                    rows = []
                }
            } else {
                guard current.nextPart == 0, let values = frame["rows"] as? [[String: Any]], !values.isEmpty else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
                rows = values
            }
            for row in rows {
                let socket = try text(row, "socket_id")
                let epoch = try text(row, "server_epoch")
                let key = RowKey(socket: socket, epoch: epoch,
                                 session: try text(row, "session_id"), pane: try text(row, "pane_id"))
                guard current.scopes.contains(socket), !current.removedKeys.contains(key),
                      current.keys.insert(key).inserted,
                      current.epochs[socket] == nil || current.epochs[socket] == epoch else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
                current.epochs[socket] = epoch
                current.rows.append((key: key, data: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])))
            }
            current.hash.update(data: raw)
            current.hash.update(data: Data([10]))
            current.chunks += 1
            pending = current
        case "snapshot_removed":
            guard var current = pending, current.id == id, current.isDelta, current.nextPart == 0,
                  frame["index"] as? String == String(current.chunks),
                  let items = frame["removed"] as? [String], !items.isEmpty else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            pending = nil
            for item in items {
                let parts = item.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty }) else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
                let socket = parts[0], epoch = parts[1], session = parts[2], pane = parts[3]
                let key = RowKey(socket: socket, epoch: epoch, session: session, pane: pane)
                guard current.scopes.contains(socket), !current.keys.contains(key),
                      current.removedKeys.insert(key).inserted,
                      current.epochs[socket] == nil || current.epochs[socket] == epoch else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
                current.epochs[socket] = epoch
            }
            current.hash.update(data: raw)
            current.hash.update(data: Data([10]))
            current.chunks += 1
            pending = current
        case "snapshot_end":
            guard let current = pending, current.id == id, current.nextPart == 0,
                  let finishedAt = frame["finished_at_ns"] as? String,
                  HolyHostLinkIdentity.isCounter(finishedAt),
                  finishedAt.count > current.startedAt.count
                    || (finishedAt.count == current.startedAt.count && finishedAt >= current.startedAt),
                  frame["chunks"] as? String == String(current.chunks),
                  frame["rows"] as? String == String(current.rows.count),
                  (!current.isDelta && frame["removed"] == nil)
                    || (current.isDelta && frame["removed"] as? String == String(current.removedKeys.count)),
                  frame["sha256"] as? String == current.hash.finalize().map({ String(format: "%02x", $0) }).joined(),
                  let coverageRows = frame["coverage"] as? [[String: Any]] else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            var coverage: [String: HolyHostLinkSnapshot.Coverage] = [:]
            for scope in coverageRows {
                let socket = try text(scope, "socket_id")
                let status = try text(scope, "status")
                let epoch = scope["server_epoch"] as? String
                let reason = scope["reason"] as? String
                guard current.scopes.contains(socket), coverage[socket] == nil,
                      ["complete", "partial", "unavailable", "identity_changed"].contains(status),
                      epoch == nil || epoch?.isEmpty == false,
                      status != "complete" || epoch != nil,
                      status == "complete" || reason?.isEmpty == false,
                      current.epochs[socket] == nil || current.epochs[socket] == epoch else {
                    throw HolyHostLinkWireError.invalidSnapshot
                }
                coverage[socket] = .init(serverEpoch: epoch, status: status, reason: reason)
            }
            guard Set(coverage.keys) == current.scopes else { throw HolyHostLinkWireError.invalidSnapshot }
            var byScope: [String: [(key: RowKey, data: Data)]] = [:]
            for entry in current.rows { byScope[entry.key.socket, default: []].append(entry) }
            let resolvedByScope: [String: [(key: RowKey, data: Data)]]
            if current.isDelta {
                guard let base = deltaBase else { throw HolyHostLinkWireError.invalidSnapshot }
                for removed in current.removedKeys {
                    guard let cov = coverage[removed.socket], cov.isComplete,
                          cov.serverEpoch == removed.epoch,
                          base.scopes[removed.socket]?.epoch == removed.epoch else {
                        throw HolyHostLinkWireError.invalidSnapshot
                    }
                }
                var merged: [String: [(key: RowKey, data: Data)]] = [:]
                for scope in current.scopes {
                    let incoming = byScope[scope] ?? []
                    if let cov = coverage[scope], cov.isComplete,
                       let baseScope = base.scopes[scope], baseScope.epoch == cov.serverEpoch {
                        let incomingMap = Dictionary(uniqueKeysWithValues: incoming.map { ($0.key, $0.data) })
                        var baseKeys = Set<RowKey>()
                        var rowsForScope: [(key: RowKey, data: Data)] = []
                        rowsForScope.reserveCapacity(baseScope.rows.count + incoming.count)
                        for item in baseScope.rows {
                            baseKeys.insert(item.key)
                            if current.removedKeys.contains(item.key) { continue }
                            rowsForScope.append((key: item.key, data: incomingMap[item.key] ?? item.data))
                        }
                        for item in incoming where !baseKeys.contains(item.key) {
                            rowsForScope.append(item)
                        }
                        merged[scope] = rowsForScope
                    } else {
                        merged[scope] = incoming
                    }
                }
                resolvedByScope = merged
            } else {
                resolvedByScope = byScope
            }
            var finalRows: [Data] = []
            var nextBaseScopes: [String: (epoch: String, rows: [(key: RowKey, data: Data)])] = [:]
            for scope in current.scopes.sorted() {
                let scopeRows = resolvedByScope[scope] ?? []
                finalRows.append(contentsOf: scopeRows.map(\.data))
                if let cov = coverage[scope], cov.isComplete, let epoch = cov.serverEpoch {
                    nextBaseScopes[scope] = (epoch: epoch, rows: scopeRows)
                }
            }
            deltaBase = nextBaseScopes.isEmpty ? nil : DeltaBase(snapshotID: id, scopes: nextBaseScopes)
            latestReceivedRows = current.rows.map(\.data)
            let observation = HolyHostLinkSnapshot(
                snapshotID: id, identity: identity,
                startedAtNanoseconds: current.startedAt, finishedAtNanoseconds: finishedAt,
                rows: finalRows, coverage: coverage
            )
            latestObservation = observation
            // Partial observations are available for scoped presentation, but
            // never replace the last complete inventory with missing rows.
            let complete = coverage.values.allSatisfy(\.isComplete)
            if complete { committed = observation }
            pending = nil
            isStale = !complete
        default:
            throw HolyHostLinkWireError.invalidSnapshot
        }
    }

    private func text(_ object: [String: Any], _ name: String) throws -> String {
        guard let value = object[name] as? String, !value.isEmpty else {
            throw HolyHostLinkWireError.invalidSnapshot
        }
        return value
    }
}
