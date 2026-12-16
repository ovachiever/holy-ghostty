import CryptoKit
import Foundation
import SQLite3

// MARK: - Pin, state, receipt

/// The exact source every phase of one import reads: a private, consistent
/// copy of the agent-sessions index, named by its SHA-256.
struct HolyArchivePredecessorPin: Codable, Equatable, Sendable {
    let sourcePath: String
    let sourceBytes: Int64
    let sourceModifiedAt: Double
    let sourceWALBytes: Int64
    let sourceWALModifiedAt: Double?
    /// How the predecessor was read while the copy was taken.
    let sourceAccess: HolyArchivePredecessorDatabase.Access
    let snapshotPath: String
    let snapshotBytes: Int64
    let snapshotSHA256: String
    let pinnedAt: Double
    let schemaVersion: Int64
    /// Rows in every table of the snapshot, by table name.
    let inventory: [String: Int64]

    /// True while the predecessor's files are byte-for-byte the size and age
    /// they had when this pin was taken.
    func matches(_ fingerprint: HolyArchivePredecessorFingerprint) -> Bool {
        sourcePath == fingerprint.path && sourceBytes == fingerprint.bytes
            && sourceModifiedAt == fingerprint.modifiedAt && sourceWALBytes == fingerprint.walBytes
            && sourceWALModifiedAt == fingerprint.walModifiedAt
    }
}

struct HolyArchivePredecessorFingerprint: Equatable, Sendable {
    let path: String
    let bytes: Int64
    let modifiedAt: Double
    let walBytes: Int64
    let walModifiedAt: Double?

    init(url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        path = url.path
        bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        modifiedAt = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let wal = try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")
        walBytes = (wal?[.size] as? NSNumber)?.int64Value ?? 0
        walModifiedAt = (wal?[.modificationDate] as? Date)?.timeIntervalSince1970
    }
}

struct HolyArchiveAgentSessionsImportState: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case importing
        case complete
        case incomplete
    }

    enum Phase: String, Codable, Sendable, CaseIterable {
        case sessions
        case parentLinks
        case summaries
        case annotations
        case chats
        case searchHistory
        case reconciling
    }

    var algorithm: Int
    var status: Status
    var pin: HolyArchivePredecessorPin
    var phase: Phase
    /// The last predecessor rowid of `phase` whose work is committed.
    var cursor: Int64
    var written: HolyArchiveAgentSessionsImportReceipt.Written
    /// Set when a finished run left work a fresh run can still do.
    var retryOnNextTrigger: Bool
    var startedAt: Double
    var updatedAt: Double
}

struct HolyArchiveAgentSessionsImportReceipt: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        /// No agent-sessions index exists on this Mac.
        case sourceAbsent
        /// Every predecessor row is reconciled against the Archive.
        case complete
        /// The run finished and named rows it could not reconcile.
        case incomplete
        /// The run stopped part way; the stored cursor resumes it.
        case paused
        /// The run could not proceed at all.
        case failed
    }

    /// Rows this import wrote, across every resumed leg of one run.
    struct Written: Codable, Equatable, Sendable {
        var sessions = 0
        var messages = 0
        var chunks = 0
        var embeddingsKept = 0
        var chunksWithoutEmbedding = 0
        /// Retained-text sessions: one beside each conversation Holy indexed
        /// itself whose predecessor messages it does not provably hold.
        var textSessions = 0
        var textMessages = 0
        /// Sessions the predecessor held whose transcript was still on disk:
        /// indexed from it by the provider, not imported as retained copies.
        var sessionsIndexedFromTranscript = 0
        var parentLinks = 0
        var summaries = 0
        var annotations = 0
        var chats = 0
        var chatMessages = 0
        var searchHistory = 0

        var total: Int {
            sessions + messages + textSessions + textMessages + chunks + parentLinks + summaries
                + annotations + chats + chatMessages + searchHistory
        }
    }

    /// One harness and parent/child class of predecessor sessions. Every
    /// session and every stored message row lands in exactly one bucket.
    struct Denominator: Codable, Equatable, Sendable {
        var sourceSessions = 0
        var sourceMessageRows = 0
        var sourceEmptyMessageRows = 0

        /// Holy holds no session of its own: the whole conversation is retained.
        var sessionsRetainedExact = 0
        /// Holy's own messages hold every predecessor message, byte for byte.
        var sessionsNativeIdentical = 0
        /// The same, and Holy holds more messages than the predecessor did.
        var sessionsNativeSuperset = 0
        /// The same, with at least one message held inside a longer one.
        var sessionsNativeContains = 0
        /// Holy's own messages do not hold everything; the rest is stored
        /// word for word in a retained-text session beside the conversation.
        var sessionsWithStoredText = 0
        var sessionsUnresolved = 0

        var messagesRetainedExact = 0
        var messagesNativeIdentical = 0
        var messagesNativeContains = 0
        var messagesEmptyOmittedByNative = 0
        var messagesStoredBesideNative = 0
        var messagesUnresolved = 0
        /// Messages Holy holds that the predecessor never stored.
        var nativeOnlyMessages = 0

        var sessionsAccounted: Int {
            sessionsRetainedExact + sessionsNativeIdentical + sessionsNativeSuperset
                + sessionsNativeContains + sessionsWithStoredText + sessionsUnresolved
        }

        var messagesAccounted: Int {
            messagesRetainedExact + messagesNativeIdentical + messagesNativeContains
                + messagesEmptyOmittedByNative + messagesStoredBesideNative + messagesUnresolved
        }
    }

    struct Durable: Codable, Equatable, Sendable {
        var source = 0
        var present = 0
        var nativeDiffers = 0
        var unresolved = 0
    }

    struct Reconciliation: Codable, Equatable, Sendable {
        /// Keyed `<harness>/main` and `<harness>/child`.
        var denominators: [String: Denominator] = [:]
        /// SHA-256 over every row the import stores, as the pin holds it:
        /// each retained conversation's ordered rows and each retained-text
        /// session's rows.
        var retainedSourceDigest = ""
        /// The same computation over the rows the Archive stores.
        var retainedTargetDigest = ""
        var summaries = Durable()
        var annotations = Durable()
        var chats = Durable()
        var chatMessages = Durable()
        var searchHistory = Durable()
        var parentLinks = Durable()

        var totals: Denominator {
            denominators.values.reduce(into: Denominator()) { total, part in
                total.sourceSessions += part.sourceSessions
                total.sourceMessageRows += part.sourceMessageRows
                total.sourceEmptyMessageRows += part.sourceEmptyMessageRows
                total.sessionsRetainedExact += part.sessionsRetainedExact
                total.sessionsNativeIdentical += part.sessionsNativeIdentical
                total.sessionsNativeSuperset += part.sessionsNativeSuperset
                total.sessionsNativeContains += part.sessionsNativeContains
                total.sessionsWithStoredText += part.sessionsWithStoredText
                total.sessionsUnresolved += part.sessionsUnresolved
                total.messagesRetainedExact += part.messagesRetainedExact
                total.messagesNativeIdentical += part.messagesNativeIdentical
                total.messagesNativeContains += part.messagesNativeContains
                total.messagesEmptyOmittedByNative += part.messagesEmptyOmittedByNative
                total.messagesStoredBesideNative += part.messagesStoredBesideNative
                total.messagesUnresolved += part.messagesUnresolved
                total.nativeOnlyMessages += part.nativeOnlyMessages
            }
        }
    }

    /// A row the import could not reconcile. Any issue keeps the import from
    /// being recorded complete.
    struct Issue: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case unsupportedSchema
            case unclassifiedTable
            case unclassifiedColumn
            case malformedRow
            case unsupportedRow
            case identityCollision
            case notImported
            case retainedMismatch
            /// Predecessor messages of a conversation Holy indexed itself
            /// that are neither held by Holy's messages nor stored beside them.
            case predecessorTextNotHeld
            case accounting

            /// A fresh run can still clear it; the others need the source
            /// or the importer to change.
            var isRetryable: Bool {
                switch self {
                case .notImported, .retainedMismatch, .predecessorTextNotHeld: true
                default: false
                }
            }
        }

        let kind: Kind
        let table: String
        let identity: String
        let detail: String
    }

    /// A difference that is fully accounted for and loses nothing: reported,
    /// never smoothed over, and not a failure.
    struct Discrepancy: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            /// Predecessor messages Holy's own messages do not hold word for
            /// word, verified stored in the conversation's retained-text session.
            case storedBesideNative
            /// Predecessor messages whose exact bytes sit inside longer
            /// messages of Holy's, in order.
            case heldByContainment
            case summaryDiffers
            case parentDiffers
            case annotationTimestampAbsent
        }

        let kind: Kind
        let identity: String
        let detail: String
    }

    var algorithm: Int
    var outcome: Outcome
    /// True when a recorded result was returned without reading or writing.
    var wasNoOp: Bool
    var pin: HolyArchivePredecessorPin?
    var startedAt: Double
    var finishedAt: Double
    var written: Written
    var reconciliation: Reconciliation?
    var issues: [Issue]
    var discrepancies: [Discrepancy]
    var detail: String?
    var elapsedSeconds: [String: Double]

    /// One line a person can act on.
    var headline: String {
        switch outcome {
        case .sourceAbsent:
            return "No agent-sessions index is present on this Mac."
        case .complete:
            let totals = reconciliation?.totals ?? .init()
            if wasNoOp {
                return "agent-sessions history is already imported (\(totals.sessionsRetainedExact) retained conversations)."
            }
            // What this run did, then what the Archive now holds.
            var done: [String] = []
            if written.sessions > 0 {
                done.append("\(written.sessions) retained conversations and \(written.messages) messages imported")
            }
            if written.sessionsIndexedFromTranscript > 0 {
                done.append("\(written.sessionsIndexedFromTranscript) indexed from transcripts their providers still hold")
            }
            if written.textSessions > 0 {
                done.append("\(written.textMessages) message(s) Holy's own transcripts do not hold word for word stored beside \(written.textSessions) conversation(s)")
            }
            let summary = done.isEmpty ? "nothing new to import" : done.joined(separator: "; ")
            return "agent-sessions history: \(summary). \(totals.sourceSessions) predecessor sessions reconciled, \(totals.sessionsRetainedExact) held as retained conversations."
        case .incomplete:
            let first = issues.first.map { " First: \($0.table) \($0.identity): \($0.detail)" } ?? ""
            return "agent-sessions history import is incomplete: \(issues.count) row(s) need attention.\(first)"
        case .paused:
            return "agent-sessions history import paused\(detail.map { " (\($0))" } ?? ""); it resumes the next time the Library opens."
        case .failed:
            return "agent-sessions history import could not run: \(detail ?? "unknown error")"
        }
    }
}

struct HolyArchiveReusableEmbedding: Equatable, Sendable {
    let vector: [Float]
    let model: String
}

// MARK: - Importer

/// Imports the conversation history the agent-sessions index retained into
/// the Archive, through the Archive's own repository and indexer.
///
/// The predecessor is read through one consistent private copy (the pin) and
/// is never written. Every phase is idempotent and advances a stored cursor,
/// so an interrupted run resumes where it stopped; the import is recorded
/// complete only after a read-only pass has reconciled every predecessor row
/// against what the Archive holds.
actor HolyArchiveAgentSessionsImporter {
    /// 2: a message counts as held only where its exact bytes, role and
    /// time are proven; everything else is stored beside the conversation.
    /// A state or receipt of another algorithm is never continued or reused.
    static let algorithm = 2
    static let stateKey = "agent_sessions_import.v2.state"
    static let receiptKey = "agent_sessions_import.v2.receipt"
    static let snapshotFilename = "agent-sessions-pin.sqlite3"
    /// The Claude provider's title rule: the first line of the first prompt,
    /// cut to this many characters.
    static let titleCharacters = 80

    /// index/database.py DEFAULT_DB_PATH.
    static var defaultSourceURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/agent-sessions/sessions.db")
    }

    static var defaultWorkingDirectory: URL {
        HolyDatabasePaths.containerDirectory.appendingPathComponent("AgentSessionsImport", isDirectory: true)
    }

    typealias Progress = @Sendable (HolyArchiveIndexProgress) async -> Void
    typealias SessionProbe = @Sendable (HolyArchiveSession) -> Bool
    typealias PathProbe = @Sendable (String) -> Bool

    private struct Interruption: Error {
        let detail: String
    }

    private struct SourceSession {
        let rowID: Int64
        let id: String
        let harness: String
        let projectPath: String?
        let projectName: String?
        let createdAt: Date
        let modifiedAt: Date?
        let isChild: Bool
        let parentID: String?
        let childType: String?
        let firstPromptPreview: String?
        let lastResponsePreview: String?
        let filePath: String?
        let fileMTime: Date?
        let indexedAt: Date?

        var identity: String { "\(harness):\(id)" }
        var bucket: String { "\(harness)/\(isChild ? "child" : "main")" }
    }

    private enum SourceRow {
        case session(SourceSession)
        case malformed(rowID: Int64, identity: String, detail: String)

        var rowID: Int64 {
            switch self {
            case let .session(session): session.rowID
            case let .malformed(rowID, _, _): rowID
            }
        }
    }

    private struct SourceMessages {
        var rows: [String: [HolyArchivePredecessorMessage]] = [:]
        var failures: [String: String] = [:]
        var rowCounts: [String: Int] = [:]
        var emptyCounts: [String: Int] = [:]
    }

    /// One session as each store holds it, with the retained-text session
    /// the Archive keeps beside it, if any.
    private struct SessionPair {
        let source: SourceSession
        let predecessor: [HolyArchivePredecessorMessage]
        let target: HolyArchiveSession?
        let stored: [HolyArchiveMessage]
        var text: HolyArchiveSession?
        var textStored: [HolyArchiveMessage] = []
    }

    /// What the Archive holds for one page of predecessor session ids.
    private struct StoredPage {
        let targets: [String: HolyArchiveSession]
        let stored: [String: [HolyArchiveMessage]]
        let texts: [String: HolyArchiveSession]
        let textStored: [String: [HolyArchiveMessage]]

        func pair(_ session: SourceSession, predecessor: [HolyArchivePredecessorMessage]) -> SessionPair {
            let textID = HolyArchiveOrigin.retainedTextSessionID(for: session.id)
            return .init(
                source: session,
                predecessor: predecessor,
                target: targets[session.id],
                stored: stored[session.id] ?? [],
                text: texts[textID],
                textStored: textStored[textID] ?? []
            )
        }
    }

    private func storedPage(ids: [String]) throws -> StoredPage {
        let targets = Dictionary(
            try repository.sessions(ids: ids).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let texts = Dictionary(
            try repository.sessions(ids: ids.map(HolyArchiveOrigin.retainedTextSessionID)).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return .init(
            targets: targets,
            stored: try repository.messages(sessionIDs: Array(targets.keys)),
            texts: texts,
            textStored: try repository.messages(sessionIDs: Array(texts.keys))
        )
    }

    /// The two running hashes over every retained session.
    private struct RetainedCorpus {
        var source = SHA256()
        var target = SHA256()
    }

    private let sourceURL: URL?
    private let repository: HolyArchiveRepository
    private let indexer: HolyArchiveIndexer
    private let workingDirectory: URL
    private let pacer: HolyArchiveWritePacer
    private let homeDirectory: URL
    private let nativeSourceAvailable: SessionProbe
    private let transcriptExists: PathProbe
    private let registry: HolyArchiveProviderRegistry

    init(
        sourceURL: URL?,
        repository: HolyArchiveRepository,
        indexer: HolyArchiveIndexer,
        workingDirectory: URL,
        registry: HolyArchiveProviderRegistry,
        pacer: HolyArchiveWritePacer = .init(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        nativeSourceAvailable: SessionProbe? = nil,
        transcriptExists: @escaping PathProbe = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.sourceURL = sourceURL
        self.repository = repository
        self.indexer = indexer
        self.workingDirectory = workingDirectory
        self.registry = registry
        self.pacer = pacer
        self.homeDirectory = homeDirectory
        self.nativeSourceAvailable = nativeSourceAvailable ?? Self.nativeSourceProbe(registry: registry)
        self.transcriptExists = transcriptExists
    }

    /// True while a provider can still hand native indexing this session:
    /// its transcript file, or its row in a provider database, is present
    /// and parses to the same session. A store that merely exists proves
    /// nothing about one conversation in it (Cursor dates every session by
    /// its one database), so the session itself is read.
    static func nativeSourceProbe(registry: HolyArchiveProviderRegistry) -> SessionProbe {
        { session in
            guard let provider = registry.provider(for: session.harness), !session.rawPath.isEmpty else {
                return false
            }
            let url = URL(fileURLWithPath: session.rawPath)
            guard (try? provider.modificationDate(for: url)) != nil,
                  let parsed = try? provider.parseSession(at: url) else { return false }
            return parsed.0.id == session.id
        }
    }

    func storedReceipt() -> HolyArchiveAgentSessionsImportReceipt? {
        guard let json = try? repository.indexMeta(key: Self.receiptKey),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HolyArchiveAgentSessionsImportReceipt.self, from: data)
    }

    func storedState() -> HolyArchiveAgentSessionsImportState? {
        guard let json = try? repository.indexMeta(key: Self.stateKey),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HolyArchiveAgentSessionsImportState.self, from: data)
    }

    /// Runs the import, resumes an interrupted one, or reports the recorded
    /// result. `force` takes a fresh pin and re-checks every row even after a
    /// completed import; it still writes nothing the Archive already holds.
    /// `stopAfterSessions` ends the run after that many sessions exactly as a
    /// quit would, leaving the stored cursor for the next call.
    func importIfNeeded(
        force: Bool = false,
        stopAfterSessions: Int? = nil,
        progress: Progress? = nil
    ) async -> HolyArchiveAgentSessionsImportReceipt {
        let started = Date()
        guard let sourceURL, FileManager.default.fileExists(atPath: sourceURL.path) else {
            return Self.receipt(.sourceAbsent, started: started)
        }
        var written = HolyArchiveAgentSessionsImportReceipt.Written()
        var pin: HolyArchivePredecessorPin?
        do {
            let fingerprint = try HolyArchivePredecessorFingerprint(url: sourceURL)
            let stored = storedState().flatMap { $0.algorithm == Self.algorithm ? $0 : nil }
            if let stored, !force, var recorded = storedReceipt() {
                let settled = stored.status == .complete
                    || (stored.status == .incomplete && !stored.retryOnNextTrigger && stored.pin.matches(fingerprint))
                if settled {
                    recorded.wasNoOp = true
                    return recorded
                }
            }

            var state: HolyArchiveAgentSessionsImportState
            if let stored, !force, stored.status == .importing, snapshotIsIntact(stored.pin) {
                state = stored
            } else {
                await progress?(.init(
                    phase: .migrating, completed: 0, total: 0,
                    detail: "agent-sessions history: pinning a consistent copy of the index"
                ))
                let fresh = try takePin(sourceURL: sourceURL, fingerprint: fingerprint)
                state = .init(
                    algorithm: Self.algorithm, status: .importing, pin: fresh, phase: .sessions, cursor: 0,
                    written: .init(), retryOnNextTrigger: false,
                    startedAt: started.timeIntervalSince1970, updatedAt: started.timeIntervalSince1970
                )
                try save(state)
            }
            pin = state.pin
            written = state.written

            let snapshot = try HolyArchivePredecessorDatabase(url: URL(fileURLWithPath: state.pin.snapshotPath))
            var elapsed: [String: Double] = [:]
            var issues = try schemaIssues(snapshot, pin: state.pin)
            let schemaIsReadable = !issues.contains { $0.kind == .unsupportedSchema }
            var reconciliation: HolyArchiveAgentSessionsImportReceipt.Reconciliation?
            var discrepancies: [HolyArchiveAgentSessionsImportReceipt.Discrepancy] = []

            if schemaIsReadable {
                let layout = try SourceLayout(snapshot)
                var run = Run(stopAfterSessions: stopAfterSessions)
                for phase in HolyArchiveAgentSessionsImportState.Phase.allCases where phase != .reconciling {
                    guard phase.order >= state.phase.order else { continue }
                    if state.phase != phase {
                        state.phase = phase
                        state.cursor = 0
                    }
                    let phaseStarted = Date()
                    switch phase {
                    case .sessions:
                        try await importSessions(snapshot, layout: layout, state: &state, run: &run, progress: progress)
                    case .parentLinks:
                        try await importParentLinks(snapshot, state: &state)
                    case .summaries:
                        try await importSummaries(snapshot, layout: layout, state: &state)
                    case .annotations:
                        try await importAnnotations(snapshot, layout: layout, state: &state)
                    case .chats:
                        try await importChats(snapshot, layout: layout, state: &state)
                    case .searchHistory:
                        try await importSearchHistory(snapshot, layout: layout, state: &state)
                    case .reconciling:
                        break
                    }
                    elapsed[phase.rawValue] = Date().timeIntervalSince(phaseStarted)
                    try save(state)
                }
                written = state.written
                if state.written.total > 0 {
                    _ = try repository.replaceProjectStats()
                }
                state.phase = .reconciling
                state.cursor = 0
                try save(state)

                let reconcileStarted = Date()
                let outcome = try await reconcile(snapshot, layout: layout, pin: state.pin, progress: progress)
                elapsed[HolyArchiveAgentSessionsImportState.Phase.reconciling.rawValue]
                    = Date().timeIntervalSince(reconcileStarted)
                reconciliation = outcome.reconciliation
                issues += outcome.issues
                discrepancies = outcome.discrepancies
            }

            let complete = issues.isEmpty
            state.status = complete ? .complete : .incomplete
            state.retryOnNextTrigger = issues.contains { $0.kind.isRetryable }
            let receipt = HolyArchiveAgentSessionsImportReceipt(
                algorithm: Self.algorithm,
                outcome: complete ? .complete : .incomplete,
                wasNoOp: false,
                pin: state.pin,
                startedAt: state.startedAt,
                finishedAt: Date().timeIntervalSince1970,
                written: state.written,
                reconciliation: reconciliation,
                issues: issues,
                discrepancies: discrepancies,
                detail: nil,
                elapsedSeconds: elapsed
            )
            try save(receipt)
            try save(state)
            try? repository.checkpointWAL()
            removeSnapshot()
            return receipt
        } catch let interruption as Interruption {
            return Self.receipt(
                .paused, started: started, pin: pin, written: storedState()?.written ?? written,
                detail: interruption.detail
            )
        } catch is CancellationError {
            return Self.receipt(
                .paused, started: started, pin: pin, written: storedState()?.written ?? written,
                detail: "the task was cancelled"
            )
        } catch {
            return Self.receipt(
                .failed, started: started, pin: pin, written: storedState()?.written ?? written,
                detail: error.localizedDescription
            )
        }
    }

    // MARK: Pin

    private var snapshotURL: URL {
        workingDirectory.appendingPathComponent(Self.snapshotFilename, isDirectory: false)
    }

    private func snapshotIsIntact(_ pin: HolyArchivePredecessorPin) -> Bool {
        let url = URL(fileURLWithPath: pin.snapshotPath)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.size] as? NSNumber)?.int64Value == pin.snapshotBytes,
              let digest = try? HolyArchivePredecessorDigest.sha256(ofFileAt: url) else { return false }
        return digest == pin.snapshotSHA256
    }

    private func takePin(
        sourceURL: URL,
        fingerprint: HolyArchivePredecessorFingerprint
    ) throws -> HolyArchivePredecessorPin {
        let manager = FileManager.default
        try manager.createDirectory(
            at: workingDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        removeSnapshot()
        let needed = fingerprint.bytes + fingerprint.walBytes
        let values = try workingDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values.volumeAvailableCapacityForImportantUsage, available < needed {
            throw HolyArchivePredecessorError.snapshot(
                "a consistent copy needs \(needed) bytes free and the volume has \(available)"
            )
        }
        let access: HolyArchivePredecessorDatabase.Access
        do {
            let source = try HolyArchivePredecessorDatabase(url: sourceURL)
            try source.snapshot(to: snapshotURL) { Task.isCancelled }
            access = source.access
            // An immutable read takes no lock. The copy is consistent only
            // if nothing wrote the file, or started a log, while it ran.
            if access == .immutable, try HolyArchivePredecessorFingerprint(url: sourceURL) != fingerprint {
                throw HolyArchivePredecessorError.snapshot(
                    "the index was written while it was being copied; the next run pins it again"
                )
            }
        } catch {
            removeSnapshot()
            throw error
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshotURL.path)
        let snapshot = try HolyArchivePredecessorDatabase(url: snapshotURL)
        var inventory: [String: Int64] = [:]
        for table in try snapshot.tableNames() {
            inventory[table] = try snapshot.scalarInt64(
                "SELECT COUNT(*) FROM \(HolyArchivePredecessorDatabase.quoted(table));"
            )
        }
        let version = inventory["schema_meta"] == nil
            ? 0
            : try snapshot.scalarInt64("SELECT COALESCE(MAX(version), 0) FROM schema_meta;")
        let attributes = try manager.attributesOfItem(atPath: snapshotURL.path)
        return .init(
            sourcePath: fingerprint.path,
            sourceBytes: fingerprint.bytes,
            sourceModifiedAt: fingerprint.modifiedAt,
            sourceWALBytes: fingerprint.walBytes,
            sourceWALModifiedAt: fingerprint.walModifiedAt,
            sourceAccess: access,
            snapshotPath: snapshotURL.path,
            snapshotBytes: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            snapshotSHA256: try HolyArchivePredecessorDigest.sha256(ofFileAt: snapshotURL),
            pinnedAt: Date().timeIntervalSince1970,
            schemaVersion: version,
            inventory: inventory
        )
    }

    private func removeSnapshot() {
        let manager = FileManager.default
        for suffix in ["", "-journal", "-wal", "-shm"] {
            try? manager.removeItem(atPath: snapshotURL.path + suffix)
        }
    }

    /// Tables and columns are checked before the first write. A predecessor
    /// newer than this importer, or one missing a column the import reads,
    /// stops here; a table or column nobody classified is named, never
    /// dropped on the floor.
    private func schemaIssues(
        _ snapshot: HolyArchivePredecessorDatabase,
        pin: HolyArchivePredecessorPin
    ) throws -> [HolyArchiveAgentSessionsImportReceipt.Issue] {
        var issues: [HolyArchiveAgentSessionsImportReceipt.Issue] = []
        if pin.schemaVersion > HolyArchivePredecessorSchema.supportedVersion {
            issues.append(.init(
                kind: .unsupportedSchema, table: "schema_meta", identity: "version \(pin.schemaVersion)",
                detail: "This build reads agent-sessions schema versions up to \(HolyArchivePredecessorSchema.supportedVersion). Nothing was imported."
            ))
        }
        for table in pin.inventory.keys.sorted()
        where HolyArchivePredecessorSchema.disposition(of: table) == nil {
            issues.append(.init(
                kind: .unclassifiedTable, table: table, identity: "\(pin.inventory[table] ?? 0) row(s)",
                detail: "This table has no migration or reconstruction disposition, so its contents were not imported."
            ))
        }
        for table in HolyArchivePredecessorSchema.tables where pin.inventory[table.name] != nil {
            let present = Set(try snapshot.columns(of: table.name))
            for column in table.required.subtracting(present).sorted() {
                issues.append(.init(
                    kind: .unsupportedSchema, table: table.name, identity: column,
                    detail: "The import reads this column and the predecessor table does not have it. Nothing was imported."
                ))
            }
            for column in present.subtracting(table.columns).sorted() {
                issues.append(.init(
                    kind: .unclassifiedColumn, table: table.name, identity: column,
                    detail: "This column has no migration disposition, so its values were not imported."
                ))
            }
        }
        for required in ["sessions", "messages"] where pin.inventory[required] == nil {
            issues.append(.init(
                kind: .unsupportedSchema, table: required, identity: "table",
                detail: "The predecessor index has no \(required) table. Nothing was imported."
            ))
        }
        return issues
    }

    /// Which optional tables and columns this predecessor carries. Older
    /// agent-sessions schemas lack annotations (before 3), chats (before 4),
    /// and `last_response_preview` (before 2).
    private struct SourceLayout {
        let tables: Set<String>
        let sessionColumns: Set<String>
        let chunkColumns: Set<String>

        init(_ snapshot: HolyArchivePredecessorDatabase) throws {
            tables = Set(try snapshot.tableNames())
            sessionColumns = Set(try snapshot.columns(of: "sessions"))
            chunkColumns = tables.contains("chunks") ? Set(try snapshot.columns(of: "chunks")) : []
        }

        func has(_ table: String) -> Bool { tables.contains(table) }

        func sessionColumn(_ name: String) -> String {
            sessionColumns.contains(name) ? name : "NULL"
        }

        var carriesEmbeddings: Bool {
            chunkColumns.isSuperset(of: ["session_id", "content", "embedding", "embedding_model"])
        }
    }

    private struct Run {
        let stopAfterSessions: Int?
        var sessionsSeen = 0
        var rowsSinceCheckpoint = 0
    }

    // MARK: Sessions

    private func importSessions(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        state: inout HolyArchiveAgentSessionsImportState,
        run: inout Run,
        progress: Progress?
    ) async throws {
        let total = Int(state.pin.inventory["sessions"] ?? 0)
        var completed = Int(try snapshot.scalarInt64(
            "SELECT COUNT(*) FROM sessions WHERE rowid <= ?;", [.int64(state.cursor)]
        ))
        while true {
            try Task.checkCancellation()
            let page = try sessionPage(snapshot, layout: layout, after: state.cursor)
            guard !page.isEmpty else { break }
            let sessions = page.compactMap { row -> SourceSession? in
                if case let .session(session) = row { return session }
                return nil
            }
            let ids = sessions.map(\.id)
            let source = try messages(snapshot, sessionIDs: ids)
            let held = try storedPage(ids: ids)

            for row in page {
                try Task.checkCancellation()
                if let limit = run.stopAfterSessions, run.sessionsSeen >= limit {
                    try save(state)
                    throw Interruption(detail: "stopped after \(limit) session(s)")
                }
                run.sessionsSeen += 1
                var wrote = false
                if case let .session(session) = row,
                   HolyArchiveHarness(rawValue: session.harness) != nil,
                   source.failures[session.id] == nil {
                    wrote = try await importSession(
                        held.pair(session, predecessor: source.rows[session.id] ?? []),
                        snapshot: snapshot,
                        layout: layout,
                        state: &state,
                        run: &run
                    )
                }
                state.cursor = row.rowID
                completed += 1
                if wrote { try save(state) }
            }
            try save(state)
            await progress?(.init(
                phase: .migrating, completed: completed, total: total,
                detail: "agent-sessions history: importing retained conversations"
            ))
        }
    }

    /// Returns true when the Archive was written. A session the Archive
    /// already holds identically costs no write at all.
    private func importSession(
        _ pair: SessionPair,
        snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        state: inout HolyArchiveAgentSessionsImportState,
        run: inout Run
    ) async throws -> Bool {
        let source = pair.source
        let predecessor = pair.predecessor
        guard let harness = HolyArchiveHarness(rawValue: source.harness) else { return false }
        let expected = Self.storageMessages(sessionID: source.id, predecessor: predecessor)

        var target = pair.target
        var stored = pair.stored
        var retained: HolyArchiveSession?
        if target == nil {
            let candidate = retainedSession(source, harness: harness, messages: expected, pin: state.pin)
            retained = candidate
            // A provider that can still supply this conversation indexes it
            // itself: the session is then Holy's own, resumable, and
            // reconciled below like any other session both stores hold.
            var askedProvider = false
            if let provider = registry.provider(for: harness), !candidate.rawPath.isEmpty,
               nativeSourceAvailable(candidate) {
                _ = await indexer.indexPaths(provider: provider, paths: [URL(fileURLWithPath: candidate.rawPath)])
                askedProvider = true
            }
            // Whatever put a session under this id since the page was read,
            // it is not overwritten.
            target = try repository.session(id: source.id)
            if target != nil {
                stored = try repository.messages(sessionID: source.id)
                if askedProvider { state.written.sessionsIndexedFromTranscript += 1 }
            }
        }

        guard let target else {
            let session = retained ?? retainedSession(source, harness: harness, messages: expected, pin: state.pin)
            let embeddings = try reusableEmbeddings(snapshot, layout: layout, sessionID: source.id)
            let receipt = try await indexer.publishRetained(
                session: session, messages: expected, reusableEmbeddings: embeddings
            )
            state.written.sessions += 1
            state.written.messages += receipt.messagesWritten
            state.written.chunks += receipt.chunksWritten
            state.written.embeddingsKept += receipt.embeddingsKept
            state.written.chunksWithoutEmbedding += receipt.chunksWritten - receipt.embeddingsKept
            try checkpointIfDue(rows: receipt.rowsWritten, run: &run)
            return true
        }

        // The id belongs to another harness's session: neither row is touched
        // and the reconciliation pass names the collision.
        guard target.harness == harness else { return false }

        if target.isRetainedFromAgentSessions {
            guard stored != expected else { return false }
            var session = retainedSession(source, harness: harness, messages: expected, pin: state.pin)
            session.summary = target.summary
            session.parentID = target.parentID
            let embeddings = try reusableEmbeddings(snapshot, layout: layout, sessionID: source.id)
            let receipt = try await indexer.publishRetained(
                session: session, messages: expected, reusableEmbeddings: embeddings
            )
            state.written.messages += receipt.messagesWritten
            state.written.chunks += receipt.chunksWritten
            state.written.embeddingsKept += receipt.embeddingsKept
            try checkpointIfDue(rows: receipt.rowsWritten, run: &run)
            return true
        }

        // Holy indexed this session itself, and its messages stay exactly as
        // they are. Whatever the predecessor holds that they do not provably
        // hold is stored word for word in a session of its own beside the
        // conversation. A transcript that still exists changes nothing here:
        // it proves what a provider can parse today, not that every message
        // the predecessor indexed is in it, and the next native reindex
        // rewrites the conversation but never that session.
        let alignment = HolyArchivePredecessorAligner.align(predecessor: predecessor, native: stored)
        let unheld = alignment.unheld
        guard !unheld.isEmpty else { return false }
        let expectedText = Self.storageMessages(
            sessionID: HolyArchiveOrigin.retainedTextSessionID(for: source.id),
            predecessor: unheld.map { predecessor[$0] }
        )
        if let existing = pair.text {
            // Another session owns that id. It is not overwritten, and the
            // reconciliation pass names the collision.
            guard existing.retainedTextConversationID == source.id, existing.harness == harness else { return false }
            if pair.textStored == expectedText,
               existing.extra[HolyArchiveOrigin.positions] == Self.positions(unheld) {
                return false
            }
        }
        let session = retainedTextSession(
            beside: target, positions: unheld, predecessorCount: predecessor.count,
            messages: expectedText, pin: state.pin
        )
        let receipt = try await indexer.publishRetained(session: session, messages: expectedText, reusableEmbeddings: [:])
        if pair.text == nil { state.written.textSessions += 1 }
        state.written.textMessages += receipt.messagesWritten
        state.written.chunks += receipt.chunksWritten
        state.written.chunksWithoutEmbedding += receipt.chunksWritten
        try checkpointIfDue(rows: receipt.rowsWritten, run: &run)
        return true
    }

    /// Positions in the predecessor's order, as `extra` stores them.
    static func positions(_ indices: [Int]) -> String {
        indices.map(String.init).joined(separator: ",")
    }

    /// The session that stores, word for word, the predecessor messages of a
    /// conversation Holy indexed itself and does not provably hold. It is
    /// listed as a child of that conversation, in the same project, and
    /// records where each message sat in the predecessor's order.
    private func retainedTextSession(
        beside conversation: HolyArchiveSession,
        positions: [Int],
        predecessorCount: Int,
        messages: [HolyArchiveMessage],
        pin: HolyArchivePredecessorPin
    ) -> HolyArchiveSession {
        let firstPrompt = HolyArchiveText.firstRealPrompt(in: messages)
        let lastResponse = HolyArchiveText.lastRealResponse(in: messages)
        let times = messages.compactMap(\.timestamp)
        var session = HolyArchiveSession(
            id: HolyArchiveOrigin.retainedTextSessionID(for: conversation.id),
            harness: conversation.harness,
            rawPath: "",
            projectPath: conversation.projectPath,
            projectName: conversation.projectName,
            title: HolyArchiveText.preview("agent-sessions text: \(conversation.title)", limit: Self.titleCharacters),
            firstPrompt: firstPrompt,
            lastPrompt: HolyArchiveText.lastRealPrompt(in: messages),
            lastResponse: lastResponse,
            createdAt: times.min() ?? conversation.createdAt,
            modifiedAt: times.max() ?? conversation.modifiedAt,
            isChild: true,
            childType: HolyArchiveOrigin.retainedTextChildType,
            parentID: conversation.id,
            model: nil,
            toolCalls: [],
            tokensUsed: nil,
            summary: nil,
            contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
            extra: [
                HolyArchiveOrigin.key: HolyArchiveOrigin.agentSessionsIndex,
                HolyArchiveOrigin.importedAt: HolyArchiveDate.format(Date()) ?? "",
                HolyArchiveOrigin.sourcePin: pin.snapshotSHA256,
                HolyArchiveOrigin.conversation: conversation.id,
                HolyArchiveOrigin.positions: Self.positions(positions),
                HolyArchiveOrigin.predecessorMessageCount: String(predecessorCount),
            ],
            resumeCommand: nil,
            messageCount: messages.count,
            turnCount: 0,
            fileMTime: times.max() ?? conversation.fileMTime,
            indexedAt: .now,
            autoTags: []
        )
        HolyArchiveIndexer.applyStorageDerivations(to: &session, messages: messages)
        return session
    }

    private func checkpointIfDue(rows: Int, run: inout Run) throws {
        run.rowsSinceCheckpoint += rows
        guard run.rowsSinceCheckpoint >= pacer.budget.checkpointEveryRows else { return }
        try repository.checkpointWAL()
        run.rowsSinceCheckpoint = 0
    }

    /// The predecessor's rows under the Archive's own message namespace
    /// (`<session>:message:<offset>:<provider id>`), in stored order.
    static func storageMessages(
        sessionID: String,
        predecessor: [HolyArchivePredecessorMessage]
    ) -> [HolyArchiveMessage] {
        HolyArchiveIndexer.storageMessages(
            sessionID: sessionID,
            messages: predecessor.enumerated().map { offset, message in
                .init(
                    id: message.id, sessionID: sessionID, role: message.role,
                    content: message.content, timestamp: message.timestamp, sequence: offset
                )
            }
        )
    }

    private func retainedSession(
        _ source: SourceSession,
        harness: HolyArchiveHarness,
        messages: [HolyArchiveMessage],
        pin: HolyArchivePredecessorPin
    ) -> HolyArchiveSession {
        let project = HolyArchiveProjectIdentity(candidatePath: source.projectPath, homeDirectory: homeDirectory)
        let firstPrompt = messages.isEmpty
            ? (source.firstPromptPreview ?? "")
            : HolyArchiveText.firstRealPrompt(in: messages)
        let lastResponse = messages.isEmpty
            ? (source.lastResponsePreview ?? "")
            : HolyArchiveText.lastRealResponse(in: messages)
        let transcriptPresent = source.filePath.map(transcriptExists) ?? false
        var session = HolyArchiveSession(
            id: source.id,
            harness: harness,
            rawPath: source.filePath ?? "",
            projectPath: project.path,
            projectName: source.projectName?.holyArchiveNilIfBlank ?? project.name,
            title: firstPrompt.holyArchiveFirstLine.map {
                HolyArchiveText.preview($0, limit: Self.titleCharacters)
            } ?? "\(harness.displayName) Session",
            firstPrompt: firstPrompt,
            lastPrompt: HolyArchiveText.lastRealPrompt(in: messages),
            lastResponse: lastResponse,
            createdAt: source.createdAt,
            modifiedAt: source.modifiedAt,
            isChild: source.isChild,
            childType: source.isChild ? source.childType : nil,
            parentID: nil,
            model: nil,
            toolCalls: [],
            tokensUsed: nil,
            summary: nil,
            contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
            extra: [
                HolyArchiveOrigin.key: HolyArchiveOrigin.agentSessionsIndex,
                HolyArchiveOrigin.importedAt: HolyArchiveDate.format(Date()) ?? "",
                HolyArchiveOrigin.sourcePin: pin.snapshotSHA256,
                HolyArchiveOrigin.transcriptPresentAtImport: transcriptPresent ? "true" : "false",
            ],
            // A retained conversation is readable and searchable. Nothing
            // here has verified that its provider can still resume it.
            resumeCommand: nil,
            messageCount: messages.count,
            turnCount: 0,
            fileMTime: source.fileMTime ?? source.modifiedAt ?? source.createdAt,
            // When the transcript was last read, by the predecessor. A file
            // that reappears changed since then is indexed natively.
            indexedAt: source.indexedAt ?? .now,
            autoTags: []
        )
        HolyArchiveIndexer.applyStorageDerivations(to: &session, messages: messages)
        return session
    }

    /// Embeddings the predecessor already paid for, keyed by the exact chunk
    /// text they describe. A chunk Holy rebuilds with the same text keeps its
    /// vector; any other chunk stays without one until an embedding pass runs.
    private func reusableEmbeddings(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        sessionID: String
    ) throws -> [String: HolyArchiveReusableEmbedding] {
        guard layout.carriesEmbeddings else { return [:] }
        var result: [String: HolyArchiveReusableEmbedding] = [:]
        try snapshot.query(
            """
            SELECT content, embedding, embedding_model FROM chunks
            WHERE session_id = ? AND embedding IS NOT NULL AND embedding_model IS NOT NULL
            ORDER BY chunk_index, id;
            """,
            [.text(sessionID)]
        ) { row in
            guard let content = try? row.text(0), let data = row.data(1), !data.isEmpty,
                  let vector = HolyArchiveRepository.embedding(from: data),
                  let model = (try? row.text(2))?.holyArchiveNilIfBlank,
                  result[content] == nil else { return }
            result[content] = .init(vector: vector, model: model)
        }
        return result
    }

    private func sessionPage(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        after cursor: Int64
    ) throws -> [SourceRow] {
        var rows: [SourceRow] = []
        try snapshot.query(
            """
            SELECT rowid, id, harness, \(layout.sessionColumn("project_path")),
                   \(layout.sessionColumn("project_name")), timestamp,
                   \(layout.sessionColumn("timestamp_end")), \(layout.sessionColumn("is_child")),
                   \(layout.sessionColumn("parent_id")), \(layout.sessionColumn("child_type")),
                   \(layout.sessionColumn("first_prompt_preview")),
                   \(layout.sessionColumn("last_response_preview")),
                   \(layout.sessionColumn("file_path")), \(layout.sessionColumn("file_mtime")),
                   \(layout.sessionColumn("indexed_at"))
            FROM sessions WHERE rowid > ? ORDER BY rowid LIMIT ?;
            """,
            [.int64(cursor), .int64(Int64(max(1, pacer.budget.rowsPerTransaction)))]
        ) { row in
            let rowID = row.int64(0) ?? 0
            do {
                rows.append(.session(try Self.session(from: row, rowID: rowID)))
            } catch {
                let id = try? row.text(1)
                let harness = (try? row.text(2)) ?? "?"
                rows.append(.malformed(
                    rowID: rowID,
                    identity: id.map { "\(harness):\($0)" } ?? "rowid \(rowID)",
                    detail: Self.describe(error)
                ))
            }
        }
        return rows
    }

    private struct RowDefect: Error {
        let detail: String
    }

    private static func describe(_ error: Error) -> String {
        (error as? RowDefect)?.detail ?? error.localizedDescription
    }

    private static func storable(_ value: String?, _ name: String) throws -> String? {
        guard let value else { return nil }
        guard !HolyArchivePredecessorText.containsNUL(value) else {
            throw RowDefect(detail: "\(name) holds a NUL byte, which Archive text storage cannot carry.")
        }
        return value
    }

    private static func time(
        _ row: HolyArchivePredecessorDatabase.Row, _ column: Int32, _ name: String
    ) throws -> Date? {
        switch try HolyArchivePredecessorTime.parse(row, column) {
        case .absent: return nil
        case let .date(date): return date
        case let .unreadable(raw): throw RowDefect(detail: "\(name) \"\(raw)\" is not a readable time.")
        }
    }

    private static func session(
        from row: HolyArchivePredecessorDatabase.Row, rowID: Int64
    ) throws -> SourceSession {
        guard let id = try storable(row.text(1), "id")?.holyArchiveNilIfBlank else {
            throw RowDefect(detail: "The session has no id.")
        }
        guard let harness = try storable(row.text(2), "harness") else {
            throw RowDefect(detail: "The session has no harness.")
        }
        guard let createdAt = try time(row, 5, "timestamp") else {
            throw RowDefect(detail: "The session has no start time.")
        }
        return .init(
            rowID: rowID,
            id: id,
            harness: harness,
            projectPath: try storable(row.text(3), "project_path"),
            projectName: try storable(row.text(4), "project_name"),
            createdAt: createdAt,
            modifiedAt: try time(row, 6, "timestamp_end"),
            isChild: (row.int64(7) ?? 0) != 0,
            parentID: try storable(row.text(8), "parent_id")?.holyArchiveNilIfBlank,
            childType: try storable(row.text(9), "child_type"),
            firstPromptPreview: try storable(row.text(10), "first_prompt_preview"),
            lastResponsePreview: try storable(row.text(11), "last_response_preview"),
            filePath: try storable(row.text(12), "file_path"),
            fileMTime: try time(row, 13, "file_mtime"),
            indexedAt: try time(row, 14, "indexed_at")
        )
    }

    /// Every stored message of the given sessions, in the predecessor's own
    /// order: `sequence`, then rowid where two rows share a sequence. A
    /// session with one unreadable row is reported whole and imported not at
    /// all, so a partial transcript is never presented as the conversation.
    private func messages(
        _ snapshot: HolyArchivePredecessorDatabase,
        sessionIDs: [String]
    ) throws -> SourceMessages {
        var result = SourceMessages()
        guard !sessionIDs.isEmpty else { return result }
        let placeholders = Array(repeating: "?", count: sessionIDs.count).joined(separator: ",")
        try snapshot.query(
            """
            SELECT rowid, session_id, id, role, content, timestamp FROM messages
            WHERE session_id IN (\(placeholders)) ORDER BY session_id, sequence, rowid;
            """,
            sessionIDs.map(HolyArchivePredecessorDatabase.Binding.text)
        ) { row in
            guard let sessionID = try? row.text(1) else { return }
            result.rowCounts[sessionID, default: 0] += 1
            guard result.failures[sessionID] == nil else { return }
            let rowID = row.int64(0) ?? 0
            do {
                let content = try Self.storable(row.text(4), "content") ?? ""
                if content.isEmpty { result.emptyCounts[sessionID, default: 0] += 1 }
                guard let rawRole = try row.text(3), let role = HolyArchiveMessageRole(rawValue: rawRole) else {
                    let stored = (try? row.text(3)) ?? "NULL"
                    throw RowDefect(detail: "role \"\(stored)\" is not one the Archive stores.")
                }
                result.rows[sessionID, default: []].append(.init(
                    id: try Self.storable(row.text(2), "id")?.holyArchiveNilIfBlank ?? "\(sessionID)_row_\(rowID)",
                    role: role,
                    content: content,
                    timestamp: try Self.time(row, 5, "timestamp")
                ))
            } catch {
                result.failures[sessionID] = "message rowid \(rowID): \(Self.describe(error))"
                result.rows[sessionID] = nil
            }
        }
        return result
    }

    // MARK: Parent links, summaries, annotations, chats, search history

    private func importParentLinks(
        _ snapshot: HolyArchivePredecessorDatabase,
        state: inout HolyArchiveAgentSessionsImportState
    ) async throws {
        while true {
            try Task.checkCancellation()
            var links: [(childID: String, parentID: String)] = []
            var last = state.cursor
            try snapshot.query(
                """
                SELECT rowid, id, parent_id FROM sessions
                WHERE rowid > ? AND parent_id IS NOT NULL AND parent_id <> ''
                ORDER BY rowid LIMIT ?;
                """,
                [.int64(state.cursor), .int64(Int64(max(1, pacer.budget.rowsPerTransaction)))]
            ) { row in
                last = row.int64(0) ?? last
                guard let child = try? row.text(1), let parent = try? row.text(2) else { return }
                links.append((childID: child, parentID: parent))
            }
            guard last > state.cursor else { break }
            let adopted = try repository.adoptParentLinks(links)
            state.written.parentLinks += adopted
            state.cursor = last
            try save(state)
            if adopted > 0 { await pacer.yield(afterWritingRows: adopted) }
        }
    }

    private func importSummaries(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        state: inout HolyArchiveAgentSessionsImportState
    ) async throws {
        guard layout.has("summaries") else { return }
        while true {
            try Task.checkCancellation()
            var entries: [HolyArchivePredecessorSummary] = []
            var last = state.cursor
            try snapshot.query(
                """
                SELECT rowid, session_id, summary, model, content_hash, created_at FROM summaries
                WHERE rowid > ? ORDER BY rowid LIMIT ?;
                """,
                [.int64(state.cursor), .int64(Int64(max(1, pacer.budget.rowsPerTransaction)))]
            ) { row in
                last = row.int64(0) ?? last
                guard let entry = try? Self.summary(from: row) else { return }
                entries.append(entry)
            }
            guard last > state.cursor else { break }
            let imported = try repository.importPredecessorSummaries(entries)
            state.written.summaries += imported
            state.cursor = last
            try save(state)
            if imported > 0 { await pacer.yield(afterWritingRows: imported) }
        }
    }

    private static func summary(
        from row: HolyArchivePredecessorDatabase.Row
    ) throws -> HolyArchivePredecessorSummary? {
        guard let sessionID = try row.text(1),
              let summary = try storable(row.text(2), "summary")?.holyArchiveNilIfBlank else { return nil }
        return .init(
            sessionID: sessionID,
            summary: summary,
            model: try storable(row.text(3), "model") ?? "",
            contentHash: try storable(row.text(4), "content_hash") ?? "",
            createdAt: try time(row, 5, "created_at")
        )
    }

    private func importAnnotations(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        state: inout HolyArchiveAgentSessionsImportState
    ) async throws {
        guard layout.has("annotations") else { return }
        while true {
            try Task.checkCancellation()
            var entries: [HolyArchivePredecessorAnnotation] = []
            var last = state.cursor
            try snapshot.query(
                """
                SELECT a.id, a.session_id, a.timestamp, a.type, a.value, a.source,
                       COALESCE(s.timestamp_end, s.timestamp)
                FROM annotations a LEFT JOIN sessions s ON s.id = a.session_id
                WHERE a.id > ? ORDER BY a.id LIMIT ?;
                """,
                [.int64(state.cursor), .int64(Int64(max(1, pacer.budget.rowsPerTransaction)))]
            ) { row in
                last = row.int64(0) ?? last
                guard let entry = try? Self.annotation(from: row) else { return }
                entries.append(entry)
            }
            guard last > state.cursor else { break }
            let imported = try repository.importPredecessorAnnotations(entries)
            state.written.annotations += imported
            state.cursor = last
            try save(state)
            if imported > 0 { await pacer.yield(afterWritingRows: imported) }
        }
    }

    /// An annotation the predecessor stored without a time takes its
    /// session's last activity, the nearest fact the index holds about when
    /// it could have been written; the reconciliation names each one.
    private static func annotation(
        from row: HolyArchivePredecessorDatabase.Row
    ) throws -> HolyArchivePredecessorAnnotation? {
        guard let sessionID = try row.text(1),
              let rawKind = try row.text(3), let kind = HolyArchiveAnnotation.Kind(rawValue: rawKind),
              let value = try storable(row.text(4), "value")?
                  .trimmingCharacters(in: .whitespacesAndNewlines).holyArchiveNilIfBlank else { return nil }
        let written = try time(row, 2, "timestamp")
        guard let timestamp = try written ?? time(row, 6, "session time") else { return nil }
        return .init(
            sessionID: sessionID,
            kind: kind,
            value: value,
            source: try storable(row.text(5), "source")?.holyArchiveNilIfBlank ?? "hook",
            timestamp: timestamp,
            timestampWasAbsent: written == nil
        )
    }

    private func importChats(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        state: inout HolyArchiveAgentSessionsImportState
    ) async throws {
        guard layout.has("chats") else { return }
        while true {
            try Task.checkCancellation()
            var chats: [(rowID: Int64, chat: HolyArchiveResearchChat?)] = []
            try snapshot.query(
                """
                SELECT rowid, id, title, created_at, updated_at, backend, model, state_json, metadata
                FROM chats WHERE rowid > ? ORDER BY rowid LIMIT ?;
                """,
                [.int64(state.cursor), .int64(Int64(max(1, pacer.budget.rowsPerTransaction)))]
            ) { row in
                chats.append((row.int64(0) ?? 0, try? Self.chat(from: row)))
            }
            guard !chats.isEmpty else { break }
            for entry in chats {
                try Task.checkCancellation()
                // An unreadable chat row is left for the reconciliation pass to name.
                if let chat = entry.chat {
                    let messages = layout.has("chat_messages")
                        ? try chatMessages(snapshot, chatID: chat.id)
                        : []
                    var chatWritten = false
                    var batches = Self.batches(messages, maximumCount: pacer.budget.rowsPerTransaction)
                    if batches.isEmpty { batches = [[]] }
                    for batch in batches {
                        let outcome = try repository.importPredecessorChat(chat, messages: batch)
                        if outcome.chatInserted, !chatWritten {
                            state.written.chats += 1
                            chatWritten = true
                        }
                        state.written.chatMessages += outcome.messagesInserted
                        let rows = outcome.messagesInserted + (outcome.chatInserted ? 1 : 0)
                        if rows > 0 { await pacer.yield(afterWritingRows: rows) }
                    }
                }
                state.cursor = entry.rowID
                try save(state)
            }
        }
    }

    private static func chat(from row: HolyArchivePredecessorDatabase.Row) throws -> HolyArchiveResearchChat? {
        guard let id = try storable(row.text(1), "id")?.holyArchiveNilIfBlank,
              let createdAt = try time(row, 3, "created_at"),
              let updatedAt = try time(row, 4, "updated_at") else { return nil }
        return .init(
            id: id,
            title: try storable(row.text(2), "title") ?? "",
            createdAt: createdAt,
            updatedAt: updatedAt,
            backend: try storable(row.text(5), "backend") ?? "",
            model: try storable(row.text(6), "model") ?? "",
            // The predecessor wrote NULL or an empty string for "no state";
            // Holy writes an empty object for the same fact.
            stateJSON: try storable(row.text(7), "state_json")?.holyArchiveNilIfBlank ?? "{}",
            metadataJSON: try storable(row.text(8), "metadata")?.holyArchiveNilIfBlank ?? "{}"
        )
    }

    /// A predecessor tool row keeps its output in `tool_output_json` and
    /// leaves `content` NULL; Holy's own tool rows carry the same output in
    /// both, and its readers show `content`. The import follows Holy's shape.
    private func chatMessages(
        _ snapshot: HolyArchivePredecessorDatabase,
        chatID: String
    ) throws -> [HolyArchivePredecessorChatMessage] {
        var rows: [HolyArchivePredecessorChatMessage] = []
        try snapshot.query(
            """
            SELECT sequence, role, content, tool_call_json, tool_output_json, cited_session_ids, created_at
            FROM chat_messages WHERE chat_id = ? ORDER BY sequence, id;
            """,
            [.text(chatID)]
        ) { row in
            guard let sequence = row.int64(0),
                  let role = try Self.storable(row.text(1), "role"),
                  HolyArchiveMessageRole(rawValue: role) != nil,
                  let createdAt = try Self.time(row, 6, "created_at") else { return }
            let output = try Self.storable(row.text(4), "tool_output_json")
            rows.append(.init(
                sequence: Int(sequence),
                role: role,
                content: try Self.storable(row.text(2), "content") ?? (role == "tool" ? output : nil) ?? "",
                toolCallJSON: try Self.storable(row.text(3), "tool_call_json"),
                toolOutputJSON: output,
                citedSessionIDsJSON: try Self.storable(row.text(5), "cited_session_ids")?.holyArchiveNilIfBlank ?? "[]",
                createdAt: createdAt
            ))
        }
        return rows
    }

    private func importSearchHistory(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        state: inout HolyArchiveAgentSessionsImportState
    ) async throws {
        guard layout.has("semantic_searches") else { return }
        while true {
            try Task.checkCancellation()
            var entries: [HolyArchivePredecessorSearch] = []
            var last = state.cursor
            try snapshot.query(
                """
                SELECT id, query, result_count, top_session_ids, search_time_ms, timestamp
                FROM semantic_searches WHERE id > ? ORDER BY id LIMIT ?;
                """,
                [.int64(state.cursor), .int64(Int64(max(1, pacer.budget.rowsPerTransaction)))]
            ) { row in
                last = row.int64(0) ?? last
                guard let entry = try? Self.search(from: row) else { return }
                entries.append(entry)
            }
            guard last > state.cursor else { break }
            let imported = try repository.importPredecessorSearchHistory(entries)
            state.written.searchHistory += imported
            state.cursor = last
            try save(state)
            if imported > 0 { await pacer.yield(afterWritingRows: imported) }
        }
    }

    private static func search(from row: HolyArchivePredecessorDatabase.Row) throws -> HolyArchivePredecessorSearch? {
        guard let query = try storable(row.text(1), "query"),
              let timestamp = try time(row, 5, "timestamp") else { return nil }
        return .init(
            query: query,
            resultCount: Int(row.int64(2) ?? 0),
            topSessionIDsJSON: try storable(row.text(3), "top_session_ids")?.holyArchiveNilIfBlank ?? "[]",
            searchTimeMilliseconds: row.double(4) ?? 0,
            timestamp: timestamp
        )
    }

    // MARK: Reconciliation

    private struct ReconcileOutcome {
        var reconciliation = HolyArchiveAgentSessionsImportReceipt.Reconciliation()
        var issues: [HolyArchiveAgentSessionsImportReceipt.Issue] = []
        var discrepancies: [HolyArchiveAgentSessionsImportReceipt.Discrepancy] = []
    }

    /// Reads every predecessor row from the pin and the matching Archive
    /// rows, and writes nothing. Each session and each stored message row is
    /// assigned to exactly one bucket; a row that fits none is an issue.
    private func reconcile(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        pin: HolyArchivePredecessorPin,
        progress: Progress?
    ) async throws -> ReconcileOutcome {
        var outcome = ReconcileOutcome()
        var corpus = RetainedCorpus()
        let total = Int(pin.inventory["sessions"] ?? 0)
        var completed = 0
        var cursor: Int64 = 0

        while true {
            try Task.checkCancellation()
            let page = try sessionPage(snapshot, layout: layout, after: cursor)
            guard let lastRow = page.last else { break }
            cursor = lastRow.rowID
            let sessions = page.compactMap { row -> SourceSession? in
                if case let .session(session) = row { return session }
                return nil
            }
            let ids = sessions.map(\.id)
            let source = try messages(snapshot, sessionIDs: ids)
            let held = try storedPage(ids: ids)

            for row in page {
                switch row {
                case let .malformed(rowID, identity, detail):
                    outcome.reconciliation.denominators["unreadable/main", default: .init()].sourceSessions += 1
                    outcome.reconciliation.denominators["unreadable/main", default: .init()].sessionsUnresolved += 1
                    outcome.issues.append(.init(
                        kind: .malformedRow, table: "sessions", identity: identity,
                        detail: "rowid \(rowID): \(detail)"
                    ))
                case let .session(session):
                    reconcileSession(
                        held.pair(session, predecessor: source.rows[session.id] ?? []),
                        source: source,
                        outcome: &outcome,
                        corpus: &corpus
                    )
                }
            }
            completed += page.count
            await progress?(.init(
                phase: .migrating, completed: completed, total: total,
                detail: "agent-sessions history: verifying every imported conversation"
            ))
            await Task.yield()
        }
        outcome.reconciliation.retainedSourceDigest = HolyArchivePredecessorDigest.hex(corpus.source.finalize())
        outcome.reconciliation.retainedTargetDigest = HolyArchivePredecessorDigest.hex(corpus.target.finalize())

        try reconcileParentLinks(snapshot, outcome: &outcome)
        try reconcileSummaries(snapshot, layout: layout, outcome: &outcome)
        try reconcileAnnotations(snapshot, layout: layout, outcome: &outcome)
        try reconcileChats(snapshot, layout: layout, outcome: &outcome)
        try reconcileSearchHistory(snapshot, layout: layout, outcome: &outcome)

        // The buckets must sum to what the pin holds. A row counted nowhere,
        // or counted twice, is a defect in this pass and is reported as one.
        let totals = outcome.reconciliation.totals
        if totals.sessionsAccounted != totals.sourceSessions || totals.sourceSessions != total {
            outcome.issues.append(.init(
                kind: .accounting, table: "sessions", identity: "\(total) in the pin",
                detail: "\(totals.sourceSessions) were read and \(totals.sessionsAccounted) were assigned a verdict."
            ))
        }
        let pinnedMessages = Int(pin.inventory["messages"] ?? 0)
        if totals.messagesAccounted != totals.sourceMessageRows || totals.sourceMessageRows != pinnedMessages {
            outcome.issues.append(.init(
                kind: .accounting, table: "messages", identity: "\(pinnedMessages) in the pin",
                detail: "\(totals.sourceMessageRows) were read under a session and \(totals.messagesAccounted) were assigned a verdict."
            ))
        }
        if outcome.reconciliation.retainedSourceDigest != outcome.reconciliation.retainedTargetDigest {
            outcome.issues.append(.init(
                kind: .accounting, table: "messages", identity: "retained corpus digest",
                detail: "The pin's stored rows hash to \(outcome.reconciliation.retainedSourceDigest) and the Archive's to \(outcome.reconciliation.retainedTargetDigest)."
            ))
        }
        return outcome
    }

    private func reconcileSession(
        _ pair: SessionPair,
        source: SourceMessages,
        outcome: inout ReconcileOutcome,
        corpus: inout RetainedCorpus
    ) {
        typealias Issue = HolyArchiveAgentSessionsImportReceipt.Issue
        let session = pair.source
        let stored = pair.stored
        let predecessor = pair.predecessor
        let rowCount = source.rowCounts[session.id] ?? 0
        var bucket = outcome.reconciliation.denominators[session.bucket] ?? .init()
        defer { outcome.reconciliation.denominators[session.bucket] = bucket }
        bucket.sourceSessions += 1
        bucket.sourceMessageRows += rowCount
        bucket.sourceEmptyMessageRows += source.emptyCounts[session.id] ?? 0

        func unresolved(_ issue: Issue) {
            bucket.sessionsUnresolved += 1
            bucket.messagesUnresolved += rowCount
            outcome.issues.append(issue)
        }

        guard let harness = HolyArchiveHarness(rawValue: session.harness) else {
            unresolved(.init(
                kind: .unsupportedRow, table: "sessions", identity: session.identity,
                detail: "The Archive has no harness named \"\(session.harness)\"; the session and its \(rowCount) message(s) were not imported."
            ))
            return
        }
        if let failure = source.failures[session.id] {
            unresolved(.init(
                kind: .malformedRow, table: "messages", identity: session.identity,
                detail: "\(failure) The session and its \(rowCount) message(s) were not imported."
            ))
            return
        }
        guard let target = pair.target else {
            unresolved(.init(
                kind: .notImported, table: "sessions", identity: session.identity,
                detail: "The Archive holds no session with this id after the import."
            ))
            return
        }
        guard target.harness == harness else {
            unresolved(.init(
                kind: .identityCollision, table: "sessions", identity: session.identity,
                detail: "The Archive already holds a \(target.harness.rawValue) session with this id. Neither was changed, and the predecessor session's \(rowCount) message(s) were not imported."
            ))
            return
        }
        if target.isRetainedFromAgentSessions {
            let expected = Self.storageMessages(sessionID: session.id, predecessor: predecessor)
            guard stored == expected else {
                unresolved(.init(
                    kind: .retainedMismatch, table: "messages", identity: session.identity,
                    detail: "The Archive holds \(stored.count) message(s) for this retained session and the pin holds \(expected.count), or their text, order, roles or times differ."
                ))
                return
            }
            bucket.sessionsRetainedExact += 1
            bucket.messagesRetainedExact += rowCount
            corpus.source.update(data: Data(HolyArchivePredecessorDigest.session(
                id: session.id, harness: session.harness,
                rows: predecessor.map { ($0.role, $0.content, $0.timestamp) }
            ).utf8))
            corpus.target.update(data: Data(HolyArchivePredecessorDigest.session(
                id: target.id, harness: target.harness.rawValue,
                rows: stored.map { ($0.role, $0.content, $0.timestamp) }
            ).utf8))
            return
        }

        // Holy indexed this session itself. Each predecessor message has to
        // be proven held by Holy's own messages, or found stored word for
        // word beside the conversation. Nothing else settles it: not a
        // transcript that still exists, and not a message that resembles it.
        let alignment = HolyArchivePredecessorAligner.align(predecessor: predecessor, native: stored)
        bucket.messagesNativeIdentical += alignment.identical
        bucket.messagesNativeContains += alignment.contained
        bucket.messagesEmptyOmittedByNative += alignment.emptyOmitted
        bucket.nativeOnlyMessages += alignment.nativeOnly
        if alignment.contained > 0 {
            outcome.discrepancies.append(.init(
                kind: .heldByContainment, identity: session.identity,
                detail: "\(alignment.contained) of \(predecessor.count) message(s) are held inside longer messages of Holy's own, byte for byte and in order."
            ))
        }

        let unheld = alignment.unheld
        guard !unheld.isEmpty else {
            if alignment.contained > 0 {
                bucket.sessionsNativeContains += 1
            } else if alignment.nativeOnly > 0 {
                bucket.sessionsNativeSuperset += 1
            } else {
                bucket.sessionsNativeIdentical += 1
            }
            return
        }

        func notHeld(_ kind: Issue.Kind, _ detail: String) {
            bucket.sessionsUnresolved += 1
            bucket.messagesUnresolved += unheld.count
            outcome.issues.append(.init(kind: kind, table: "messages", identity: session.identity, detail: detail))
        }
        let textID = HolyArchiveOrigin.retainedTextSessionID(for: session.id)
        guard let text = pair.text else {
            notHeld(
                .predecessorTextNotHeld,
                "\(unheld.count) predecessor message(s) are neither held by Holy's own messages nor stored beside them."
            )
            return
        }
        guard text.retainedTextConversationID == session.id, text.harness == harness else {
            notHeld(
                .identityCollision,
                "The Archive already holds another session under \(textID), the id reserved for this conversation's predecessor text. It was not changed, and \(unheld.count) predecessor message(s) Holy's own messages do not hold were not stored."
            )
            return
        }
        let expected = Self.storageMessages(sessionID: textID, predecessor: unheld.map { predecessor[$0] })
        guard pair.textStored == expected, text.extra[HolyArchiveOrigin.positions] == Self.positions(unheld) else {
            notHeld(
                .predecessorTextNotHeld,
                "\(textID) holds \(pair.textStored.count) message(s) where \(expected.count) predecessor message(s) are not held by Holy's own messages, or their text, order, roles, times or recorded positions differ."
            )
            return
        }
        bucket.sessionsWithStoredText += 1
        bucket.messagesStoredBesideNative += unheld.count
        corpus.source.update(data: Data(HolyArchivePredecessorDigest.session(
            id: textID, harness: session.harness,
            rows: unheld.map { (predecessor[$0].role, predecessor[$0].content, predecessor[$0].timestamp) }
        ).utf8))
        corpus.target.update(data: Data(HolyArchivePredecessorDigest.session(
            id: text.id, harness: text.harness.rawValue,
            rows: pair.textStored.map { ($0.role, $0.content, $0.timestamp) }
        ).utf8))
        outcome.discrepancies.append(.init(
            kind: .storedBesideNative, identity: session.identity,
            detail: "\(unheld.count) of \(predecessor.count) message(s) are not held word for word by Holy's own messages and are stored in \(textID)."
        ))
    }

    private func reconcileParentLinks(
        _ snapshot: HolyArchivePredecessorDatabase,
        outcome: inout ReconcileOutcome
    ) throws {
        var links: [(child: String, parent: String, harness: String)] = []
        try snapshot.query(
            """
            SELECT id, parent_id, harness FROM sessions
            WHERE parent_id IS NOT NULL AND parent_id <> '' ORDER BY rowid;
            """
        ) { row in
            guard let child = try? row.text(0), let parent = try? row.text(1) else { return }
            links.append((child, parent, (try? row.text(2)) ?? "?"))
        }
        outcome.reconciliation.parentLinks.source = links.count
        for batch in Self.batches(links, maximumCount: pacer.budget.rowsPerTransaction) {
            let targets = Dictionary(
                try repository.sessions(ids: batch.map(\.child)).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for link in batch {
                guard let target = targets[link.child] else {
                    // The session itself is already reported as unresolved.
                    outcome.reconciliation.parentLinks.unresolved += 1
                    continue
                }
                if target.parentID == link.parent {
                    outcome.reconciliation.parentLinks.present += 1
                } else if let native = target.parentID {
                    outcome.reconciliation.parentLinks.nativeDiffers += 1
                    outcome.discrepancies.append(.init(
                        kind: .parentDiffers, identity: "\(link.harness):\(link.child)",
                        detail: "The predecessor names parent \(link.parent); Holy's own link to \(native) was kept."
                    ))
                } else {
                    outcome.reconciliation.parentLinks.unresolved += 1
                    outcome.issues.append(.init(
                        kind: .notImported, table: "sessions.parent_id", identity: "\(link.harness):\(link.child)",
                        detail: "The predecessor names parent \(link.parent) and the Archive records none."
                    ))
                }
            }
        }
    }

    private func reconcileSummaries(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        outcome: inout ReconcileOutcome
    ) throws {
        guard layout.has("summaries") else { return }
        var entries: [HolyArchivePredecessorSummary] = []
        var unreadable = 0
        try snapshot.query(
            "SELECT rowid, session_id, summary, model, content_hash, created_at FROM summaries ORDER BY rowid;"
        ) { row in
            do {
                if let entry = try Self.summary(from: row) { entries.append(entry) }
            } catch {
                unreadable += 1
                outcome.issues.append(.init(
                    kind: .malformedRow, table: "summaries", identity: "rowid \(row.int64(0) ?? 0)",
                    detail: Self.describe(error)
                ))
            }
        }
        outcome.reconciliation.summaries.source = entries.count + unreadable
        outcome.reconciliation.summaries.unresolved += unreadable
        for batch in Self.batches(entries, maximumCount: pacer.budget.rowsPerTransaction) {
            let targets = Dictionary(
                try repository.sessions(ids: batch.map(\.sessionID)).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for entry in batch {
                guard let target = targets[entry.sessionID] else {
                    outcome.reconciliation.summaries.unresolved += 1
                    outcome.issues.append(.init(
                        kind: .notImported, table: "summaries", identity: entry.sessionID,
                        detail: "The summary's session is not in the Archive, so the summary was not imported."
                    ))
                    continue
                }
                let held = target.summary?.holyArchiveNilIfBlank
                if held == entry.summary {
                    outcome.reconciliation.summaries.present += 1
                } else if let held {
                    outcome.reconciliation.summaries.nativeDiffers += 1
                    outcome.discrepancies.append(.init(
                        kind: .summaryDiffers, identity: "\(target.harness.rawValue):\(target.id)",
                        detail: "Holy's own title \"\(held)\" was kept over the predecessor's \"\(entry.summary)\"."
                    ))
                } else {
                    outcome.reconciliation.summaries.unresolved += 1
                    outcome.issues.append(.init(
                        kind: .notImported, table: "summaries", identity: entry.sessionID,
                        detail: "The Archive session has no title after the import."
                    ))
                }
            }
        }
    }

    private func reconcileAnnotations(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        outcome: inout ReconcileOutcome
    ) throws {
        guard layout.has("annotations") else { return }
        var rows: [(id: Int64, entry: Result<HolyArchivePredecessorAnnotation, RowDefect>)] = []
        try snapshot.query(
            """
            SELECT a.id, a.session_id, a.timestamp, a.type, a.value, a.source,
                   COALESCE(s.timestamp_end, s.timestamp)
            FROM annotations a LEFT JOIN sessions s ON s.id = a.session_id ORDER BY a.id;
            """
        ) { row in
            let id = row.int64(0) ?? 0
            do {
                if let entry = try Self.annotation(from: row) {
                    rows.append((id, .success(entry)))
                } else {
                    let kind = (try? row.text(3)) ?? "NULL"
                    rows.append((id, .failure(.init(
                        detail: "The Archive stores tag and note annotations; this row has type \"\(kind)\", no text, or no time to place it."
                    ))))
                }
            } catch {
                rows.append((id, .failure(.init(detail: Self.describe(error)))))
            }
        }
        outcome.reconciliation.annotations.source = rows.count
        for row in rows {
            switch row.entry {
            case let .failure(defect):
                outcome.reconciliation.annotations.unresolved += 1
                outcome.issues.append(.init(
                    kind: .unsupportedRow, table: "annotations", identity: "id \(row.id)", detail: defect.detail
                ))
            case let .success(entry):
                let held = try repository.annotations(sessionID: entry.sessionID).contains {
                    $0.kind == entry.kind && $0.value == entry.value && $0.source == entry.source
                        && $0.timestamp == entry.timestamp
                }
                if held {
                    outcome.reconciliation.annotations.present += 1
                    if entry.timestampWasAbsent {
                        outcome.discrepancies.append(.init(
                            kind: .annotationTimestampAbsent, identity: "id \(row.id)",
                            detail: "The predecessor stored no time for this annotation; it carries its session's last activity time."
                        ))
                    }
                } else {
                    outcome.reconciliation.annotations.unresolved += 1
                    outcome.issues.append(.init(
                        kind: .notImported, table: "annotations", identity: "id \(row.id)",
                        detail: "The Archive holds no matching annotation on session \(entry.sessionID); that session may not be in the Archive."
                    ))
                }
            }
        }
    }

    private func reconcileChats(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        outcome: inout ReconcileOutcome
    ) throws {
        guard layout.has("chats") else { return }
        var chats: [(rowID: Int64, chat: HolyArchiveResearchChat?)] = []
        try snapshot.query(
            """
            SELECT rowid, id, title, created_at, updated_at, backend, model, state_json, metadata
            FROM chats ORDER BY rowid;
            """
        ) { row in
            chats.append((row.int64(0) ?? 0, try? Self.chat(from: row)))
        }
        outcome.reconciliation.chats.source = chats.count
        if layout.has("chat_messages") {
            outcome.reconciliation.chatMessages.source = Int(try snapshot.scalarInt64(
                "SELECT COUNT(*) FROM chat_messages;"
            ))
        }
        var accountedMessages = 0
        for entry in chats {
            guard let chat = entry.chat else {
                outcome.reconciliation.chats.unresolved += 1
                outcome.issues.append(.init(
                    kind: .malformedRow, table: "chats", identity: "rowid \(entry.rowID)",
                    detail: "The chat has no id or no readable time and was not imported."
                ))
                continue
            }
            let raw = layout.has("chat_messages")
                ? Int(try snapshot.scalarInt64(
                    "SELECT COUNT(*) FROM chat_messages WHERE chat_id = ?;", [.text(chat.id)]
                ))
                : 0
            let held = try repository.chat(id: chat.id)
            guard let held, held.createdAt == chat.createdAt else {
                // Another chat owns this id, or the chat is missing. Either
                // way its messages were not written beside someone else's.
                let kind: HolyArchiveAgentSessionsImportReceipt.Issue.Kind
                    = held == nil ? .notImported : .identityCollision
                outcome.reconciliation.chats.unresolved += 1
                outcome.reconciliation.chatMessages.unresolved += raw
                accountedMessages += raw
                outcome.issues.append(.init(
                    kind: kind, table: "chats", identity: chat.id,
                    detail: held == nil
                        ? "The Archive holds no chat with this id after the import; its \(raw) message(s) are missing with it."
                        : "The Archive already holds a different chat with this id. Neither was changed, and the predecessor chat's \(raw) message(s) were not imported."
                ))
                continue
            }
            outcome.reconciliation.chats.present += 1
            guard layout.has("chat_messages") else { continue }
            let expected = try chatMessages(snapshot, chatID: chat.id)
            accountedMessages += raw
            if expected.count != raw {
                outcome.reconciliation.chatMessages.unresolved += raw - expected.count
                outcome.issues.append(.init(
                    kind: .unsupportedRow, table: "chat_messages", identity: chat.id,
                    detail: "\(raw - expected.count) message(s) have a role the Archive does not store or no readable time."
                ))
            }
            let stored = Dictionary(
                try repository.predecessorChatMessages(chatID: chat.id).map { ($0.sequence, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for message in expected {
                if stored[message.sequence] == message {
                    outcome.reconciliation.chatMessages.present += 1
                } else {
                    outcome.reconciliation.chatMessages.unresolved += 1
                    outcome.issues.append(.init(
                        kind: stored[message.sequence] == nil ? .notImported : .identityCollision,
                        table: "chat_messages", identity: "\(chat.id) #\(message.sequence)",
                        detail: "The Archive's message at this place differs from the predecessor's or is absent."
                    ))
                }
            }
        }
        // Messages under a chat that was not imported, or under no chat at
        // all, were read by no loop above; they are still rows of the pin.
        let unreached = outcome.reconciliation.chatMessages.source - accountedMessages
        if unreached > 0 {
            outcome.reconciliation.chatMessages.unresolved += unreached
            outcome.issues.append(.init(
                kind: .notImported, table: "chat_messages", identity: "\(unreached) row(s)",
                detail: "These messages belong to a chat that was not imported, or to no chat, and are not in the Archive."
            ))
        }
    }

    private func reconcileSearchHistory(
        _ snapshot: HolyArchivePredecessorDatabase,
        layout: SourceLayout,
        outcome: inout ReconcileOutcome
    ) throws {
        guard layout.has("semantic_searches") else { return }
        try snapshot.query(
            "SELECT id, query, result_count, top_session_ids, search_time_ms, timestamp FROM semantic_searches ORDER BY id;"
        ) { row in
            outcome.reconciliation.searchHistory.source += 1
            let identity = "id \(row.int64(0) ?? 0)"
            do {
                guard let entry = try Self.search(from: row) else {
                    outcome.reconciliation.searchHistory.unresolved += 1
                    outcome.issues.append(.init(
                        kind: .unsupportedRow, table: "semantic_searches", identity: identity,
                        detail: "The search has no query text or no readable time and was not imported."
                    ))
                    return
                }
                if try repository.holdsPredecessorSearch(entry) {
                    outcome.reconciliation.searchHistory.present += 1
                } else {
                    outcome.reconciliation.searchHistory.unresolved += 1
                    outcome.issues.append(.init(
                        kind: .notImported, table: "semantic_searches", identity: identity,
                        detail: "The Archive's search history holds no matching entry."
                    ))
                }
            } catch {
                outcome.reconciliation.searchHistory.unresolved += 1
                outcome.issues.append(.init(
                    kind: .malformedRow, table: "semantic_searches", identity: identity,
                    detail: Self.describe(error)
                ))
            }
        }
    }

    // MARK: Persistence

    private func save(_ state: HolyArchiveAgentSessionsImportState) throws {
        var stamped = state
        stamped.updatedAt = Date().timeIntervalSince1970
        try repository.setIndexMeta(key: Self.stateKey, value: try Self.json(stamped))
    }

    private func save(_ receipt: HolyArchiveAgentSessionsImportReceipt) throws {
        try repository.setIndexMeta(key: Self.receiptKey, value: try Self.json(receipt))
    }

    private static func json<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let json = String(bytes: try encoder.encode(value), encoding: .utf8) else {
            throw HolyArchivePredecessorError.snapshot("the import record could not be encoded")
        }
        return json
    }

    private static func receipt(
        _ outcome: HolyArchiveAgentSessionsImportReceipt.Outcome,
        started: Date,
        pin: HolyArchivePredecessorPin? = nil,
        written: HolyArchiveAgentSessionsImportReceipt.Written = .init(),
        detail: String? = nil
    ) -> HolyArchiveAgentSessionsImportReceipt {
        .init(
            algorithm: algorithm, outcome: outcome, wasNoOp: false, pin: pin,
            startedAt: started.timeIntervalSince1970, finishedAt: Date().timeIntervalSince1970,
            written: written, reconciliation: nil, issues: [], discrepancies: [],
            detail: detail, elapsedSeconds: [:]
        )
    }

    private static func batches<Element>(_ values: [Element], maximumCount: Int) -> [[Element]] {
        guard maximumCount > 0 else { return values.isEmpty ? [] : [values] }
        return stride(from: 0, to: values.count, by: maximumCount).map {
            Array(values[$0..<min($0 + maximumCount, values.count)])
        }
    }
}

private extension HolyArchiveAgentSessionsImportState.Phase {
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - Rows handed to the repository

struct HolyArchivePredecessorSummary: Equatable, Sendable {
    let sessionID: String
    let summary: String
    let model: String
    let contentHash: String
    let createdAt: Date?
}

struct HolyArchivePredecessorAnnotation: Equatable, Sendable {
    let sessionID: String
    let kind: HolyArchiveAnnotation.Kind
    let value: String
    let source: String
    let timestamp: Date
    let timestampWasAbsent: Bool
}

struct HolyArchivePredecessorChatMessage: Equatable, Sendable {
    let sequence: Int
    let role: String
    let content: String
    let toolCallJSON: String?
    let toolOutputJSON: String?
    let citedSessionIDsJSON: String
    let createdAt: Date
}

struct HolyArchivePredecessorSearch: Equatable, Sendable {
    let query: String
    let resultCount: Int
    let topSessionIDsJSON: String
    let searchTimeMilliseconds: Double
    let timestamp: Date
}
