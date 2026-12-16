import AppKit
import Combine
import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import Ghostty

/// The agent-sessions index retained conversations whose provider files are
/// gone. These tests build that index with its real schema, with no provider
/// files and no Archive rows, and drive the production importer, repository,
/// indexer, search and Ask tools against it. Every database lives in a
/// temporary directory; none of them is the operator's.
struct HolyArchiveLegacyImportTests {
    /// The two conversations the 2026-11-16 audit found missing from Ask.
    static let firstRegression = "b4a17ef9-90b9-4b57-bfa8-d9b26737f4c3"
    static let secondRegression = "0f303ce8-e9d0-4dca-a032-ce46faa5bb82"

    // MARK: Import

    @Test func retainedHistoryOfEveryProviderImportsWithoutFilesOrNativeRows() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        index.close()
        let before = try bench.predecessorFingerprint()

        let receipt = await bench.importer().importIfNeeded()

        #expect(receipt.outcome == .complete)
        #expect(receipt.issues.isEmpty)
        #expect(receipt.wasNoOp == false)
        #expect(receipt.pin?.sourceAccess == .readOnly)
        let totals = try #require(receipt.reconciliation).totals
        #expect(totals.sourceSessions == 9)
        #expect(totals.sessionsRetainedExact == 9)
        #expect(totals.sourceMessageRows == 16)
        #expect(totals.messagesRetainedExact == 16)
        #expect(totals.sourceEmptyMessageRows == 1)
        #expect(totals.sessionsAccounted == totals.sourceSessions)
        #expect(totals.messagesAccounted == totals.sourceMessageRows)
        let reconciliation = try #require(receipt.reconciliation)
        #expect(reconciliation.retainedSourceDigest == reconciliation.retainedTargetDigest)
        #expect(reconciliation.retainedSourceDigest.count == 64)
        #expect(reconciliation.parentLinks.source == 2)
        #expect(reconciliation.parentLinks.present == 2)

        // Identity, provenance and the absence of any resume claim.
        let first = try #require(try bench.repository.session(id: Self.firstRegression))
        #expect(first.harness == .claudeCode)
        #expect(first.projectName == "acme-media")
        #expect(first.projectPath == "/Users/operator/Custom-Coding/acme-media")
        #expect(first.isRetainedFromAgentSessions)
        #expect(first.resumeCommand == nil)
        #expect(first.extra[HolyArchiveOrigin.transcriptPresentAtImport] == "false")
        #expect(first.extra[HolyArchiveOrigin.sourcePin] == receipt.pin?.snapshotSHA256)
        #expect(first.messageCount == 4)
        #expect(first.turnCount == 2)
        #expect(first.createdAt == Date(timeIntervalSince1970: 1_772_325_429))
        #expect(first.modifiedAt == Date(timeIntervalSince1970: 1_772_723_846))

        // Order, roles, exact Unicode text, and each stored time format.
        let messages = try bench.repository.messages(sessionID: Self.firstRegression)
        #expect(messages.map(\.content) == PredecessorIndex.firstRegressionContents)
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages.map(\.sequence) == [0, 1, 2, 3])
        #expect(messages.map(\.id) == [
            "\(Self.firstRegression):message:0:uuid-b4-0",
            "\(Self.firstRegression):message:1:uuid-b4-1",
            "\(Self.firstRegression):message:2:uuid-b4-2",
            "\(Self.firstRegression):message:3:uuid-b4-3",
        ])
        let isoMoment = try #require(messages[0].timestamp)
        #expect(abs(isoMoment.timeIntervalSince1970 - 1_772_325_429.123) < 0.000_001)

        let codex = try bench.repository.messages(sessionID: "019c-codex-main")
        #expect(codex.map(\.timestamp) == [
            Date(timeIntervalSince1970: 1_772_325_500), Date(timeIntervalSince1970: 1_772_325_560),
        ])
        let cursor = try bench.repository.messages(sessionID: "bc-cursor-1")
        #expect(cursor.map(\.timestamp) == [nil])
        let openCodeChild = try bench.repository.messages(sessionID: "ses_opencode_child")
        #expect(openCodeChild.map(\.content) == ["Scan the repo for stale handoffs", ""])

        // Every provider, and both parent links.
        let harnesses = try ["019c-codex-main", "droid-main", "bc-cursor-1", "ses_opencode_main"].map {
            try bench.repository.session(id: $0)?.harness
        }
        #expect(harnesses == [.codex, .droid, .cursor, .opencode])
        #expect(try bench.repository.session(id: "019c-codex-child")?.parentID == "019c-codex-main")
        #expect(try bench.repository.session(id: "ses_opencode_child")?.parentID == "ses_opencode_main")
        let sidechain = try #require(try bench.repository.session(id: "claude-sidechain"))
        #expect(sidechain.isChild)
        #expect(sidechain.childType == "sidechain")
        #expect(sidechain.parentID == nil)

        // Native keyword search is built from the stored text.
        let hits = try bench.repository.ftsMatches(query: "ComfyUI", filters: Self.everything)
        #expect(Set(hits.map(\.sessionID)).isSuperset(of: [Self.firstRegression, Self.secondRegression]))
        let saturn = try bench.repository.ftsMatches(query: "Saturn return", filters: Self.everything)
        #expect(saturn.map(\.sessionID) == [Self.secondRegression])
        #expect(try bench.repository.chunks(sessionID: Self.firstRegression).count >= 2)

        // The predecessor is byte-for-byte what it was, and the working copy is gone.
        #expect(try bench.predecessorFingerprint() == before)
        #expect(!FileManager.default.fileExists(atPath: bench.snapshotURL.path))
        #expect(bench.accounting.snapshot().mainThreadStatements == 0)
    }

    @Test func askToolsFindAndReadRetainedConversationsAndOfferNoResume() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        index.close()
        let receipt = await bench.importer().importIfNeeded()
        #expect(receipt.outcome == .complete)

        // The real provider registry: Claude would print a resume command for any id.
        let registry = HolyArchiveProviderRegistry(homeDirectory: bench.root)
        let probe = ArchiveFixtures.session(id: "any-id", harness: .claudeCode)
        #expect(registry.provider(for: .claudeCode)?.resumeCommand(for: probe) == "claude --resume any-id")
        let tools = HolyArchiveResearchTools(
            repository: bench.repository,
            search: HolyArchiveHybridSearch(repository: bench.repository, embedder: nil),
            registry: registry
        )

        let search = try Self.object(await tools.call(
            name: "search_sessions",
            argumentsJSON: #"{"query":"ComfyUI","harness":null,"project":null,"after":null,"before":null,"tags":[],"start":0}"#
        ))
        let found = try #require(search["sessions"] as? [[String: Any]])
        let foundIDs = Set(found.compactMap { $0["session_id"] as? String })
        #expect(foundIDs.isSuperset(of: [Self.firstRegression, Self.secondRegression]))
        let regressions: Set<String> = [Self.firstRegression, Self.secondRegression]
        for session in found {
            guard let id = session["session_id"] as? String, regressions.contains(id) else { continue }
            let reason = session["resume_unavailable_reason"] as? String
            #expect(session["resume_command"] is NSNull)
            #expect(reason?.contains("was not on this Mac when Holy imported it") == true)
            #expect(session["archive_origin"] as? String == "agent-sessions-index")
        }

        let astrology = try Self.object(await tools.call(
            name: "search_sessions",
            argumentsJSON: #"{"query":"astrology video","harness":null,"project":"acme-media","after":null,"before":null,"tags":[],"start":0}"#
        ))
        let astrologyIDs = Set((astrology["sessions"] as? [[String: Any]] ?? []).compactMap { $0["session_id"] as? String })
        #expect(astrologyIDs == [Self.firstRegression, Self.secondRegression])

        let detail = try Self.object(await tools.call(
            name: "get_session", argumentsJSON: #"{"session_id":"\#(Self.firstRegression)"}"#
        ))
        let brief = try #require(detail["session"] as? [String: Any])
        #expect(brief["resume_command"] is NSNull)
        #expect(brief["message_count"] as? Int == 4)
        #expect(brief["project_name"] as? String == "acme-media")
        #expect(brief["harness"] as? String == "claude-code")

        let transcript = try Self.object(await tools.call(
            name: "get_messages",
            argumentsJSON: #"{"session_id":"\#(Self.firstRegression)","role":null,"last_n":null,"around_query":null,"start":0}"#
        ))
        let rows = try #require(transcript["messages"] as? [[String: Any]])
        #expect(rows.compactMap { $0["content"] as? String } == PredecessorIndex.firstRegressionContents)
        #expect(rows.compactMap { $0["sequence"] as? Int } == [0, 1, 2, 3])
        #expect(rows.compactMap { $0["role"] as? String } == ["user", "assistant", "user", "assistant"])
        #expect(transcript["total"] as? Int == 4)

        let around = try Self.object(await tools.call(
            name: "get_messages",
            argumentsJSON: #"{"session_id":"\#(Self.secondRegression)","role":"assistant","last_n":null,"around_query":"ComfyUI","start":0}"#
        ))
        let aroundRows = try #require(around["messages"] as? [[String: Any]])
        #expect(aroundRows.compactMap { $0["content"] as? String } == [PredecessorIndex.secondRegressionContents[1]])

        // The native session a provider file backs still gets its command.
        try bench.repository.replace(
            session: ArchiveFixtures.session(id: "native-claude", harness: .claudeCode), messages: [], chunks: []
        )
        let native = try Self.object(await tools.call(name: "get_session", argumentsJSON: #"{"session_id":"native-claude"}"#))
        let nativeBrief = try #require(native["session"] as? [String: Any])
        #expect(nativeBrief["resume_command"] as? String == "claude --resume native-claude")
        #expect(nativeBrief["resume_unavailable_reason"] is NSNull)
        #expect(nativeBrief["archive_origin"] as? String == "provider-transcript")
    }

    @Test func aCompletedImportIsANoOpAndAForcedRecheckWritesNoHistory() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        try index.seedDurableData()
        index.close()
        let importer = bench.importer()

        let first = await importer.importIfNeeded()
        #expect(first.outcome == .complete)
        #expect(first.written.sessions == 10)
        #expect(first.written.messages == 16)
        let rowsAfterFirst = try bench.rowCounts()

        // The recorded result is returned without a single statement.
        bench.accounting.reset()
        let second = await importer.importIfNeeded()
        #expect(second.outcome == .complete)
        #expect(second.wasNoOp)
        #expect(second.pin == first.pin)
        #expect(bench.accounting.snapshot().statements == 0)
        #expect(try bench.rowCounts() == rowsAfterFirst)

        // A forced run re-pins and re-reads everything, and still has nothing to add.
        bench.accounting.reset()
        let forced = await importer.importIfNeeded(force: true)
        #expect(forced.outcome == .complete)
        #expect(forced.wasNoOp == false)
        #expect(forced.written.total == 0)
        #expect(forced.issues.isEmpty)
        #expect(forced.headline.contains("nothing new to import"))
        #expect(first.headline.contains("10 retained conversations and 16 messages imported"))
        #expect(second.headline.contains("already imported"))
        let writes = bench.accounting.snapshot()
        for table in [
            "archive_sessions", "archive_messages", "archive_chunks", "archive_staged_messages",
            "archive_staged_chunks", "archive_summaries", "archive_annotations",
            "archive_research_chats", "archive_research_messages", "archive_search_history",
            "archive_project_stats",
        ] {
            #expect(writes.rows(table: table) == 0)
        }
        #expect(try bench.rowCounts() == rowsAfterFirst)
        #expect(forced.reconciliation?.retainedTargetDigest == first.reconciliation?.retainedTargetDigest)
    }

    // MARK: Interruption

    @Test func anInterruptedImportResumesFromItsCursorWithoutDuplicates() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        index.close()
        let importer = bench.importer()

        let interrupted = await importer.importIfNeeded(stopAfterSessions: 3)
        #expect(interrupted.outcome == .paused)
        let state = try #require(await importer.storedState())
        #expect(state.status == .importing)
        #expect(state.phase == .sessions)
        #expect(state.cursor == 3)
        #expect(state.written.sessions == 3)
        #expect(try bench.count("archive_sessions") == 3)
        // The pin stays so the next leg reads the same source.
        #expect(FileManager.default.fileExists(atPath: bench.snapshotURL.path))
        #expect(await importer.storedReceipt() == nil)

        let resumed = await importer.importIfNeeded()
        #expect(resumed.outcome == .complete)
        #expect(resumed.pin?.snapshotSHA256 == state.pin.snapshotSHA256)
        #expect(resumed.written.sessions == 9)
        #expect(try bench.count("archive_sessions") == 9)
        #expect(try bench.count("archive_messages") == 16)
        #expect(try bench.scalar("SELECT COUNT(*) FROM (SELECT id FROM archive_messages GROUP BY id HAVING COUNT(*) > 1);") == 0)
        #expect(resumed.reconciliation?.totals.sessionsRetainedExact == 9)
        #expect(!FileManager.default.fileExists(atPath: bench.snapshotURL.path))
    }

    @Test func aCancelledImportKeepsItsProgressAndFinishesOnTheNextRun() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        index.close()
        let importer = bench.importer()

        // Cancelled from inside the run, as a quit would cancel the store's task.
        let cancelled = await Task {
            await importer.importIfNeeded { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }.value
        #expect(cancelled.outcome == .paused)
        let state = try #require(await importer.storedState())
        #expect(state.status == .importing)
        #expect(await importer.storedReceipt() == nil)

        let finished = await importer.importIfNeeded()
        #expect(finished.outcome == .complete)
        #expect(try bench.count("archive_sessions") == 9)
        #expect(try bench.count("archive_messages") == 16)
    }

    // MARK: Sessions both stores hold

    @Test func whatHolysOwnMessagesDoNotProvablyHoldIsStoredBesideTheConversation() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedOverlaps()
        index.close()
        try bench.seedNativeOverlaps()
        let nativeBefore = try bench.repository.messages(sessionIDs: ImportBench.overlapIDs)
        let annotation = try bench.repository.addAnnotation(sessionID: "over-identical", kind: .tag, value: "keep-me")
        let chat = HolyArchiveResearchChat(
            id: "native-chat", title: "Native Ask", createdAt: Date(timeIntervalSince1970: 1_790_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_790_000_100), backend: "openai", model: "gpt-6.1-terra",
            stateJSON: "{}", metadataJSON: "{}"
        )
        try bench.repository.saveChat(chat)

        // "over-file" still has a transcript its provider can read. That
        // excuses nothing: review finding R2.
        let importer = bench.importer(nativeSourceAvailable: { $0.id == "over-file" })
        let receipt = await importer.importIfNeeded()

        #expect(receipt.outcome == .complete)
        #expect(receipt.issues.isEmpty)
        let totals = try #require(receipt.reconciliation).totals
        #expect(totals.sourceSessions == 10)
        #expect(totals.sessionsRetainedExact == 0)
        #expect(totals.sessionsNativeIdentical == 1)
        #expect(totals.sessionsNativeSuperset == 1)
        #expect(totals.sessionsNativeContains == 1)
        #expect(totals.sessionsWithStoredText == 7)
        #expect(totals.sessionsUnresolved == 0)
        #expect(totals.sessionsAccounted == 10)
        #expect(totals.sourceMessageRows == 24)
        #expect(totals.messagesNativeIdentical == 15)
        #expect(totals.messagesNativeContains == 2)
        #expect(totals.messagesStoredBesideNative == 7)
        #expect(totals.messagesUnresolved == 0)
        #expect(totals.messagesAccounted == totals.sourceMessageRows)
        #expect(receipt.written.textSessions == 7)
        #expect(receipt.written.textMessages == 7)
        #expect(receipt.written.sessions == 0)
        #expect(receipt.headline.contains("7 message(s) Holy's own transcripts do not hold word for word stored beside 7 conversation(s)"))

        // Nothing Holy indexed itself is rewritten, in any of the ten.
        #expect(try bench.repository.messages(sessionIDs: ImportBench.overlapIDs) == nativeBefore)
        #expect(try bench.repository.session(id: "over-tail")?.resumeCommand == "codex resume over-tail")
        #expect(Set(receipt.discrepancies.map(\.kind)) == [.storedBesideNative, .heldByContainment])
        #expect(Set(receipt.discrepancies.filter { $0.kind == .storedBesideNative }.map(\.identity)) == [
            "codex:over-whitespace", "codex:over-text", "codex:over-tail", "codex:over-interior", "codex:over-file",
            "codex:over-shorter", "codex:over-unrelated",
        ])
        #expect(receipt.discrepancies.first { $0.kind == .heldByContainment }?.identity == "codex:over-contained")
        #expect(try bench.textSession(of: "over-identical") == nil)
        #expect(try bench.textSession(of: "over-superset") == nil)
        #expect(try bench.textSession(of: "over-contained") == nil)

        // Each message Holy's own rows do not hold is stored word for word,
        // with the role, time and place the predecessor gave it.
        func stored(_ id: String) throws -> [String] { try bench.textMessages(of: id).map(\.content) }
        #expect(try stored("over-whitespace") == ["hello  world\n"])
        #expect(try stored("over-text") == ["open /Users/operator/Custom-Coding/app"])
        #expect(try stored("over-tail") == ["<EXTERNAL SESSION IMPORTED>"])
        #expect(try stored("over-interior") == ["Only the predecessor kept this"])
        #expect(try stored("over-file") == ["<EXTERNAL SESSION IMPORTED>"])
        #expect(try stored("over-shorter") == ["The original answer includes IMPORTANT DETAILS"])
        #expect(try stored("over-unrelated") == ["The legacy-only recovery code is ALPHA"])

        let interior = try #require(try bench.textMessages(of: "over-interior").first)
        #expect(interior.id == "over-interior~agent-sessions-text:message:0:i-lost")
        #expect(interior.role == .user)
        #expect(interior.timestamp == Date(timeIntervalSince1970: PredecessorIndex.overlapEpoch))
        let text = try #require(try bench.textSession(of: "over-interior"))
        #expect(text.id == "over-interior~agent-sessions-text")
        #expect(text.isRetainedFromAgentSessions)
        #expect(text.retainedTextConversationID == "over-interior")
        #expect(text.extra[HolyArchiveOrigin.positions] == "1")
        #expect(text.extra[HolyArchiveOrigin.predecessorMessageCount] == "4")
        #expect(text.extra[HolyArchiveOrigin.sourcePin] == receipt.pin?.snapshotSHA256)
        #expect(text.harness == .codex)
        #expect(text.isChild)
        #expect(text.parentID == "over-interior")
        #expect(text.childType == HolyArchiveOrigin.retainedTextChildType)
        #expect(text.resumeCommand == nil)
        #expect(text.messageCount == 1)
        #expect(text.resumeUnavailableReason?.contains("conversation over-interior") == true)
        #expect(HolyArchiveResumeLaunchSpec.make(for: text) == nil)
        #expect(HolyArchivePresentation.typeLine(for: text, childCount: 0) == "retained text · agent-sessions")
        #expect(try bench.textSession(of: "over-file")?.extra[HolyArchiveOrigin.positions] == "2")

        // Search finds the stored text, and the Archive lists it under its conversation.
        #expect(try bench.repository.ftsMatches(query: "predecessor kept", filters: Self.everything).map(\.sessionID) == ["over-interior~agent-sessions-text"])
        let search = HolyArchiveHybridSearch(repository: bench.repository, embedder: nil)
        let found = try await search.search("IMPORTANT DETAILS", limit: 50)
        #expect(found.results.map(\.session.id) == ["over-shorter"])

        // Ask reaches it from the conversation and reads it.
        let tools = HolyArchiveResearchTools(repository: bench.repository, search: search, registry: .init(providers: []))
        let conversation = try Self.object(await tools.call(name: "get_session", argumentsJSON: #"{"session_id":"over-file"}"#))
        let brief = try #require(conversation["session"] as? [String: Any])
        #expect(brief["retained_text_session_id"] as? String == "over-file~agent-sessions-text")
        #expect((brief["child_ids"] as? [String])?.contains("over-file~agent-sessions-text") == true)
        let read = try Self.object(await tools.call(
            name: "get_messages",
            argumentsJSON: #"{"session_id":"over-file~agent-sessions-text","role":null,"last_n":null,"around_query":null,"start":0}"#
        ))
        #expect((read["messages"] as? [[String: Any]])?.compactMap { $0["content"] as? String } == ["<EXTERNAL SESSION IMPORTED>"])
        let own = try Self.object(await tools.call(
            name: "get_session", argumentsJSON: #"{"session_id":"over-file~agent-sessions-text"}"#
        ))
        let ownBrief = try #require(own["session"] as? [String: Any])
        #expect(ownBrief["resume_command"] is NSNull)
        #expect(ownBrief["archive_origin"] as? String == HolyArchiveOrigin.agentSessionsIndex)
        #expect(ownBrief["parent_id"] as? String == "over-file")
        let plain = try Self.object(await tools.call(name: "get_session", argumentsJSON: #"{"session_id":"over-identical"}"#))
        #expect((plain["session"] as? [String: Any])?["retained_text_session_id"] is NSNull)

        #expect(try bench.repository.annotations(sessionID: "over-identical").map(\.id) == [annotation.id])
        #expect(try bench.repository.chat(id: "native-chat") == chat)

        // A repeat is a no-op, and a forced re-check writes no row twice.
        let counts = try bench.rowCounts()
        bench.accounting.reset()
        let again = await importer.importIfNeeded()
        #expect(again.wasNoOp)
        #expect(bench.accounting.snapshot().statements == 0)
        let forced = await importer.importIfNeeded(force: true)
        #expect(forced.outcome == .complete)
        #expect(forced.written.total == 0)
        #expect(try bench.rowCounts() == counts)

        // Native indexing publishes a conversation again. The text stored
        // beside it is not part of that conversation and is still there.
        try bench.replaceNative(id: "over-file", messages: nativeBefore["over-file"] ?? [])
        #expect(try stored("over-file") == ["<EXTERNAL SESSION IMPORTED>"])
        #expect(try bench.repository.retainedSessionCount(harness: .codex) == 7)
    }

    /// Review finding R3 asks that removed, truncated, replaced or reordered
    /// content can never pass unconditionally. After a complete import, each
    /// is done to a conversation Holy indexed itself; the next check stores
    /// exactly the predecessor messages Holy's rows no longer hold.
    @Test func textThatLeavesHolysOwnMessagesIsStoredOnTheNextCheck() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        for id in ["cut", "short", "swapped", "moved"] {
            try index.session(id: id, harness: "codex")
            for (offset, content) in ["first question", "first answer in full", "second question", "second answer"].enumerated() {
                try index.message(
                    session: id, id: "\(id)-\(offset)", role: offset.isMultiple(of: 2) ? "user" : "assistant",
                    content: content, timestamp: .int64(Int64(PredecessorIndex.overlapEpoch) + Int64(offset)), sequence: offset
                )
            }
        }
        index.close()
        func native(_ id: String, _ contents: [(Int, String)]) -> [HolyArchiveMessage] {
            contents.enumerated().map { place, entry in
                .init(
                    id: "\(id):message:\(place):\(id)-\(entry.0)", sessionID: id,
                    role: entry.0.isMultiple(of: 2) ? .user : .assistant, content: entry.1,
                    timestamp: Date(timeIntervalSince1970: PredecessorIndex.overlapEpoch + Double(entry.0) + 0.5),
                    sequence: place
                )
            }
        }
        let whole = [(0, "first question"), (1, "first answer in full"), (2, "second question"), (3, "second answer")]
        for id in ["cut", "short", "swapped", "moved"] {
            try bench.replaceNative(id: id, messages: native(id, whole))
        }
        let importer = bench.importer()
        let first = await importer.importIfNeeded()
        #expect(first.outcome == .complete)
        #expect(first.reconciliation?.totals.sessionsNativeIdentical == 4)
        #expect(first.written.total == 0)
        #expect(first.discrepancies.isEmpty)

        // Removed, truncated, replaced, reordered.
        try bench.replaceNative(id: "cut", messages: native("cut", [whole[0], whole[2], whole[3]]))
        try bench.replaceNative(id: "short", messages: native("short", [whole[0], (1, "first answer"), whole[2], whole[3]]))
        try bench.replaceNative(id: "swapped", messages: native("swapped", [whole[0], (1, "something else entirely"), whole[2], whole[3]]))
        try bench.replaceNative(id: "moved", messages: native("moved", [whole[0], whole[2], whole[1], whole[3]]))

        let checked = await importer.importIfNeeded(force: true)
        #expect(checked.outcome == .complete)
        #expect(checked.issues.isEmpty)
        let totals = try #require(checked.reconciliation).totals
        #expect(totals.sessionsNativeIdentical == 0)
        #expect(totals.sessionsWithStoredText == 4)
        #expect(totals.messagesStoredBesideNative == 4)
        #expect(totals.messagesNativeIdentical == 12)
        #expect(checked.written.textSessions == 4)
        #expect(Set(checked.discrepancies.map(\.kind)) == [.storedBesideNative])
        #expect(try bench.textMessages(of: "cut").map(\.content) == ["first answer in full"])
        #expect(try bench.textMessages(of: "short").map(\.content) == ["first answer in full"])
        #expect(try bench.textMessages(of: "swapped").map(\.content) == ["first answer in full"])
        // One of the two messages that changed places is out of order.
        let moved = try bench.textMessages(of: "moved").map(\.content)
        #expect(moved == ["first answer in full"] || moved == ["second question"])
        for id in ["cut", "short", "swapped"] {
            #expect(try bench.textSession(of: id)?.extra[HolyArchiveOrigin.positions] == "1")
        }
    }

    @Test func aSessionAlreadyUnderTheTextIdLeavesTheImportIncompleteAndUntouched() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "talk", harness: "codex")
        try index.message(session: "talk", id: "k-0", role: "user", content: "Asked once", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.message(session: "talk", id: "k-1", role: "assistant", content: "Only the predecessor has this", timestamp: .int64(1_772_000_001), sequence: 1)
        index.close()
        try bench.replaceNative(id: "talk", messages: [
            .init(
                id: "talk:message:0:k-0", sessionID: "talk", role: .user, content: "Asked once",
                timestamp: Date(timeIntervalSince1970: 1_772_000_000), sequence: 0
            ),
        ])
        // Something else already lives under the id the stored text would take.
        let squatter = [HolyArchiveMessage(
            id: "talk~agent-sessions-text:message:0:z", sessionID: "talk~agent-sessions-text", role: .user,
            content: "not predecessor text", timestamp: nil, sequence: 0
        )]
        try bench.replaceNative(id: "talk~agent-sessions-text", messages: squatter)

        let receipt = await bench.importer().importIfNeeded()

        #expect(receipt.outcome == .incomplete)
        #expect(receipt.issues.map(\.kind) == [.identityCollision])
        #expect(receipt.issues.first?.identity == "codex:talk")
        #expect(receipt.issues.first?.detail.contains("talk~agent-sessions-text") == true)
        let totals = try #require(receipt.reconciliation).totals
        #expect(totals.sessionsUnresolved == 1)
        #expect(totals.messagesUnresolved == 1)
        #expect(totals.messagesNativeIdentical == 1)
        #expect(totals.messagesAccounted == totals.sourceMessageRows)
        #expect(try bench.repository.messages(sessionID: "talk~agent-sessions-text") == squatter)
        #expect(try bench.repository.session(id: "talk~agent-sessions-text")?.isRetainedFromAgentSessions == false)
        #expect(await bench.importer().storedState()?.status == .incomplete)
    }

    @Test func identifierCollisionsAreNamedAndNeitherSideIsChanged() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "shared-id", harness: "claude-code")
        try index.message(session: "shared-id", id: "c-0", role: "user", content: "Claude asked this", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.session(id: "plain", harness: "codex")
        try index.message(session: "plain", id: "p-0", role: "user", content: "Imported normally", timestamp: .int64(1_772_000_100), sequence: 0)
        try index.chat(id: "shared-chat", title: "Predecessor chat", createdAt: 1_778_000_000)
        try index.chatMessage(chat: "shared-chat", sequence: 0, role: "user", content: "Predecessor question", createdAt: 1_778_000_001)
        index.close()

        let nativeMessages = [
            HolyArchiveMessage(
                id: "shared-id:message:0:n-0", sessionID: "shared-id", role: .user,
                content: "Codex asked something else", timestamp: Date(timeIntervalSince1970: 1_790_000_000), sequence: 0
            ),
        ]
        try bench.repository.replace(session: ArchiveFixtures.session(id: "shared-id", harness: .codex), messages: nativeMessages, chunks: [])
        let nativeChat = HolyArchiveResearchChat(
            id: "shared-chat", title: "Holy chat", createdAt: Date(timeIntervalSince1970: 1_790_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_790_000_000), backend: "anthropic", model: "claude-fable-5-2",
            stateJSON: "{}", metadataJSON: "{}"
        )
        try bench.repository.saveChat(nativeChat)
        _ = try bench.repository.appendResearchMessage(chatID: "shared-chat", role: .user, content: "Holy question")

        let receipt = await bench.importer().importIfNeeded()

        #expect(receipt.outcome == .incomplete)
        let collisions = receipt.issues.filter { $0.kind == .identityCollision }
        #expect(Set(collisions.map(\.table)) == ["sessions", "chats"])
        #expect(collisions.first { $0.table == "sessions" }?.identity == "claude-code:shared-id")
        #expect(receipt.reconciliation?.totals.sessionsUnresolved == 1)
        #expect(receipt.reconciliation?.totals.sessionsRetainedExact == 1)

        #expect(try bench.repository.session(id: "shared-id")?.harness == .codex)
        #expect(try bench.repository.messages(sessionID: "shared-id") == nativeMessages)
        #expect(try bench.repository.chat(id: "shared-chat") == nativeChat)
        #expect(try bench.repository.researchMessages(chatID: "shared-chat").map(\.content) == ["Holy question"])
        #expect(try bench.repository.messages(sessionID: "plain").map(\.content) == ["Imported normally"])
        // Nothing a later run could clear by itself, so it does not retry unprompted.
        #expect(await bench.importer().storedState()?.retryOnNextTrigger == false)
    }

    // MARK: Failing input

    @Test func malformedAndUnsupportedRowsLeaveAnHonestIncompleteResult() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "good", harness: "codex")
        try index.message(session: "good", id: "g-0", role: "user", content: "A sound row", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.session(id: "bad-utf8", harness: "codex")
        try index.message(session: "bad-utf8", id: "b-0", role: "user", content: "Readable first row", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.execute(
            "INSERT INTO messages(id, session_id, role, content, timestamp, sequence) VALUES ('b-1', 'bad-utf8', 'assistant', CAST(x'41FF42' AS TEXT), 1772000001, 1);"
        )
        try index.session(id: "has-nul", harness: "codex")
        try index.execute(
            "INSERT INTO messages(id, session_id, role, content, timestamp, sequence) VALUES ('n-0', 'has-nul', 'user', CAST(x'410042' AS TEXT), 1772000002, 0);"
        )
        try index.session(id: "odd-role", harness: "codex")
        try index.message(session: "odd-role", id: "r-0", role: "narrator", content: "Once upon a time", timestamp: .int64(1_772_000_003), sequence: 0)
        try index.session(id: "odd-time", harness: "codex")
        try index.message(session: "odd-time", id: "t-0", role: "user", content: "When", timestamp: .text("last Tuesday"), sequence: 0)
        try index.session(id: "unknown-harness", harness: "windsurf")
        try index.message(session: "unknown-harness", id: "w-0", role: "user", content: "From another tool", timestamp: .int64(1_772_000_004), sequence: 0)
        try index.execute("INSERT INTO annotations(session_id, timestamp, type, value, source) VALUES ('good', '2026-05-18T16:44:15Z', 'bookmark', 'page 4', 'manual');")
        try index.execute("CREATE TABLE mystery (note TEXT);")
        try index.execute("INSERT INTO mystery VALUES ('nobody classified this');")
        try index.execute("ALTER TABLE sessions ADD COLUMN mood TEXT;")
        index.close()
        let importer = bench.importer()

        let receipt = await importer.importIfNeeded()

        #expect(receipt.outcome == .incomplete)
        let byIdentity = Dictionary(grouping: receipt.issues, by: \.identity)
        #expect(byIdentity["codex:bad-utf8"]?.map(\.kind) == [.malformedRow])
        #expect(byIdentity["codex:has-nul"]?.first?.detail.contains("NUL byte") == true)
        #expect(byIdentity["codex:odd-role"]?.first?.detail.contains("narrator") == true)
        #expect(byIdentity["codex:odd-time"]?.first?.detail.contains("last Tuesday") == true)
        #expect(byIdentity["windsurf:unknown-harness"]?.map(\.kind) == [.unsupportedRow])
        #expect(receipt.issues.contains { $0.kind == .unsupportedRow && $0.table == "annotations" })
        #expect(receipt.issues.contains { $0.kind == .unclassifiedTable && $0.table == "mystery" })
        #expect(receipt.issues.contains { $0.kind == .unclassifiedColumn && $0.table == "sessions" && $0.identity == "mood" })
        #expect(receipt.headline.contains("incomplete"))

        // A session with one unreadable row is not imported in part.
        #expect(try bench.repository.session(id: "bad-utf8") == nil)
        #expect(try bench.repository.session(id: "has-nul") == nil)
        #expect(try bench.repository.session(id: "unknown-harness") == nil)
        #expect(try bench.repository.messages(sessionID: "good").map(\.content) == ["A sound row"])
        let totals = try #require(receipt.reconciliation).totals
        #expect(totals.sourceSessions == 6)
        #expect(totals.sessionsRetainedExact == 1)
        #expect(totals.sessionsUnresolved == 5)
        #expect(totals.sessionsAccounted == 6)
        #expect(totals.messagesAccounted == totals.sourceMessageRows)

        // The same source is not ground through again; the recorded result stands.
        bench.accounting.reset()
        let again = await importer.importIfNeeded()
        #expect(again.outcome == .incomplete)
        #expect(again.wasNoOp)
        #expect(again.issues == receipt.issues)
        #expect(bench.accounting.snapshot().statements == 0)

        // Once the source changes, the import runs again and can finish.
        let repair = try bench.predecessor(create: false)
        for statement in [
            "DELETE FROM sessions WHERE id IN ('bad-utf8', 'has-nul', 'odd-role', 'odd-time', 'unknown-harness');",
            "DELETE FROM messages WHERE session_id IN ('bad-utf8', 'has-nul', 'odd-role', 'odd-time', 'unknown-harness');",
            "DELETE FROM annotations WHERE type = 'bookmark';",
            "DROP TABLE mystery;",
            "ALTER TABLE sessions DROP COLUMN mood;",
        ] {
            try repair.execute(statement)
        }
        repair.close()
        let repaired = await importer.importIfNeeded()
        #expect(repaired.outcome == .complete)
        #expect(repaired.wasNoOp == false)
        #expect(repaired.issues.isEmpty)
    }

    @Test func aNewerPredecessorSchemaImportsNothing() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "future", harness: "codex")
        try index.message(session: "future", id: "f-0", role: "user", content: "From schema five", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.execute("INSERT INTO schema_meta(version, description) VALUES (5, 'Schema version 5');")
        index.close()

        let receipt = await bench.importer().importIfNeeded()

        #expect(receipt.outcome == .incomplete)
        #expect(receipt.issues.map(\.kind) == [.unsupportedSchema])
        #expect(receipt.reconciliation == nil)
        #expect(try bench.count("archive_sessions") == 0)
        #expect(receipt.written.total == 0)
    }

    @Test func aMissingPredecessorIsNotAnError() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let receipt = await bench.importer().importIfNeeded()
        #expect(receipt.outcome == .sourceAbsent)
        #expect(await bench.importer().storedState() == nil)
        #expect(bench.accounting.snapshot().statements == 0)
    }

    // MARK: Durable user data

    @Test func annotationsChatsTitlesAndSearchHistoryArriveOnceAndNativeDataWins() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        try index.seedDurableData()
        index.close()
        // Holy already titled this session itself.
        var native = ArchiveFixtures.session(id: "native-titled", harness: .codex)
        native.summary = "Holy's own title"
        try bench.repository.replace(session: native, messages: [], chunks: [])
        let importer = bench.importer()

        let receipt = await importer.importIfNeeded()
        #expect(receipt.outcome == .complete)
        #expect(receipt.issues.isEmpty)

        // Notes and tags, with the time the predecessor wrote, to the microsecond.
        let notes = try bench.repository.annotations(sessionID: Self.firstRegression)
        #expect(notes.map(\.value) == ["taxes, JT loan, etc.", "breakthrough"])
        #expect(notes.map(\.kind) == [.note, .tag])
        #expect(notes.map(\.source) == ["manual", "hook"])
        #expect(abs(notes[0].timestamp.timeIntervalSince1970 - 1_778_610_463.962_629) < 0.000_001)
        // No stored time: the session's last activity, and the receipt says so.
        let undated = try bench.repository.annotations(sessionID: "019c-codex-main")
        #expect(undated.map(\.timestamp) == [Date(timeIntervalSince1970: 1_772_325_560)])
        #expect(receipt.discrepancies.contains { $0.kind == .annotationTimestampAbsent })

        // The Ask chat, every row, with tool output where Holy's readers look for it.
        let chat = try #require(try bench.repository.chat(id: "legacy-chat"))
        #expect(chat.title == "which session set up ComfyUI")
        #expect(chat.createdAt == Date(timeIntervalSince1970: 1_778_193_826))
        #expect(chat.stateJSON == #"{"response_id": "resp_legacy"}"#)
        #expect(chat.metadataJSON == #"{"reasoning_effort": "low"}"#)
        let chatRows = try bench.repository.researchMessages(chatID: "legacy-chat")
        #expect(chatRows.map(\.role) == [.user, .assistant, .tool, .assistant])
        #expect(chatRows[2].content == #"{"count": 1}"#)
        #expect(chatRows[2].toolOutputJSON == #"{"count": 1}"#)
        #expect(chatRows[1].toolCallJSON == #"{"name": "search_sessions"}"#)
        #expect(chatRows[3].citedSessionIDs == [Self.firstRegression])
        #expect(try bench.repository.chat(id: "stateless-chat")?.stateJSON == "{}")

        // Titles keep the model that wrote them; Holy's own title is never replaced.
        #expect(try bench.repository.session(id: Self.firstRegression)?.summary == "Set up ComfyUI for astrology video")
        #expect(try bench.text("SELECT model FROM archive_summaries WHERE session_id = '\(Self.firstRegression)';") == "gpt-5.2")
        #expect(try bench.scalar("SELECT created_at FROM archive_summaries WHERE session_id = '\(Self.firstRegression)';") == 1_770_395_030)
        #expect(try bench.repository.session(id: "native-titled")?.summary == "Holy's own title")
        #expect(receipt.discrepancies.contains { $0.kind == .summaryDiffers && $0.identity == "codex:native-titled" })

        #expect(try bench.count("archive_search_history") == 2)
        #expect(try bench.text("SELECT query FROM archive_search_history ORDER BY timestamp LIMIT 1;") == "convert old claude transcripts")

        let reconciliation = try #require(receipt.reconciliation)
        #expect(reconciliation.annotations == .init(source: 3, present: 3, nativeDiffers: 0, unresolved: 0))
        #expect(reconciliation.chats == .init(source: 2, present: 2, nativeDiffers: 0, unresolved: 0))
        #expect(reconciliation.chatMessages == .init(source: 4, present: 4, nativeDiffers: 0, unresolved: 0))
        #expect(reconciliation.searchHistory == .init(source: 2, present: 2, nativeDiffers: 0, unresolved: 0))
        #expect(reconciliation.summaries == .init(source: 2, present: 1, nativeDiffers: 1, unresolved: 0))

        // A chat continued in Holy keeps what it gained when the import is checked again.
        _ = try bench.repository.appendResearchMessage(chatID: "legacy-chat", role: .user, content: "and the follow-up?")
        let counts = try bench.rowCounts()
        let forced = await importer.importIfNeeded(force: true)
        #expect(forced.outcome == .complete)
        #expect(forced.written.total == 0)
        #expect(try bench.rowCounts() == counts)
        #expect(try bench.repository.researchMessages(chatID: "legacy-chat").last?.content == "and the follow-up?")
    }

    @Test func anEmbeddingIsKeptOnlyForIdenticalChunkTextAndNoModelIsAsked() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "embedded", harness: "codex")
        try index.message(session: "embedded", id: "e-0", role: "user", content: "Tune the ComfyUI sampler", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.message(session: "embedded", id: "e-1", role: "assistant", content: "Sampler tuned.", timestamp: .int64(1_772_000_060), sequence: 1)
        let vector: [Float] = [0.125, -0.5, 0.75, 1]
        // The turn chunk both chunkers render the same way, and a summary chunk they do not.
        try index.chunk(
            session: "embedded", index: 1, type: "turn",
            content: "[user]: Tune the ComfyUI sampler\n\n[assistant]: Sampler tuned.",
            embedding: HolyArchiveRepository.embeddingData(vector), model: "text-embedding-3-small"
        )
        try index.chunk(
            session: "embedded", index: 0, type: "summary", content: "Project: holy-ghostty\nPath: /project",
            embedding: HolyArchiveRepository.embeddingData([9, 9, 9, 9]), model: "text-embedding-3-small"
        )
        index.close()

        let receipt = await bench.importer().importIfNeeded()

        #expect(receipt.outcome == .complete)
        #expect(receipt.written.embeddingsKept == 1)
        #expect(receipt.written.chunksWithoutEmbedding == receipt.written.chunks - 1)
        let turn = try #require(try bench.repository.chunks(sessionID: "embedded", type: .turn).first)
        #expect(turn.embedding == vector)
        #expect(turn.embeddingModel == "text-embedding-3-small")
        let summary = try #require(try bench.repository.chunks(sessionID: "embedded", type: .summary).first)
        #expect(summary.embedding == nil)
        #expect(try bench.repository.embeddingRows().map(\.chunkID) == [turn.id])
    }

    // MARK: The predecessor is only read

    @Test func committedWriteAheadLogContentIsImportedAndThePredecessorIsNotWritten() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "checkpointed", harness: "codex")
        try index.message(session: "checkpointed", id: "k-0", role: "user", content: "In the main file", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        // Committed, and still only in the write-ahead log while this writer stays open.
        try index.execute("PRAGMA wal_autocheckpoint = 0;")
        try index.session(id: "wal-only", harness: "codex")
        try index.message(session: "wal-only", id: "w-0", role: "user", content: "Committed to the log alone", timestamp: .int64(1_772_000_100), sequence: 0)
        let walBytes = try #require(
            try FileManager.default.attributesOfItem(atPath: bench.predecessorURL.path + "-wal")[.size] as? NSNumber
        )
        #expect(walBytes.intValue > 0)
        let before = try bench.predecessorFingerprint()

        let receipt = await bench.importer().importIfNeeded()

        #expect(receipt.outcome == .complete)
        #expect(try bench.repository.messages(sessionID: "wal-only").map(\.content) == ["Committed to the log alone"])
        #expect(try bench.repository.messages(sessionID: "checkpointed").map(\.content) == ["In the main file"])
        #expect(try bench.predecessorFingerprint() == before)
        // The predecessor's own writer is unaffected and its rows are all still there.
        try index.message(session: "wal-only", id: "w-1", role: "assistant", content: "Written after the import", timestamp: .int64(1_772_000_200), sequence: 1)
        #expect(try index.scalar("SELECT COUNT(*) FROM messages;") == 3)
        index.close()
    }

    @Test func aPredecessorWithNoLogFilesIsReadAsImmutableAndGainsNone() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        try index.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        index.close()
        // What a cleanly closed index, or a plain copy of one, looks like:
        // WAL mode in its header and no -wal or -shm beside it.
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: bench.predecessorURL.path + suffix)
        }
        let directory = bench.predecessorURL.deletingLastPathComponent().path
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory) == ["sessions.db"])
        let before = try bench.predecessorFingerprint()

        let receipt = await bench.importer().importIfNeeded()

        #expect(receipt.outcome == .complete)
        #expect(receipt.pin?.sourceAccess == .immutable)
        #expect(receipt.reconciliation?.totals.sessionsRetainedExact == 9)
        #expect(try bench.predecessorFingerprint() == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory) == ["sessions.db"])
    }

    @Test func aLogWithoutItsIndexIsReadInPlaceOrRefusedAndNeverRewritten() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        try index.execute("PRAGMA wal_autocheckpoint = 0;")
        try index.session(id: "in-the-log", harness: "codex")
        try index.message(session: "in-the-log", id: "l-0", role: "user", content: "Committed to the log", timestamp: .int64(1_772_000_000), sequence: 0)
        // The database and its log, carried off twice without the index a reader needs.
        var copies: [URL] = []
        for name in ["stranded", "sealed"] {
            let copy = bench.root.appendingPathComponent("\(name)/sessions.db")
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: bench.predecessorURL, to: copy)
            try FileManager.default.copyItem(atPath: bench.predecessorURL.path + "-wal", toPath: copy.path + "-wal")
            copies.append(copy)
        }
        index.close()
        func bytes(_ url: URL) throws -> [Data] {
            try ["", "-wal"].map { try Data(contentsOf: URL(fileURLWithPath: url.path + $0)) }
        }

        // A read-only connection indexes the log beside it and reads what it committed.
        let stranded = copies[0]
        let before = try bytes(stranded)
        let receipt = await bench.importer(source: stranded).importIfNeeded()
        #expect(receipt.outcome == .complete)
        #expect(receipt.pin?.sourceAccess == .readOnly)
        #expect(try bench.repository.messages(sessionID: "in-the-log").map(\.content) == ["Committed to the log"])
        #expect(try bytes(stranded) == before)
        let strandedFiles = try FileManager.default.contentsOfDirectory(atPath: stranded.deletingLastPathComponent().path)
        #expect(strandedFiles.sorted() == ["sessions.db", "sessions.db-shm", "sessions.db-wal"])

        // Where the folder cannot take that index, the log is not read around and not recovered.
        let second = try ImportBench()
        defer { second.cleanup() }
        let sealed = copies[1]
        let sealedDirectory = sealed.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sealedDirectory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealedDirectory) }
        let sealedBefore = try bytes(sealed)
        let refused = await second.importer(source: sealed).importIfNeeded()
        #expect(refused.outcome == .failed)
        #expect(refused.detail?.contains("write-ahead log") == true)
        #expect(refused.headline.contains("could not run"))
        #expect(try second.count("archive_sessions") == 0)
        #expect(await second.importer(source: sealed).storedState() == nil)
        #expect(try bytes(sealed) == sealedBefore)
        let sealedFiles = try FileManager.default.contentsOfDirectory(atPath: sealedDirectory)
        #expect(sealedFiles.sorted() == ["sessions.db", "sessions.db-wal"])
    }

    @Test func aStrictlyReadOnlyConnectionRefusesEveryWrite() throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "only", harness: "codex")
        index.close()

        let reader = try HolyArchivePredecessorDatabase(url: bench.predecessorURL)
        #expect(try reader.scalarInt64("SELECT COUNT(*) FROM sessions;") == 1)
        #expect(throws: HolyArchivePredecessorError.self) {
            try reader.query("DELETE FROM sessions;") { _ in }
        }
        #expect(throws: HolyArchivePredecessorError.self) {
            try reader.query("CREATE TABLE intruder (x);") { _ in }
        }
        #expect(try reader.scalarInt64("SELECT COUNT(*) FROM sessions;") == 1)
    }

    // MARK: Retained sessions and native indexing

    @Test func retainedSessionsSurviveIndexingAndDoNotHideANativeBacklog() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        // Two Codex transcripts on disk: one indexed, one old and never indexed.
        let indexedURL = bench.root.appendingPathComponent("indexed.jsonl")
        let backlogURL = bench.root.appendingPathComponent("backlog.jsonl")
        for url in [indexedURL, backlogURL] {
            try Data("fixture\n".utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -30 * 24 * 3_600)], ofItemAtPath: url.path
            )
        }
        var indexed = ArchiveFixtures.session(id: "native-indexed", harness: .codex)
        indexed = indexed.at(indexedURL.path)
        let backlog = ArchiveFixtures.session(id: "native-backlog", harness: .codex).at(backlogURL.path)
        let provider = ImportFixtureProvider(root: bench.root, sessions: [indexed, backlog])
        let nativeIndexer = HolyArchiveIndexer(
            repository: bench.repository, registry: .init(providers: [provider]), pacer: .init(budget: .unthrottled)
        )
        _ = await nativeIndexer.indexPaths(provider: provider, paths: [indexedURL])
        #expect(try bench.count("archive_sessions") == 1)

        let index = try bench.predecessor()
        for number in 0..<4 {
            try index.session(id: "retained-\(number)", harness: "codex")
            try index.message(
                session: "retained-\(number)", id: "r\(number)-0", role: "user",
                content: "Retained conversation \(number)", timestamp: .int64(1_772_000_000), sequence: 0
            )
        }
        index.close()
        let receipt = await bench.importer().importIfNeeded()
        #expect(receipt.outcome == .complete)
        #expect(try bench.repository.retainedSessionCount(harness: .codex) == 4)

        // The startup pass still sees one file more than it has indexed.
        let startup = await nativeIndexer.incrementalUpdate(maxAgeHours: HolyArchiveIndexer.startupWindowHours)
        #expect(startup.failures.isEmpty)
        #expect(try bench.repository.session(id: "native-backlog") != nil)

        let rebuild = await nativeIndexer.fullReindex()
        #expect(rebuild.failures.isEmpty)
        for number in 0..<4 {
            let retained = try #require(try bench.repository.session(id: "retained-\(number)"))
            #expect(retained.isRetainedFromAgentSessions)
            #expect(retained.resumeCommand == nil)
            #expect(try bench.repository.messages(sessionID: retained.id).map(\.content) == ["Retained conversation \(number)"])
        }
        #expect(try bench.repository.ftsMatches(query: "Retained conversation", filters: Self.everything).count == 4)
    }

    @Test func aTranscriptStillOnDiskIsIndexedByItsProviderAndNotImportedAsACopy() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        // The predecessor indexed this transcript; Holy never did, and the file is still here.
        let transcript = bench.root.appendingPathComponent("still-here.jsonl")
        try Data("fixture\n".utf8).write(to: transcript)
        // The provider reads the message at the second the predecessor stored.
        let onDisk = ArchiveFixtures.session(
            id: "still-here", harness: .codex, firstPrompt: "Parsed from the transcript", activity: 1_772_000_060
        ).at(transcript.path)
        let provider = ImportFixtureProvider(root: bench.root, sessions: [onDisk])
        let index = try bench.predecessor()
        try index.session(id: "still-here", harness: "codex", filePath: transcript.path)
        try index.message(session: "still-here", id: "still-here-u", role: "user", content: "Parsed from the transcript", timestamp: .int64(1_772_000_000), sequence: 0)
        try index.session(id: "gone", harness: "codex")
        try index.message(session: "gone", id: "gone-u", role: "user", content: "Only the index has this", timestamp: .int64(1_772_000_100), sequence: 0)
        index.close()

        let receipt = await bench.importer(registry: .init(providers: [provider]), nativeSourceAvailable: nil).importIfNeeded()

        #expect(receipt.outcome == .complete)
        #expect(receipt.written.sessions == 1)
        #expect(receipt.written.sessionsIndexedFromTranscript == 1)
        let native = try #require(try bench.repository.session(id: "still-here"))
        #expect(native.isRetainedFromAgentSessions == false)
        #expect(native.resumeCommand == "codex resume still-here")
        #expect(native.resumeUnavailableReason == nil)
        #expect(try bench.repository.messages(sessionID: "still-here").map(\.id) == ["still-here:message:0:still-here-u"])
        let retained = try #require(try bench.repository.session(id: "gone"))
        #expect(retained.isRetainedFromAgentSessions)
        #expect(retained.resumeCommand == nil)
        let totals = try #require(receipt.reconciliation).totals
        #expect(totals.sessionsRetainedExact == 1)
        #expect(totals.sessionsNativeIdentical == 1)
        #expect(receipt.written.textSessions == 0)
        #expect(try bench.textSession(of: "still-here") == nil)
    }

    @Test func aRetainedSessionIsNeverARestoreCandidateOrAResumeLaunch() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "retained", harness: "codex", project: "/project/holy-ghostty", timestamp: 1_700_000_000, end: 1_700_000_060)
        try index.message(session: "retained", id: "r-0", role: "user", content: "Retained", timestamp: .int64(1_700_000_000), sequence: 0)
        index.close()
        try bench.repository.replace(
            session: ArchiveFixtures.session(id: "native", harness: .codex, activity: 1_700_000_050), messages: [], chunks: []
        )
        let receipt = await bench.importer().importIfNeeded()
        #expect(receipt.outcome == .complete)

        let candidates = try bench.repository.resolveCandidates(
            projectPath: "/project/holy-ghostty", harness: .codex, near: Date(timeIntervalSince1970: 1_700_000_050)
        )
        #expect(candidates.map(\.id) == ["native"])

        let retained = try #require(try bench.repository.session(id: "retained"))
        #expect(HolyArchiveResumeLaunchSpec.make(for: retained) == nil)
        let native = try #require(try bench.repository.session(id: "native"))
        #expect(HolyArchiveResumeLaunchSpec.make(for: native) != nil)
        #expect(HolyArchivePresentation.sourceDetail(for: retained) == "This Mac · retained from agent-sessions")
        #expect(HolyArchivePresentation.sourceDetail(for: native) == "This Mac")
    }

    // MARK: Pacing

    @Test func writesArePacedInBoundedBatchesOffTheMainThread() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.session(id: "long", harness: "codex")
        for number in 0..<7 {
            try index.message(
                session: "long", id: "l-\(number)", role: number.isMultiple(of: 2) ? "user" : "assistant",
                content: "Message number \(number)", timestamp: .int64(1_772_000_000 + Int64(number)), sequence: number
            )
        }
        index.close()
        let recorder = ImportSleepRecorder()
        // One row per millisecond, two rows to a transaction: a yield's nap is its row count.
        let budget = HolyArchiveWriteBudget(
            rowsPerTransaction: 2, foregroundRowsPerSecond: 1_000, backgroundRowsPerSecond: 1_000,
            checkpointEveryRows: 4, maximumPauseNanoseconds: 60_000_000_000
        )
        let pacer = HolyArchiveWritePacer(budget: budget, isForeground: { true }, sleep: { await recorder.record($0) })

        let receipt = await bench.importer(pacer: pacer).importIfNeeded()

        #expect(receipt.outcome == .complete)
        let rows = await recorder.values.map { Int($0 / 1_000_000) }
        let chunkCount = try bench.count("archive_chunks")
        // Seven messages staged two at a time, then the one atomic publish of the session.
        #expect(Array(rows.prefix(4)) == [2, 2, 2, 1])
        #expect(rows.contains(1 + 7 + chunkCount))
        let writes = bench.accounting.snapshot()
        #expect(writes.mainThreadStatements == 0)
        #expect(writes.rows(table: "archive_messages", verb: .insert) == 7)
        #expect(writes.statements(table: "wal") >= 1)
    }

    // MARK: Alignment

    @Test func aMessageIsHeldOnlyWhereItsBytesRoleOrderAndTimeAreProven() {
        typealias Aligner = HolyArchivePredecessorAligner
        func predecessor(
            _ id: String, _ role: HolyArchiveMessageRole, _ content: String, at time: Double? = nil
        ) -> HolyArchivePredecessorMessage {
            .init(id: id, role: role, content: content, timestamp: time.map(Date.init(timeIntervalSince1970:)))
        }
        func native(
            _ offset: Int, _ provider: String, _ role: HolyArchiveMessageRole, _ content: String, at time: Double? = nil
        ) -> HolyArchiveMessage {
            .init(
                id: "s:message:\(offset):\(provider)", sessionID: "s", role: role, content: content,
                timestamp: time.map(Date.init(timeIntervalSince1970:)), sequence: offset
            )
        }

        // Review finding R1, first case: different ids, the same place and
        // role, unrelated text. A position proves nothing.
        let unrelated = Aligner.align(
            predecessor: [predecessor("old-0", .user, "The legacy-only recovery code is ALPHA")],
            native: [native(0, "new-0", .user, "An unrelated request about BRAVO")]
        )
        #expect(unrelated.coverage == [.unheld])
        #expect(unrelated.nativeOnly == 1)

        // R1, second case: the same provider id, a shorter native rendition.
        let shorter = Aligner.align(
            predecessor: [predecessor("m0", .assistant, "The original answer includes IMPORTANT DETAILS")],
            native: [native(0, "m0", .assistant, "The original answer")]
        )
        #expect(shorter.coverage == [.unheld])

        // The same id and a path that differs, or only whitespace that
        // differs, between identical neighbours: still not the same bytes.
        let variants = Aligner.align(
            predecessor: [
                predecessor("m0", .user, "open /new/path"), predecessor("m1", .assistant, "x  y\n"),
                predecessor("m2", .user, "bye"),
            ],
            native: [native(0, "m0", .user, "open /old/path"), native(1, "m1", .assistant, "x y"), native(2, "m2", .user, "bye")]
        )
        #expect(variants.coverage == [.unheld, .unheld, .identical(native: 2)])
        #expect(variants.unheld == [0, 1])
        #expect(variants.nativeOnly == 2)

        // A longer native message that holds the predecessor's bytes holds
        // the message. Two pieces of one message are held in order, once each.
        let contained = Aligner.align(
            predecessor: [predecessor("p0", .user, "ask"), predecessor("p1", .assistant, "Part one."), predecessor("p2", .assistant, "Part two.")],
            native: [native(0, "n0", .user, "ask"), native(1, "n1", .assistant, "Part one.\nPart two.")]
        )
        #expect(contained.coverage == [.identical(native: 0), .contained(native: 1), .contained(native: 1)])
        #expect(contained.contained == 2)
        #expect(contained.nativeOnly == 0)
        let backwards = Aligner.align(
            predecessor: [predecessor("p2", .assistant, "Part two."), predecessor("p1", .assistant, "Part one.")],
            native: [native(0, "n1", .assistant, "Part one.\nPart two.")]
        )
        #expect(backwards.coverage == [.contained(native: 0), .unheld])
        // The same bytes cannot hold two messages.
        let overlapping = Aligner.align(
            predecessor: [predecessor("p1", .assistant, "ab"), predecessor("p2", .assistant, "ba")],
            native: [native(0, "n1", .assistant, "aba")]
        )
        #expect(overlapping.coverage == [.contained(native: 0), .unheld])
        let twice = Aligner.align(
            predecessor: [predecessor("p1", .user, "ab"), predecessor("p2", .user, "ab")],
            native: [native(0, "n1", .user, "abab")]
        )
        #expect(twice.coverage == [.contained(native: 0), .contained(native: 0)])

        // A message sent twice that Holy holds once is held once.
        let repeated = Aligner.align(
            predecessor: [predecessor("p1", .user, "again"), predecessor("p2", .user, "again")],
            native: [native(0, "n1", .user, "again")]
        )
        #expect(repeated.identical == 1)
        #expect(repeated.unheld.count == 1)

        // Rows in another order: what cannot be placed in order is not held.
        let reordered = Aligner.align(
            predecessor: [predecessor("m0", .user, "one"), predecessor("m2", .user, "three"), predecessor("m1", .assistant, "two")],
            native: [native(0, "m0", .user, "one"), native(1, "m1", .assistant, "two"), native(2, "m2", .user, "three")]
        )
        #expect(reordered.identical == 2)
        #expect(reordered.unheld.count == 1)

        // Another role is another message; a row with no text holds nothing.
        let mixed = Aligner.align(
            predecessor: [predecessor("m0", .user, "ask"), predecessor("m1", .assistant, ""), predecessor("m2", .assistant, "answer")],
            native: [native(0, "m0", .user, "ask"), native(1, "x", .user, "answer")]
        )
        #expect(mixed.coverage == [.identical(native: 0), .emptyOmitted, .unheld])
        #expect(mixed.nativeOnly == 1)

        // Swift calls these two strings equal. Their bytes differ.
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        #expect(composed == decomposed)
        #expect(Aligner.sameBytes(composed, decomposed) == false)
        let normalization = Aligner.align(
            predecessor: [predecessor("m0", .user, composed)], native: [native(0, "m0", .user, decomposed)]
        )
        #expect(normalization.coverage == [.unheld])

        // Time. The predecessor stored whole seconds or milliseconds; Holy
        // holds the message when its own time carries exactly that.
        let second = 1_772_000_000.0
        func held(_ stored: Double?, _ own: Double?) -> Bool {
            Aligner.align(
                predecessor: [predecessor("m0", .user, "same text", at: stored)],
                native: [native(0, "m0", .user, "same text", at: own)]
            ).coverage == [.identical(native: 0)]
        }
        #expect(held(second, second))
        #expect(held(second, second + 0.999))
        #expect(held(second, second + 1) == false)
        #expect(held(second, second - 0.001) == false)
        #expect(held(second + 0.733, second + 0.733_000_2))
        #expect(held(second + 0.733, second + 0.734) == false)
        #expect(held(nil, second))
        #expect(held(nil, nil))
        #expect(held(second, nil) == false)
        // The same text at another time, in a longer run, is another message.
        let retimed = Aligner.align(
            predecessor: [
                predecessor("m0", .user, "continue", at: second), predecessor("m1", .assistant, "done", at: second + 5),
            ],
            native: [native(0, "m0", .user, "continue", at: second + 60), native(1, "m1", .assistant, "done", at: second + 5.5)]
        )
        #expect(retimed.coverage == [.unheld, .identical(native: 1)])

        #expect(Aligner.occurrence(of: Array("ab".utf8), in: Array("abab".utf8), from: 0) == 0)
        #expect(Aligner.occurrence(of: Array("ab".utf8), in: Array("abab".utf8), from: 1) == 2)
        #expect(Aligner.occurrence(of: Array("ab".utf8), in: Array("abab".utf8), from: 3) == nil)
        #expect(Aligner.occurrence(of: [], in: Array("abab".utf8), from: 0) == nil)
    }

    @Test func predecessorTimesParseInEveryStoredForm() {
        typealias Time = HolyArchivePredecessorTime
        #expect(Time.parse(text: "2026-05-18T16:44:15Z") == .date(Date(timeIntervalSince1970: 1_779_122_655)))
        guard case let .date(micro) = Time.parse(text: "2026-05-12T18:27:43.962629+00:00") else {
            Issue.record("A microsecond isoformat() time did not parse")
            return
        }
        #expect(abs(micro.timeIntervalSince1970 - 1_778_610_463.962_629) < 0.000_001)
        #expect(Time.parse(text: "1772325429") == .date(Date(timeIntervalSince1970: 1_772_325_429)))
        #expect(Time.parse(text: "1772325429123") == .date(Date(timeIntervalSince1970: 1_772_325_429.123)))
        #expect(Time.parse(text: "  ") == .absent)
        #expect(Time.parse(text: "last Tuesday") == .unreadable("last Tuesday"))
    }

    // MARK: The Archive's own trigger

    @Test func aTestHostIsNeverHandedTheOperatorsIndexByDefault() throws {
        // The decision the store's initializer makes for a database it was
        // handed no index for.
        try #require(HolyArchiveProviderCredentials.isHostedByTests)
        #expect(HolyArchiveModeStore.defaultPredecessorIndexURL(isDefaultArchive: true) == nil)
        #expect(HolyArchiveModeStore.defaultPredecessorIndexURL(isDefaultArchive: false) == nil)
        #expect(
            HolyArchiveModeStore.defaultPredecessorIndexURL(isDefaultArchive: true, hostedByTests: false)
                == HolyArchiveAgentSessionsImporter.defaultSourceURL
        )
        #expect(HolyArchiveModeStore.defaultPredecessorIndexURL(isDefaultArchive: false, hostedByTests: false) == nil)
    }

    @Test(.timeLimit(.minutes(2))) @MainActor func openingTheArchiveImportsRetainedHistoryAndReportsIt() async throws {
        let bench = try ImportBench()
        defer { bench.cleanup() }
        let index = try bench.predecessor()
        try index.seedEveryProvider()
        try index.session(id: "claude-half-empty", harness: "claude-code", timestamp: 1_772_900_000, end: 1_772_900_060)
        try index.message(session: "claude-half-empty", id: "uuid-he-0", role: "user", content: "Half of this is empty", timestamp: .text("2026-03-07T16:13:20.000Z"), sequence: 0)
        try index.message(session: "claude-half-empty", id: "uuid-he-1", role: "assistant", content: "", timestamp: .text("2026-03-07T16:13:25.000Z"), sequence: 1)
        index.close()
        let store = HolyArchiveModeStore(
            registry: .init(homeDirectory: bench.root),
            databaseURL: bench.repository.databaseURL,
            copyPasteboard: NSPasteboard(name: .init("archive-import-test-\(UUID().uuidString)")),
            predecessorIndexURL: bench.predecessorURL,
            predecessorWorkingDirectory: bench.workingDirectory,
            resumeHandler: { _ in true }
        )

        store.present()
        for await receipt in store.$predecessorImport.values where receipt != nil { break }
        for await indexing in store.$isIndexing.values where !indexing { break }

        let receipt = try #require(store.predecessorImport)
        #expect(receipt.outcome == .complete)
        #expect(receipt.written.sessions == 10)
        #expect(store.predecessorImportNotice?.contains("10 retained conversations and 18 messages imported") == true)
        #expect(store.predecessorImportNotice?.contains("10 predecessor sessions reconciled") == true)
        #expect(store.errorMessage == nil)
        #expect(store.indexProgress == nil)

        // The retained conversation lists, opens and reads; it is not offered for resume.
        for await loading in store.$isLoading.values where !loading { break }
        store.refreshSessions()
        for await sessions in store.$sessions.values where sessions.contains(where: { $0.id == Self.firstRegression }) { break }
        store.selectParent(Self.firstRegression)
        #expect(store.selectedSession?.isRetainedFromAgentSessions == true)
        store.showTranscript()
        for await transcript in store.$transcript.values where !transcript.isEmpty { break }
        #expect(store.transcript.map(\.content) == PredecessorIndex.firstRegressionContents)
        store.resumeSelected()
        #expect(store.errorMessage?.contains("can be read and searched but not resumed") == true)
        #expect(store.isPresented)
        store.clearError()
        store.copyResumeCommand()
        #expect(store.errorMessage?.contains("was not on this Mac when Holy imported it") == true)

        // A retained session whose rows are half empty opens from the Archive
        // as stored. There is no provider file behind it to parse instead, and
        // the Claude parser throws on a file that is not there.
        store.clearError()
        store.closeTranscript()
        store.selectParent("claude-half-empty")
        #expect(store.selectedSession?.id == "claude-half-empty")
        store.showTranscript()
        let settled = store.$transcript.map { !$0.isEmpty }.merge(with: store.$errorMessage.map { $0 != nil })
        for await done in settled.values where done { break }
        #expect(store.transcript.map(\.content) == ["Half of this is empty", ""])
        #expect(store.errorMessage == nil)
    }

    // MARK: Helpers

    static let everything = HolyArchiveSearchQuery(
        text: "", harness: nil, rawHarness: nil, project: nil, after: nil, before: nil, tags: []
    )

    static func object(_ json: String) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return try #require(value as? [String: Any])
    }
}

// MARK: - Fixtures

/// A temporary Archive with its own write accounting, beside a temporary
/// predecessor index and working directory.
private struct ImportBench {
    let root: URL
    let repository: HolyArchiveRepository
    let accounting: HolyArchiveWriteAccounting
    let indexer: HolyArchiveIndexer
    let predecessorURL: URL
    let workingDirectory: URL

    var snapshotURL: URL {
        workingDirectory.appendingPathComponent(HolyArchiveAgentSessionsImporter.snapshotFilename)
    }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-archive-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        accounting = HolyArchiveWriteAccounting(isEnabled: { true }, sink: { _ in })
        repository = try HolyArchiveRepository(
            databaseURL: root.appendingPathComponent("holy-archive.sqlite3"), accounting: accounting
        )
        indexer = HolyArchiveIndexer(
            repository: repository, registry: .init(providers: []), pacer: .init(budget: .unthrottled)
        )
        predecessorURL = root.appendingPathComponent("agent-sessions/sessions.db")
        workingDirectory = root.appendingPathComponent("AgentSessionsImport", isDirectory: true)
        try FileManager.default.createDirectory(
            at: predecessorURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func predecessor(create: Bool = true) throws -> PredecessorIndex {
        try PredecessorIndex(at: predecessorURL, create: create)
    }

    func importer(
        source: URL? = nil,
        registry: HolyArchiveProviderRegistry = .init(providers: []),
        nativeSourceAvailable: (@Sendable (HolyArchiveSession) -> Bool)? = { _ in false },
        pacer: HolyArchiveWritePacer = .init(budget: .unthrottled)
    ) -> HolyArchiveAgentSessionsImporter {
        let paced = HolyArchiveIndexer(repository: repository, registry: registry, pacer: pacer)
        return .init(
            sourceURL: source ?? predecessorURL,
            repository: repository,
            indexer: paced,
            workingDirectory: workingDirectory,
            registry: registry,
            pacer: pacer,
            homeDirectory: root,
            nativeSourceAvailable: nativeSourceAvailable,
            transcriptExists: { FileManager.default.fileExists(atPath: $0) }
        )
    }

    /// SHA-256 of the predecessor's database file and of its write-ahead log.
    func predecessorFingerprint() throws -> [String] {
        try ["", "-wal"].map { suffix in
            let path = predecessorURL.path + suffix
            guard let data = FileManager.default.contents(atPath: path) else { return "absent" }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    func scalar(_ sql: String) throws -> Int64 {
        try HolyDatabase.open(at: repository.databaseURL, readOnly: true).scalarInt64(sql)
    }

    func text(_ sql: String) throws -> String {
        try HolyDatabase.open(at: repository.databaseURL, readOnly: true).scalarText(sql)
    }

    func count(_ table: String) throws -> Int {
        Int(try scalar("SELECT COUNT(*) FROM \(table);"))
    }

    func rowCounts() throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for table in [
            "archive_sessions", "archive_messages", "archive_chunks", "archive_summaries",
            "archive_annotations", "archive_research_chats", "archive_research_messages",
            "archive_search_history", "archive_staged_messages", "archive_staged_chunks",
        ] {
            counts[table] = try count(table)
        }
        return counts
    }

    /// Sessions Holy indexed itself, matching `PredecessorIndex.seedOverlaps()`.
    /// Holy keeps the fraction of each second; the predecessor kept whole
    /// seconds of the same instants.
    static let overlapIDs = [
        "over-identical", "over-whitespace", "over-text", "over-superset", "over-tail", "over-interior",
        "over-file", "over-contained", "over-shorter", "over-unrelated",
    ]

    func seedNativeOverlaps() throws {
        func rows(_ id: String, _ contents: [(String, HolyArchiveMessageRole, String)]) -> [HolyArchiveMessage] {
            contents.enumerated().map { offset, entry in
                .init(
                    id: "\(id):message:\(offset):\(entry.0)", sessionID: id, role: entry.1, content: entry.2,
                    timestamp: Date(timeIntervalSince1970: PredecessorIndex.overlapEpoch + Double(offset) + 0.25),
                    sequence: offset
                )
            }
        }
        let sessions: [(String, [HolyArchiveMessage])] = [
            ("over-identical", rows("over-identical", [("a-0", .user, "Same question"), ("a-1", .assistant, "Same answer")])),
            ("over-whitespace", rows("over-whitespace", [("w-0", .user, "hello world"), ("w-1", .assistant, "hi")])),
            ("over-text", rows("over-text", [
                ("x-0", .user, "open /Users/operator/Documents/AI/Custom_Coding/app"), ("x-1", .assistant, "opened"),
            ])),
            ("over-superset", rows("over-superset", [
                ("s-0", .user, "Start"), ("s-1", .assistant, "Started"), ("s-2", .user, "And then more"),
            ])),
            ("over-tail", rows("over-tail", [("t-0", .user, "Plan the release"), ("t-1", .assistant, "Released.")])),
            ("over-interior", rows("over-interior", [
                ("i-0", .user, "Open the ledger"), ("i-1", .assistant, "Ledger opened."), ("i-2", .user, "Close it"),
            ])),
            ("over-file", rows("over-file", [("f-0", .user, "Ship it"), ("f-1", .assistant, "Shipped.")])),
            ("over-contained", rows("over-contained", [("c-0", .user, "Explain"), ("c-1", .assistant, "Part one.\nPart two.")])),
            ("over-shorter", rows("over-shorter", [("h-0", .user, "Question"), ("h-1", .assistant, "The original answer")])),
            ("over-unrelated", rows("over-unrelated", [("u-new", .user, "An unrelated request about BRAVO")])),
        ]
        for (id, messages) in sessions {
            try replaceNative(id: id, messages: messages)
        }
    }

    /// Writes one session the way native indexing publishes a parse of it.
    func replaceNative(id: String, messages: [HolyArchiveMessage]) throws {
        var session = ArchiveFixtures.session(id: id, harness: .codex)
        session.messageCount = messages.count
        try repository.replace(
            session: session, messages: messages,
            chunks: HolyArchiveChunker.chunks(session: session, messages: messages)
        )
    }

    func textSession(of id: String) throws -> HolyArchiveSession? {
        try repository.session(id: HolyArchiveOrigin.retainedTextSessionID(for: id))
    }

    func textMessages(of id: String) throws -> [HolyArchiveMessage] {
        try repository.messages(sessionID: HolyArchiveOrigin.retainedTextSessionID(for: id))
    }
}

/// index/database.py's schema at version 4, written the way it writes it.
private final class PredecessorIndex {
    static let firstRegressionContents = [
        "Set up ComfyUI for the astrology video pipeline 🌌",
        "ComfyUI is installed. The natal chart animation renders café ☕ frames; 星座 overlays work — naïve test ✓",
        "now batch the transits",
        "Batched 12 transits through ComfyUI for the astrology video.",
    ]
    static let secondRegressionContents = [
        "Continue the ComfyUI astrology video: add the Saturn return scene",
        "Added the Saturn return scene to the ComfyUI workflow and rendered the astrology video.",
    ]

    private var database: HolyDatabase?

    init(at url: URL, create: Bool) throws {
        let database = try HolyDatabase.open(at: url)
        self.database = database
        guard create else { return }
        for statement in Self.schema {
            try database.execute(statement)
        }
        for version in 1...4 {
            try database.execute(
                "INSERT INTO schema_meta(version, description) VALUES (?, ?);",
                bindings: [.int64(Int64(version)), .text("Schema version \(version)")]
            )
        }
    }

    func close() {
        database?.close()
        database = nil
    }

    func execute(_ sql: String, _ bindings: [HolyDatabaseBinding] = []) throws {
        let database = try #require(database)
        if bindings.isEmpty {
            try database.execute(sql)
        } else {
            try database.execute(sql, bindings: bindings)
        }
    }

    func scalar(_ sql: String) throws -> Int64 {
        try #require(database).scalarInt64(sql)
    }

    func session(
        id: String,
        harness: String,
        child: Bool = false,
        parent: String? = nil,
        childType: String? = nil,
        project: String = "/Users/operator/Custom-Coding/acme-media",
        timestamp: Int64 = 1_772_325_429,
        end: Int64? = 1_772_723_846,
        filePath: String? = nil
    ) throws {
        try execute(
            """
            INSERT INTO sessions (
                id, harness, project_path, project_name, timestamp, timestamp_end, is_child, parent_id,
                child_type, message_count, turn_count, first_prompt_preview, last_response_preview,
                file_path, file_mtime, indexed_at, auto_tags
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, NULL, NULL, ?, ?, ?, '["legacy"]');
            """,
            [
                .text(id), .text(harness), .text(project), .text(URL(fileURLWithPath: project).lastPathComponent),
                .int64(timestamp), end.map(HolyDatabaseBinding.int64) ?? .null, .bool(child),
                parent.map(HolyDatabaseBinding.text) ?? .null, childType.map(HolyDatabaseBinding.text) ?? .null,
                .text(filePath ?? "/Users/operator/.claude/projects/-gone-/\(id).jsonl"), .int64(end ?? timestamp), .int64(1_773_695_310),
            ]
        )
    }

    func message(
        session: String, id: String, role: String, content: String,
        timestamp: HolyDatabaseBinding, sequence: Int
    ) throws {
        try execute(
            """
            INSERT INTO messages (id, session_id, role, content, timestamp, sequence, has_code, tool_mentions)
            VALUES (?, ?, ?, ?, ?, ?, 0, NULL);
            """,
            [.text(id), .text(session), .text(role), .text(content), timestamp, .int64(Int64(sequence))]
        )
    }

    func chat(id: String, title: String, createdAt: Int64, state: String? = nil, metadata: String? = nil) throws {
        try execute(
            "INSERT INTO chats (id, title, created_at, updated_at, backend, model, state_json, metadata) VALUES (?, ?, ?, ?, 'openai', 'gpt-5.5', ?, ?);",
            [
                .text(id), .text(title), .int64(createdAt), .int64(createdAt + 37),
                state.map(HolyDatabaseBinding.text) ?? .null, metadata.map(HolyDatabaseBinding.text) ?? .null,
            ]
        )
    }

    func chatMessage(
        chat: String, sequence: Int, role: String, content: String?,
        call: String? = nil, output: String? = nil, cited: String = "[]", createdAt: Int64
    ) throws {
        try execute(
            """
            INSERT INTO chat_messages (chat_id, sequence, role, content, tool_call_json, tool_output_json, cited_session_ids, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [
                .text(chat), .int64(Int64(sequence)), .text(role), content.map(HolyDatabaseBinding.text) ?? .null,
                call.map(HolyDatabaseBinding.text) ?? .null, output.map(HolyDatabaseBinding.text) ?? .null,
                .text(cited), .int64(createdAt),
            ]
        )
    }

    func chunk(session: String, index: Int, type: String, content: String, embedding: Data, model: String) throws {
        try execute(
            "INSERT INTO chunks (session_id, message_id, chunk_index, chunk_type, content, metadata, embedding, embedding_model) VALUES (?, NULL, ?, ?, ?, '{}', ?, ?);",
            [.text(session), .int64(Int64(index)), .text(type), .text(content), .blob(embedding), .text(model)]
        )
    }

    /// Nine sessions and sixteen stored messages across every provider the
    /// predecessor indexed, with each timestamp form it wrote.
    func seedEveryProvider() throws {
        let first = HolyArchiveLegacyImportTests.firstRegression
        let second = HolyArchiveLegacyImportTests.secondRegression
        try session(id: first, harness: "claude-code")
        let firstTimes = ["2026-03-01T00:37:09.123Z", "2026-03-01T00:38:10.456Z", "2026-03-02T09:00:00.000Z", "2026-03-05T15:17:26.789Z"]
        for (offset, content) in Self.firstRegressionContents.enumerated() {
            try message(
                session: first, id: "uuid-b4-\(offset)", role: offset.isMultiple(of: 2) ? "user" : "assistant",
                content: content, timestamp: .text(firstTimes[offset]), sequence: offset
            )
        }
        try session(id: second, harness: "claude-code", timestamp: 1_772_723_846, end: 1_772_926_977)
        for (offset, content) in Self.secondRegressionContents.enumerated() {
            try message(
                session: second, id: "uuid-0f-\(offset)", role: offset == 0 ? "user" : "assistant",
                content: content, timestamp: .text("2026-03-05T15:17:2\(offset).000Z"), sequence: offset
            )
        }
        try session(id: "claude-sidechain", harness: "claude-code", child: true, childType: "sidechain")
        try message(session: "claude-sidechain", id: "uuid-side-0", role: "user", content: "Sidechain: list the render queue", timestamp: .text("2026-03-01T00:40:00.000Z"), sequence: 0)

        try session(id: "019c-codex-main", harness: "codex", project: "/Users/operator/Custom-Coding/acme-platform", timestamp: 1_772_325_500, end: 1_772_325_560)
        try message(session: "019c-codex-main", id: "rollout-a_msg_0", role: "user", content: "Refactor the ledger importer", timestamp: .int64(1_772_325_500), sequence: 0)
        try message(session: "019c-codex-main", id: "rollout-a_msg_1", role: "assistant", content: "Refactored the ledger importer.", timestamp: .int64(1_772_325_560), sequence: 1)
        try session(id: "019c-codex-child", harness: "codex", child: true, parent: "019c-codex-main", childType: "worker", project: "/Users/operator/Custom-Coding/acme-platform")
        try message(session: "019c-codex-child", id: "rollout-b_msg_0", role: "user", content: "Worker: run the ledger tests", timestamp: .int64(1_772_325_520), sequence: 0)

        try session(id: "droid-main", harness: "droid", project: "/Users/operator/Custom-Coding/acme-research")
        try message(session: "droid-main", id: "droid-main_0", role: "user", content: "Summarize the supply report", timestamp: .text("2025-11-19T18:10:15.518Z"), sequence: 0)
        try message(session: "droid-main", id: "droid-main_1", role: "assistant", content: "The supply report is summarized.", timestamp: .text("2025-11-19T18:11:00.000Z"), sequence: 1)

        try session(id: "bc-cursor-1", harness: "cursor", project: "/Users/operator", end: nil)
        try message(session: "bc-cursor-1", id: "bc-cursor-1_msg_0", role: "user", content: "Cursor prompt without a time", timestamp: .null, sequence: 0)

        try session(id: "ses_opencode_main", harness: "opencode", project: "/Users/operator/Custom-Coding/gastown-dispatch")
        try message(session: "ses_opencode_main", id: "msg_main_0", role: "user", content: "Dispatch the convoy", timestamp: .int64(1_772_400_000), sequence: 0)
        try session(id: "ses_opencode_child", harness: "opencode", child: true, parent: "ses_opencode_main", childType: "worker", project: "/Users/operator/Custom-Coding/gastown-dispatch")
        try message(session: "ses_opencode_child", id: "msg_child_0", role: "user", content: "Scan the repo for stale handoffs", timestamp: .int64(1_772_400_010), sequence: 0)
        // A row with no text: the predecessor stored these for tool-only turns.
        try message(session: "ses_opencode_child", id: "msg_child_1", role: "assistant", content: "", timestamp: .int64(1_772_400_020), sequence: 1)
    }

    /// Annotations, Ask chats, titles and searches, on top of `seedEveryProvider()`.
    func seedDurableData() throws {
        let first = HolyArchiveLegacyImportTests.firstRegression
        try execute(
            "INSERT INTO annotations (session_id, timestamp, type, value, source) VALUES (?, '2026-05-12T18:27:43.962629+00:00', 'note', 'taxes, JT loan, etc.', 'manual');",
            [.text(first)]
        )
        try execute(
            "INSERT INTO annotations (session_id, timestamp, type, value, source) VALUES (?, '2026-05-18T16:44:15Z', 'tag', 'breakthrough', 'hook');",
            [.text(first)]
        )
        try execute("INSERT INTO annotations (session_id, timestamp, type, value, source) VALUES ('019c-codex-main', NULL, 'note', 'no time recorded', 'manual');")

        try chat(
            id: "legacy-chat", title: "which session set up ComfyUI", createdAt: 1_778_193_826,
            state: #"{"response_id": "resp_legacy"}"#, metadata: #"{"reasoning_effort": "low"}"#
        )
        try chatMessage(chat: "legacy-chat", sequence: 0, role: "user", content: "which session set up ComfyUI", createdAt: 1_778_193_826)
        try chatMessage(
            chat: "legacy-chat", sequence: 1, role: "assistant", content: "search_sessions({})",
            call: #"{"name": "search_sessions"}"#, createdAt: 1_778_193_830
        )
        try chatMessage(chat: "legacy-chat", sequence: 2, role: "tool", content: nil, output: #"{"count": 1}"#, createdAt: 1_778_193_831)
        try chatMessage(
            chat: "legacy-chat", sequence: 3, role: "assistant", content: "It was the acme-media session.",
            cited: #"["\#(first)"]"#, createdAt: 1_778_193_863
        )
        try chat(id: "stateless-chat", title: "a chat that never answered", createdAt: 1_787_242_908, state: "", metadata: #"{"reasoning_effort": "xhigh"}"#)

        try execute(
            "INSERT INTO summaries (session_id, summary, model, content_hash, created_at) VALUES (?, 'Set up ComfyUI for astrology video', 'gpt-5.2', 'abc123', 1770395030);",
            [.text(first)]
        )
        // A session with a title and no stored messages.
        try session(id: "native-titled", harness: "codex", project: "/project/holy-ghostty")
        try execute("INSERT INTO summaries (session_id, summary, model, content_hash, created_at) VALUES ('native-titled', 'The predecessor title', 'gpt-5.5', 'def456', 1778193759);")

        try execute("INSERT INTO semantic_searches (query, result_count, top_session_ids, search_time_ms, timestamp) VALUES ('convert old claude transcripts', 8, '[\"a\", \"b\"]', 208, 1794889020);")
        try execute("INSERT INTO semantic_searches (query, result_count, top_session_ids, search_time_ms, timestamp) VALUES ('archive claude code sessions before cleanup', 8, '[]', 472, 1794889024);")
    }

    /// The first second of the overlap fixtures, as the predecessor stored it.
    static let overlapEpoch = 1_772_000_000.0

    /// The predecessor's rendition of ten sessions Holy also indexed. Each
    /// row is stamped with the whole second of its place unless a place is
    /// named, so two pieces of one message can share that message's second.
    func seedOverlaps() throws {
        func add(_ id: String, _ rows: [(String, String, String)], seconds: [Int]? = nil) throws {
            try session(id: id, harness: "codex", project: "/project/holy-ghostty")
            for (offset, row) in rows.enumerated() {
                try message(
                    session: id, id: row.0, role: row.1, content: row.2,
                    timestamp: .int64(Int64(Self.overlapEpoch) + Int64(seconds?[offset] ?? offset)), sequence: offset
                )
            }
        }
        try add("over-identical", [("a-0", "user", "Same question"), ("a-1", "assistant", "Same answer")])
        try add("over-whitespace", [("w-0", "user", "hello  world\n"), ("w-1", "assistant", "hi")])
        try add("over-text", [("x-0", "user", "open /Users/operator/Custom-Coding/app"), ("x-1", "assistant", "opened")])
        try add("over-superset", [("s-0", "user", "Start"), ("s-1", "assistant", "Started")])
        try add("over-tail", [("t-0", "user", "Plan the release"), ("t-1", "assistant", "Released."), ("t-2", "assistant", "<EXTERNAL SESSION IMPORTED>")])
        try add(
            "over-interior",
            [
                ("i-0", "user", "Open the ledger"), ("i-lost", "user", "Only the predecessor kept this"),
                ("i-1", "assistant", "Ledger opened."), ("i-2", "user", "Close it"),
            ],
            seconds: [0, 0, 1, 2]
        )
        try add("over-file", [("f-0", "user", "Ship it"), ("f-1", "assistant", "Shipped."), ("f-2", "assistant", "<EXTERNAL SESSION IMPORTED>")])
        // One message Holy stores whole, which the predecessor split in two.
        try add(
            "over-contained",
            [("c-0", "user", "Explain"), ("c-1a", "assistant", "Part one."), ("c-1b", "assistant", "Part two.")],
            seconds: [0, 1, 1]
        )
        // Review finding R1: the same id with a shorter native rendition, and
        // unrelated text at the same place under another id.
        try add("over-shorter", [("h-0", "user", "Question"), ("h-1", "assistant", "The original answer includes IMPORTANT DETAILS")])
        try add("over-unrelated", [("u-old", "user", "The legacy-only recovery code is ALPHA")])
    }

    // index/database.py: _get_schema_sql, _get_chat_schema_sql, _get_fts_sql, _get_triggers_sql.
    private static let schema: [String] = [
        "CREATE TABLE schema_meta (version INTEGER PRIMARY KEY, applied_at INTEGER DEFAULT (strftime('%s', 'now')), description TEXT);",
        "CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT);",
        """
        CREATE TABLE sessions (
            id TEXT PRIMARY KEY, harness TEXT NOT NULL, project_path TEXT, project_name TEXT,
            timestamp INTEGER NOT NULL, timestamp_end INTEGER, is_child INTEGER DEFAULT 0, parent_id TEXT,
            child_type TEXT, message_count INTEGER DEFAULT 0, turn_count INTEGER DEFAULT 0,
            first_prompt_preview TEXT, last_response_preview TEXT, file_path TEXT, file_mtime INTEGER,
            indexed_at INTEGER, auto_tags TEXT,
            FOREIGN KEY (parent_id) REFERENCES sessions(id) ON DELETE SET NULL
        );
        """,
        "CREATE INDEX idx_sessions_parent_id ON sessions(parent_id);",
        """
        CREATE TABLE messages (
            id TEXT PRIMARY KEY, session_id TEXT NOT NULL, role TEXT NOT NULL, content TEXT,
            timestamp INTEGER, sequence INTEGER, has_code INTEGER DEFAULT 0, tool_mentions TEXT,
            FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
        );
        """,
        "CREATE INDEX idx_messages_session_id ON messages(session_id);",
        "CREATE INDEX idx_messages_sequence ON messages(session_id, sequence);",
        """
        CREATE TABLE chunks (
            id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, message_id TEXT,
            chunk_index INTEGER NOT NULL, chunk_type TEXT DEFAULT 'turn', content TEXT NOT NULL,
            metadata TEXT, embedding BLOB, embedding_model TEXT,
            created_at INTEGER DEFAULT (strftime('%s', 'now')),
            FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
        );
        """,
        "CREATE INDEX idx_chunks_session_id ON chunks(session_id);",
        """
        CREATE TABLE semantic_searches (
            id INTEGER PRIMARY KEY AUTOINCREMENT, query TEXT NOT NULL, result_count INTEGER,
            top_session_ids TEXT, search_time_ms INTEGER, timestamp INTEGER DEFAULT (strftime('%s', 'now'))
        );
        """,
        """
        CREATE TABLE project_stats (
            project_path TEXT PRIMARY KEY, project_name TEXT, total_sessions INTEGER DEFAULT 0,
            parent_sessions INTEGER DEFAULT 0, child_sessions INTEGER DEFAULT 0, first_session_time INTEGER,
            last_session_time INTEGER, harness_counts TEXT, total_messages INTEGER DEFAULT 0,
            common_tags TEXT, updated_at INTEGER
        );
        """,
        """
        CREATE TABLE summaries (
            session_id TEXT PRIMARY KEY, summary TEXT, model TEXT, content_hash TEXT, created_at INTEGER
        );
        """,
        """
        CREATE TABLE annotations (
            id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, timestamp TEXT,
            type TEXT NOT NULL, value TEXT NOT NULL, source TEXT DEFAULT 'hook'
        );
        """,
        """
        CREATE TABLE chats (
            id TEXT PRIMARY KEY, title TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
            backend TEXT NOT NULL, model TEXT NOT NULL, state_json TEXT, metadata TEXT
        );
        """,
        """
        CREATE TABLE chat_messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT, chat_id TEXT NOT NULL, sequence INTEGER NOT NULL,
            role TEXT NOT NULL, content TEXT, tool_call_json TEXT, tool_output_json TEXT,
            cited_session_ids TEXT, created_at INTEGER NOT NULL,
            FOREIGN KEY (chat_id) REFERENCES chats(id) ON DELETE CASCADE, UNIQUE(chat_id, sequence)
        );
        """,
        """
        CREATE VIRTUAL TABLE messages_fts USING fts5(
            content, content='messages', content_rowid='rowid', tokenize='porter unicode61 remove_diacritics 1'
        );
        """,
        """
        CREATE VIRTUAL TABLE sessions_fts USING fts5(
            first_prompt_preview, project_name, auto_tags, content='sessions', content_rowid='rowid',
            tokenize='porter unicode61'
        );
        """,
        """
        CREATE TRIGGER messages_ai AFTER INSERT ON messages BEGIN
            INSERT INTO messages_fts(rowid, content) VALUES (NEW.rowid, NEW.content);
        END;
        """,
        """
        CREATE TRIGGER messages_ad AFTER DELETE ON messages BEGIN
            INSERT INTO messages_fts(messages_fts, rowid, content) VALUES ('delete', OLD.rowid, OLD.content);
        END;
        """,
        """
        CREATE TRIGGER sessions_ai AFTER INSERT ON sessions BEGIN
            INSERT INTO sessions_fts(rowid, first_prompt_preview, project_name, auto_tags)
            VALUES (NEW.rowid, NEW.first_prompt_preview, NEW.project_name, NEW.auto_tags);
        END;
        """,
        """
        CREATE TRIGGER sessions_ad AFTER DELETE ON sessions BEGIN
            INSERT INTO sessions_fts(sessions_fts, rowid, first_prompt_preview, project_name, auto_tags)
            VALUES ('delete', OLD.rowid, OLD.first_prompt_preview, OLD.project_name, OLD.auto_tags);
        END;
        """,
    ]
}

private struct ImportFixtureProvider: HolyArchiveProviding {
    let harness = HolyArchiveHarness.codex
    let root: URL
    let sessions: [HolyArchiveSession]
    var sessionsDirectory: URL { root }

    func discoverSessionFiles() throws -> [URL] {
        sessions.map { URL(fileURLWithPath: $0.rawPath) }
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        guard let session = sessions.first(where: { $0.rawPath == url.path }) else { return nil }
        return (session, [
            .init(id: "\(session.id)-u", sessionID: session.id, role: .user, content: session.firstPrompt, timestamp: session.createdAt, sequence: 0),
        ])
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        "codex resume \(session.id)"
    }
}

private actor ImportSleepRecorder {
    private(set) var values: [UInt64] = []

    func record(_ value: UInt64) {
        values.append(value)
    }
}

private extension HolyArchiveSession {
    /// The same session backed by a different transcript path.
    func at(_ rawPath: String) -> HolyArchiveSession {
        .init(
            id: id, harness: harness, rawPath: rawPath, projectPath: projectPath, projectName: projectName,
            title: title, firstPrompt: firstPrompt, lastPrompt: lastPrompt, lastResponse: lastResponse,
            createdAt: createdAt, modifiedAt: modifiedAt, isChild: isChild, childType: childType,
            parentID: parentID, model: model, toolCalls: toolCalls, tokensUsed: tokensUsed, summary: summary,
            contentHash: contentHash, extra: extra, resumeCommand: resumeCommand, messageCount: messageCount,
            turnCount: turnCount, fileMTime: fileMTime, indexedAt: indexedAt, autoTags: autoTags
        )
    }
}
