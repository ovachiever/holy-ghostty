import Foundation
import Testing
@testable import Ghostty

/// A full-scale rehearsal of the agent-sessions import against consistent
/// copies of the real databases, through the production importer, indexer,
/// repository and Ask tools. It runs only when `HOLY_ARCHIVE_IMPORT_REHEARSAL`
/// names a configuration file (xcodebuild forwards
/// `TEST_RUNNER_HOLY_ARCHIVE_IMPORT_REHEARSAL` to the test host); in every
/// other run it is skipped. The copies are the only databases it opens.
///
/// docs/holy-ghostty/agent-sessions-interoperability.md gives the procedure.
@Suite(.enabled(if: HolyArchiveImportRehearsal.configurationPath != nil))
struct HolyArchiveLegacyImportRehearsalTests {
    @Test func theFullCorpusImportsResumesVerifiesAndRepeatsAsANoOp() async throws {
        let configuration = try HolyArchiveImportRehearsal.Configuration.load()
        try FileManager.default.createDirectory(at: configuration.outputURL, withIntermediateDirectories: true)
        var record = HolyArchiveImportRehearsal.Record(configuration: configuration)

        let accounting = HolyArchiveWriteAccounting(isEnabled: { true }, sink: { _ in })
        let repository = try HolyArchiveRepository(databaseURL: configuration.archiveURL, accounting: accounting)
        let registry = HolyArchiveProviderRegistry()
        let foreground = configuration.foreground
        let pacer = HolyArchiveWritePacer(budget: .production, isForeground: { foreground })
        let importer = HolyArchiveAgentSessionsImporter(
            sourceURL: configuration.predecessorURL,
            repository: repository,
            indexer: HolyArchiveIndexer(repository: repository, registry: registry, pacer: pacer),
            workingDirectory: configuration.workingURL,
            registry: registry,
            pacer: pacer
        )

        func leg(
            _ name: String, force: Bool = false, stopAfterSessions: Int? = nil
        ) async throws -> HolyArchiveAgentSessionsImportReceipt {
            accounting.reset()
            let started = Date()
            let receipt = await importer.importIfNeeded(force: force, stopAfterSessions: stopAfterSessions)
            let writes = accounting.snapshot()
            record.legs.append(.init(
                name: name,
                wallSeconds: Date().timeIntervalSince(started),
                receipt: receipt,
                writeStatements: writes.statements,
                writeRows: writes.rows,
                mainThreadStatements: writes.mainThreadStatements,
                rowsByTableAndVerb: Dictionary(
                    writes.byKey.map { ("\($0.key.table).\($0.key.verb.rawValue)", $0.value.rows) },
                    uniquingKeysWith: +
                )
            ))
            try record.write()
            return receipt
        }

        // An interruption part way, then the run that resumes it.
        let interrupted = try await leg("interrupted", stopAfterSessions: configuration.interruptAfterSessions)
        #expect(interrupted.outcome == .paused)
        let resumeState = try #require(await importer.storedState())
        #expect(resumeState.status == .importing)
        #expect(resumeState.cursor > 0)

        let resumed = try await leg("resumed")
        #expect(resumed.outcome == .complete)
        #expect(resumed.issues.isEmpty)
        #expect(resumed.pin?.snapshotSHA256 == resumeState.pin.snapshotSHA256)
        let reconciliation = try #require(resumed.reconciliation)
        #expect(reconciliation.retainedSourceDigest == reconciliation.retainedTargetDigest)
        #expect(reconciliation.totals.sessionsAccounted == reconciliation.totals.sourceSessions)
        #expect(reconciliation.totals.messagesAccounted == reconciliation.totals.sourceMessageRows)

        // The recorded result, with not one statement run.
        let repeated = try await leg("repeated")
        #expect(repeated.outcome == .complete)
        #expect(repeated.wasNoOp)
        #expect(record.legs.last?.writeStatements == 0)

        // A fresh pin and a full re-read that finds nothing left to write.
        let forced = try await leg("forced", force: true)
        #expect(forced.outcome == .complete)
        #expect(forced.written.total == 0)
        #expect(forced.reconciliation?.retainedTargetDigest == reconciliation.retainedTargetDigest)

        // The normal Archive search and the Ask tools, with no embedder and no model.
        let search = HolyArchiveHybridSearch(repository: repository, embedder: nil)
        let tools = HolyArchiveResearchTools(repository: repository, search: search, registry: registry)
        for query in configuration.queries {
            let started = Date()
            let response = try await search.search(query, limit: configuration.searchLimit)
            record.searches.append(.init(
                query: query,
                seconds: Date().timeIntervalSince(started),
                resultCount: response.results.count,
                regressionRanks: Dictionary(uniqueKeysWithValues: configuration.regressions.map { regression in
                    (regression.id, response.results.firstIndex { $0.session.id == regression.id }.map { $0 + 1 })
                }.compactMap { id, rank in rank.map { (id, $0) } })
            ))
        }
        for regression in configuration.regressions {
            let session = try #require(try repository.session(id: regression.id))
            #expect(session.isRetainedFromAgentSessions)
            #expect(session.resumeCommand == nil)
            let messages = try repository.messages(sessionID: regression.id)
            #expect(messages.count == regression.messages)
            #expect(messages.map(\.sequence) == Array(0..<regression.messages))

            let brief = try Self.object(await tools.call(
                name: "get_session", argumentsJSON: #"{"session_id":"\#(regression.id)"}"#
            ))
            let detail = try #require(brief["session"] as? [String: Any])
            #expect(detail["resume_command"] is NSNull)
            #expect(detail["archive_origin"] as? String == HolyArchiveOrigin.agentSessionsIndex)

            var read = 0
            var start: Int? = 0
            var mentions = 0
            while let cursor = start {
                let page = try Self.object(await tools.call(
                    name: "get_messages",
                    argumentsJSON: #"{"session_id":"\#(regression.id)","role":null,"last_n":null,"around_query":null,"start":\#(cursor)}"#
                ))
                let rows = try #require(page["messages"] as? [[String: Any]])
                read += rows.count
                mentions += rows.filter { ($0["content"] as? String)?.contains(regression.mustMention) == true }.count
                start = page["next_start"] as? Int
            }
            #expect(read == regression.messages)
            #expect(mentions > 0)

            let found = try Self.object(await tools.call(
                name: "search_sessions",
                argumentsJSON: #"{"query":"\#(regression.mustMention)","harness":null,"project":null,"after":null,"before":null,"tags":[],"start":0}"#
            ))
            let hits = (found["sessions"] as? [[String: Any]] ?? []).compactMap { $0["session_id"] as? String }
            #expect(hits.contains(regression.id))
            record.regressions.append(.init(
                id: regression.id, storedMessages: messages.count, readThroughAsk: read,
                messagesMentioning: mentions, foundBySearchSessions: hits.contains(regression.id),
                resumeCommandOffered: !(detail["resume_command"] is NSNull),
                resumeUnavailableReason: detail["resume_unavailable_reason"] as? String
            ))
        }
        for query in configuration.queries {
            let regressions = Set(configuration.regressions.map(\.id))
            let ranked = record.searches.first { $0.query == query }?.regressionRanks ?? [:]
            #expect(Set(ranked.keys) == regressions)
        }
        record.finished = true
        try record.write()
    }

    private static func object(_ json: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }
}

enum HolyArchiveImportRehearsal {
    static var configurationPath: String? {
        ProcessInfo.processInfo.environment["HOLY_ARCHIVE_IMPORT_REHEARSAL"]?.holyArchiveNilIfBlank
    }

    struct Configuration: Codable {
        struct Regression: Codable {
            let id: String
            let messages: Int
            let mustMention: String
        }

        /// A consistent copy of the agent-sessions index.
        let predecessor: String
        /// A consistent copy of the Archive database; the import writes here.
        let archive: String
        let workingDirectory: String
        let output: String
        let interruptAfterSessions: Int
        /// Pace writes as the Archive does while Holy is the active app.
        let foreground: Bool
        let searchLimit: Int
        let queries: [String]
        let regressions: [Regression]

        var predecessorURL: URL { URL(fileURLWithPath: predecessor) }
        var archiveURL: URL { URL(fileURLWithPath: archive) }
        var workingURL: URL { URL(fileURLWithPath: workingDirectory, isDirectory: true) }
        var outputURL: URL { URL(fileURLWithPath: output, isDirectory: true) }

        static func load() throws -> Configuration {
            let path = try #require(HolyArchiveImportRehearsal.configurationPath)
            let configuration = try JSONDecoder().decode(
                Configuration.self, from: Data(contentsOf: URL(fileURLWithPath: path))
            )
            // A rehearsal never opens the operator's own stores.
            let live = [
                HolyDatabasePaths.archiveDatabaseURL.standardizedFileURL.path,
                HolyArchiveAgentSessionsImporter.defaultSourceURL.standardizedFileURL.path,
            ]
            try #require(!live.contains(configuration.archiveURL.standardizedFileURL.path))
            try #require(!live.contains(configuration.predecessorURL.standardizedFileURL.path))
            return configuration
        }
    }

    struct Record: Codable {
        struct Leg: Codable {
            let name: String
            let wallSeconds: Double
            let receipt: HolyArchiveAgentSessionsImportReceipt
            let writeStatements: Int
            let writeRows: Int
            let mainThreadStatements: Int
            let rowsByTableAndVerb: [String: Int]
        }

        struct Search: Codable {
            let query: String
            let seconds: Double
            let resultCount: Int
            /// One-based position of each regression session in the results.
            let regressionRanks: [String: Int]
        }

        struct Regression: Codable {
            let id: String
            let storedMessages: Int
            let readThroughAsk: Int
            let messagesMentioning: Int
            let foundBySearchSessions: Bool
            let resumeCommandOffered: Bool
            let resumeUnavailableReason: String?
        }

        let configuration: Configuration
        var legs: [Leg] = []
        var searches: [Search] = []
        var regressions: [Regression] = []
        var finished = false

        init(configuration: Configuration) {
            self.configuration = configuration
        }

        func write() throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(self).write(
                to: configuration.outputURL.appendingPathComponent("rehearsal-record.json"), options: .atomic
            )
        }
    }
}
