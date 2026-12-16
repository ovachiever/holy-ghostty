import Foundation
import Testing
@testable import Ghostty

@Suite(.serialized)
struct HolyThreeCLIParityTests {
    @Test func nativeHistoryKeepsSimilarNamesSeparateAndResumesExactUUIDs() async throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        let firstID = "00000000-0000-4000-8000-000000000001"
        let secondID = "00000000-0000-4000-8000-000000000002"
        try fixture.add(firstID, title: "Acme Platform")
        try fixture.add(secondID, title: "Acme Platform")
        let files = try fixture.provider.discoverSessionFiles()
        #expect(files.count == 2)
        let first = try #require(try fixture.provider.parseSession(at: files[0]))
        let second = try #require(try fixture.provider.parseSession(at: files[1]))
        #expect(first.0.id == firstID)
        #expect(second.0.id == secondID)
        #expect(first.0.title == second.0.title)
        #expect(first.0.projectPath == fixture.project.path)
        #expect(first.0.transcriptUnavailableReason?.contains("Transcript unavailable") == true)
        #expect(first.1.isEmpty)
        #expect(first.0.model == nil)
        #expect(first.0.tokensUsed == nil)
        let spec = try #require(HolyArchiveResumeLaunchSpec.make(for: second.0))
        #expect(spec.runtime == .antigravity)
        #expect(spec.providerSessionID == secondID)
        #expect(spec.command == "'agy' '--conversation' '\(secondID)'")
        #expect(spec.initialInput == nil)

        let repository = try HolyArchiveRepository(databaseURL: fixture.root.appendingPathComponent("archive.db"))
        let indexer = HolyArchiveIndexer(repository: repository, registry: .init(providers: [fixture.provider]),
            pacer: .init(budget: .unthrottled))
        let receipt = await indexer.incrementalUpdate(maxAgeHours: HolyArchiveIndexer.startupWindowHours)
        #expect(receipt.failures.isEmpty)
        #expect(receipt.sessionsIndexed == 2)
        #expect(receipt.messagesIndexed == 0, "A native preview is not a transcript")
        #expect(try repository.messages(sessionID: firstID).isEmpty)
        #expect(try repository.session(id: secondID)?.transcriptUnavailableReason != nil)
    }

    @Test func discoveryPagesWithoutDroppingOlderNativeConversations() throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        for index in 0..<(HolyAntigravityArchiveProvider.pageSize + 1) {
            let id = String(format: "00000000-0000-4000-8000-%012d", index)
            try fixture.add(id)
        }
        let files = try fixture.provider.discoverSessionFiles()
        #expect(files.count == 257)
        #expect(Set(files).count == files.count)
        #expect(try fixture.provider.parseSession(at: #require(files.last)) != nil)
        #expect(try fixture.provider.discoverSessionFiles(forProjectPath: fixture.project.path)?.count == 257)
    }

    @Test func nativeWorkspaceDiscoveryUsesTheSameCanonicalPathAsParsedHistory() throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.project, withIntermediateDirectories: true)
        let alias = fixture.root.appendingPathComponent("linked-project")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.project)
        let id = "00000000-0000-4000-8000-000000000001"
        try fixture.add(id, workspace: alias)
        let files = try #require(try fixture.provider.discoverSessionFiles(forProjectPath: alias.path))
        #expect(files.count == 1)
        let file = try #require(files.first)
        let session = try #require(try fixture.provider.parseSession(at: file)).0
        #expect(session.projectPath == fixture.project.path)
        #expect(try fixture.provider.discoverSessionFiles(forProjectPath: fixture.project.path) == files)
        #expect(try fixture.provider.discoverSessionFiles(forProjectPath: fixture.project.path + "-other") == [])
    }

    @Test func absentMalformedAndMismatchedHistoryNeverSuppliesAResumeTarget() throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        let absent = HolyAntigravityArchiveProvider(homeDirectory: fixture.root.appendingPathComponent("absent"))
        #expect(try absent.discoverSessionFiles().isEmpty)
        let id = "00000000-0000-4000-8000-000000000001"
        try fixture.add(id, backingID: "00000000-0000-4000-8000-000000000002")
        let file = try #require(fixture.provider.discoverSessionFiles().first)
        #expect(throws: (any Error).self) { try fixture.provider.parseSession(at: file) }
        try fixture.summaries.execute("PRAGMA user_version=99;")
        #expect(throws: (any Error).self) { try fixture.provider.discoverSessionFiles() }
        try fixture.summaries.execute("PRAGMA user_version=3;")
        try fixture.summaries.execute("INSERT INTO conversation_summaries(conversation_id) VALUES ('../unsafe');")
        #expect(try fixture.provider.discoverSessionFiles().count == 1)
        #expect(try fixture.provider.parseSession(at: fixture.root.appendingPathComponent(id + ".db")) == nil)
        let missingID = "00000000-0000-4000-8000-000000000003"
        try fixture.summaries.execute("INSERT INTO conversation_summaries(conversation_id) VALUES (?);", bindings: [.text(missingID)])
        #expect(try fixture.provider.discoverSessionFiles().count == 1)
    }

    @Test func nativeDatabaseWALChangesInvalidateTheSummary() throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        let id = "00000000-0000-4000-8000-000000000001"
        try fixture.add(id)
        let file = try #require(fixture.provider.discoverSessionFiles().first)
        let before = try #require(try fixture.provider.parseSession(at: file)).0
        try fixture.summaries.execute("PRAGMA journal_mode=WAL;")
        try fixture.summaries.execute("UPDATE conversation_summaries SET title='Changed native title' WHERE conversation_id=?;", bindings: [.text(id)])
        let after = try #require(try fixture.provider.parseSession(at: file)).0
        #expect(after.title == "Changed native title")
        #expect(before.contentHash != after.contentHash)
        #expect(after.fileMTime >= before.fileMTime)
    }

    @Test func closedWALNativeConversationsAndSummariesIndexWithoutSidecarFiles() async throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        let closedID = "00000000-0000-4000-8000-000000000011"
        let uncheckpointedID = "00000000-0000-4000-8000-000000000012"
        try fixture.add(closedID, title: "Closed WAL Conversation", journalModeWAL: true)

        // Simulate a crashed WAL writer that left uncheckpointed frames in -wal without -shm.
        let crashURL = fixture.provider.sessionsDirectory.appendingPathComponent(uncheckpointedID + ".db")
        do {
            let crashDB = try HolyDatabase.open(at: crashURL)
            try crashDB.execute("PRAGMA journal_mode=WAL;")
            try crashDB.execute("PRAGMA wal_autocheckpoint=0;")
            try crashDB.execute("PRAGMA user_version=1;")
            try crashDB.execute("CREATE TABLE trajectory_meta(trajectory_id TEXT PRIMARY KEY, cascade_id TEXT);")
            try crashDB.execute("INSERT INTO trajectory_meta VALUES ('native-trajectory', ?);", bindings: [.text(uncheckpointedID)])
            let walCopy = fixture.root.appendingPathComponent("saved.wal")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: crashURL.path + "-wal"), to: walCopy)
            let dbCopy = fixture.root.appendingPathComponent("saved.db")
            try FileManager.default.copyItem(at: crashURL, to: dbCopy)
            crashDB.close()
            try? FileManager.default.removeItem(at: crashURL)
            try? FileManager.default.removeItem(atPath: crashURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: crashURL.path + "-shm")
            try FileManager.default.moveItem(at: dbCopy, to: crashURL)
            try FileManager.default.moveItem(at: walCopy, to: URL(fileURLWithPath: crashURL.path + "-wal"))
        }
        let workspaces = try #require(String(data: JSONSerialization.data(withJSONObject: [fixture.project.absoluteString]), encoding: .utf8))
        try fixture.summaries.execute("""
            INSERT INTO conversation_summaries VALUES (?, 'Crashed WAL Conversation', 'Native preview only',
                '2026-11-23 17:25:57.950407+00:00', ?, '', 4);
            """, bindings: [.text(uncheckpointedID), .text(workspaces)])
        try fixture.summaries.execute("PRAGMA journal_mode=WAL;")
        try fixture.summaries.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        fixture.summaries.close()
        try? FileManager.default.removeItem(atPath: fixture.provider.summariesURL.path + "-shm")
        try? FileManager.default.removeItem(atPath: fixture.provider.summariesURL.path + "-wal")

        let closedURL = fixture.provider.sessionsDirectory.appendingPathComponent(closedID + ".db")
        #expect(!FileManager.default.fileExists(atPath: closedURL.path + "-shm"))
        #expect(!FileManager.default.fileExists(atPath: closedURL.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: fixture.provider.summariesURL.path + "-shm"))
        #expect(!FileManager.default.fileExists(atPath: crashURL.path + "-shm"))
        #expect(FileManager.default.fileExists(atPath: crashURL.path + "-wal"))

        let repository = try HolyArchiveRepository(databaseURL: fixture.root.appendingPathComponent("archive.db"))
        let indexer = HolyArchiveIndexer(
            repository: repository,
            registry: .init(providers: [fixture.provider]),
            pacer: .init(budget: .unthrottled)
        )
        let receipt = await indexer.fullReindex()
        #expect(receipt.failures.isEmpty)
        #expect(receipt.sessionsIndexed == 2)
        #expect(try repository.session(id: closedID)?.title == "Closed WAL Conversation")
        #expect(try repository.session(id: uncheckpointedID)?.title == "Crashed WAL Conversation")
        #expect(!FileManager.default.fileExists(atPath: closedURL.path + "-shm"))
        #expect(!FileManager.default.fileExists(atPath: closedURL.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: fixture.provider.summariesURL.path + "-shm"))
        #expect(!FileManager.default.fileExists(atPath: crashURL.path + "-shm"))
    }

    @Test func antigravityBrainTranscriptIngestsMessagesTruncatedFullLookupAndBackfillsSummaryRows() async throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        let id = "00000000-0000-4000-8000-000000000021"
        try fixture.add(id, title: "Antigravity Library Ask Synthesis", journalModeWAL: true)

        let repository = try HolyArchiveRepository(databaseURL: fixture.root.appendingPathComponent("archive.db"))
        let indexer = HolyArchiveIndexer(
            repository: repository,
            registry: .init(providers: [fixture.provider]),
            pacer: .init(budget: .unthrottled)
        )
        let initial = await indexer.incrementalUpdate(maxAgeHours: HolyArchiveIndexer.startupWindowHours)
        #expect(initial.failures.isEmpty)
        #expect(initial.sessionsIndexed == 1)
        #expect(try repository.session(id: id)?.messageCount == 0)
        #expect(try repository.session(id: id)?.transcriptUnavailableReason != nil)

        let logsDir = fixture.provider.transcriptURL(for: id).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let compactLines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T17:20:00Z","content":"<USER_REQUEST>\nWhy did closed WAL conversations fail with <SQLITE_CANTOPEN>?\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nmeta\n</ADDITIONAL_METADATA>\n<USER_SETTINGS_CHANGE>\nsettings\n</USER_SETTINGS_CHANGE>"}"#,
            #"{"step_index":1,"source":"SYSTEM_SDK","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-23T17:20:01Z","content":"system boilerplate"}"#,
            #"{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T17:20:05Z","model":"gemini-4-neon-high","input_tokens":1200,"output_tokens":80,"thinking":"checking sqlite","tool_calls":[{"name":"run_command","args":{"CommandLine":"sqlite3"}}]}"#,
            #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T17:21:10Z","model":"gemini-4-neon-high","input_tokens":1500,"output_tokens":220,"content":"truncated preview","truncated_fields":["content"]}"#,
        ].joined(separator: "\n") + "\n"
        let fullLines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T17:20:00Z","content":"<USER_REQUEST>\nWhy did closed WAL conversations fail with <SQLITE_CANTOPEN>?\n</USER_REQUEST>"}"#,
            #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T17:21:10Z","model":"gemini-4-neon-high","input_tokens":1500,"output_tokens":220,"content":"Apple libsqlite3 requires immutable=1 URI mode when reading cleanly closed WAL databases without sidecar -shm files."}"#,
        ].joined(separator: "\n") + "\n"
        let compactURL = fixture.provider.transcriptURL(for: id)
        let fullURL = fixture.provider.transcriptFullURL(for: id)
        try Data(compactLines.utf8).write(to: compactURL)
        try Data(fullLines.utf8).write(to: fullURL)
        // Stamp older than indexedAt so incrementalUpdate relies on summary-row backfill.
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: compactURL.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: fullURL.path)

        let backfilled = await indexer.incrementalUpdate(maxAgeHours: HolyArchiveIndexer.startupWindowHours)
        #expect(backfilled.failures.isEmpty)
        #expect(backfilled.sessionsIndexed == 1)
        #expect(backfilled.messagesIndexed == 2)
        #expect(backfilled.chunksCreated >= 1)

        let stored = try #require(try repository.session(id: id))
        #expect(stored.transcriptUnavailableReason == nil)
        #expect(stored.title == "Antigravity Library Ask Synthesis")
        #expect(stored.displayTitle == "Antigravity Library Ask Synthesis")
        #expect(stored.model == "gemini-4-neon-high")
        #expect(stored.toolCalls == ["run_command"])
        #expect(stored.tokensUsed == 3_000)
        #expect(stored.messageCount == 2)
        #expect(stored.turnCount == 1)

        let messages = try repository.messages(sessionID: id)
        #expect(messages.count == 2)
        #expect(messages[0].role == .user)
        #expect(messages[0].content == "Why did closed WAL conversations fail with <SQLITE_CANTOPEN>?")
        #expect(messages[1].role == .assistant)
        #expect(messages[1].content == "Apple libsqlite3 requires immutable=1 URI mode when reading cleanly closed WAL databases without sidecar -shm files.")

        let hits = try repository.ftsMatches(
            query: "immutable",
            filters: .init(text: "immutable", harness: .antigravity, tags: [])
        )
        #expect(hits.map(\.sessionID) == [id])

        // Once backfilled, an unchanged session must not re-index again.
        let steady = await indexer.incrementalUpdate(maxAgeHours: HolyArchiveIndexer.startupWindowHours)
        #expect(steady.failures.isEmpty)
        #expect(steady.sessionsIndexed == 0)
    }

    @Test func remoteHistoryKeepsHostAndExactIdentityAndFailsClosedWithoutRoute() throws {
        let id = "00000000-0000-4000-8000-000000000001"
        var session = ArchiveFixtures.session(id: id, harness: .antigravity)
        let hostID = UUID()
        session.extra = [HolyArchiveSourceMetadata.hostID: hostID.uuidString,
            HolyArchiveSourceMetadata.rawSessionID: id,
            HolyArchiveSourceMetadata.sshDestination: "fixture-studio",
            HolyArchiveSourceMetadata.hostLabel: "Studio",
            HolyArchiveSourceMetadata.tmuxSocketName: "private-fixture"]
        let spec = try #require(HolyArchiveResumeLaunchSpec.make(for: session))
        #expect(spec.providerSessionID == id)
        #expect(spec.runtime == .antigravity)
        #expect(spec.transport.sshDestination == "fixture-studio")
        #expect(spec.tmux?.socketName == "private-fixture")
        session.extra[HolyArchiveSourceMetadata.sshDestination] = nil
        #expect(HolyArchiveResumeLaunchSpec.make(for: session) == nil)
        session.extra[HolyArchiveSourceMetadata.hostID] = "broken-host-id"
        #expect(HolyArchiveResumeLaunchSpec.make(for: session) == nil)
    }

    @Test func geminiAvailabilityNeverInventsHeadroomOrAnAccount() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func presentation(_ status: String, age: TimeInterval = 0, email: String? = "fixture@example.invalid") -> HolyGeminiUsagePresentation {
            .init(status: .init(status: status, source: "antigravity-statusline", accountEmail: email,
                observedAt: now.addingTimeInterval(-age), cliVersion: "1.5.18", buckets: [bucket(now: now)]), now: now)
        }
        for state in ["signed_out", "unsupported", "unavailable", "stale"] {
            let result = presentation(state)
            #expect(result.buckets.isEmpty)
            #expect(result.unavailableReason?.hasPrefix("Unavailable:") == true)
        }
        #expect(presentation("current", age: 121).buckets.isEmpty)
        #expect(presentation("current", age: 121).accountLabel.hasPrefix("Last observed"))
        #expect(presentation("current", age: -6).buckets.isEmpty)
        #expect(presentation("current", email: nil).accountLabel == "Antigravity account unavailable")
        #expect(presentation("current", email: " ").accountLabel == "Antigravity account unavailable")
        #expect(presentation("current").accountLabel.contains("fixture@example.invalid"))
        #expect(presentation("current", email: "changed@example.invalid").accountLabel.contains("changed@example.invalid"))
        #expect(presentation("current").buckets.first?.percent == 25)
        #expect(HolyGeminiUsagePresentation.unavailableReason(for: bucket(now: now), now: now) == nil)
        #expect(HolyGeminiUsagePresentation.unavailableReason(for: bucket(now: now, state: "unit_unknown"), now: now)?.contains("unknown units") == true)
        #expect(HolyGeminiUsagePresentation.unavailableReason(for: bucket(now: now, state: "disabled"), now: now)?.contains("disabled") == true)
        #expect(HolyGeminiUsagePresentation.unavailableReason(for: bucket(now: now), now: now.addingTimeInterval(61))?.contains("after reset") == true)
    }

    @MainActor
    @Test func allThreeRuntimeSurfacesFollowNativeModelChangesAndPreserveTicketLabels() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let app = try #require(fixture.host.ghostty.app)
        for (runtime, source) in [(HolySessionRuntime.claude, "claude"), (.codex, "codex"), (.antigravity, "gemini"), (.shoggoth, "shoggoth")] {
            var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Same project")
            spec.runtime = runtime
            spec.note = "mn-36d398"
            let session = HolySession(record: .init(launchSpec: spec), app: app, environment: fixture.viewers.environment)
            #expect(HolySessionPresentation.modelLabel(for: session) == "Model unavailable")
            let firstModel = runtime == .shoggoth ? "studio-base-31b:base (salon)" : "model-one"
            _ = session.applyNativeHarnessMetadata(try metadata(source: source, model: firstModel, observed: 3000))
            #expect(HolySessionPresentation.runtimeAndModel(for: session) == "\(runtime.displayName) · \(firstModel)")
            _ = session.applyNativeHarnessMetadata(try metadata(source: source, model: "model-two", observed: 4000))
            #expect(HolySessionPresentation.modelLabel(for: session) == "model-two")
            _ = session.applyNativeHarnessMetadata(nil)
            #expect(HolySessionPresentation.modelLabel(for: session) == "Model unavailable")
            #expect(session.note == "mn-36d398")
            #expect(session.runtime == runtime)
        }
    }

    @MainActor
    @Test func slowHistoryDetailsAndUsageDoNotGateSelectionOrAttachAll() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let gate = ParityReadGate()
        defer { gate.release.signal() }
        let databaseURL = fixture.directory.appendingPathComponent("archive.db")
        let repository = try HolyArchiveRepository(databaseURL: databaseURL)
        let historical = ArchiveFixtures.session(id: "history-only")
        try repository.replace(session: historical, messages: [], chunks: [])
        var resumes = 0
        let archive = HolyArchiveModeStore(registry: .init(providers: [SlowParityProvider(root: fixture.directory, gate: gate)]),
            databaseURL: databaseURL, resumeHandler: { _ in resumes += 1; return true })
        archive.refreshSessions()
        #expect(await holyHostsWait { archive.sessions.count == 1 })
        archive.selectParent(historical.id)
        archive.showTranscript()
        #expect(await holyHostsWait { gate.started })

        let paths = HolyClaudeUsageBridgePaths(settingsURL: fixture.directory.appendingPathComponent("settings.json"),
            probeURL: fixture.directory.appendingPathComponent("probe"), guardURL: fixture.directory.appendingPathComponent("guard"),
            usageDirectoryURL: fixture.directory)
        let release = fixture.directory.appendingPathComponent("release-usage")
        defer { try? Data().write(to: release) }
        try Data("""
            #!/bin/sh
            /usr/bin/touch "$HOLY_USAGE_DIR/usage-started"
            n=0
            while [ ! -f "$HOLY_USAGE_DIR/release-usage" ] && [ "$n" -lt 250 ]; do
              /bin/sleep 0.02
              n=$((n + 1))
            done
            """.utf8).write(to: paths.probeURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.probeURL.path)
        let monitor = HolyClaudeUsageMonitor()
        var deliveredUsage = 0
        await monitor.start(paths: paths, policy: .default) { report in
            deliveredUsage += 1
            fixture.store.applyClaudeUsageReport(report)
        }
        #expect(await holyHostsWait { FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("usage-started").path) })
        let rows = [fixture.local("similar-a", runtime: "antigravity"), fixture.local("similar-ab", runtime: "codex")]
        for row in rows {
            fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        }
        let started = ContinuousClock.now
        let result = await fixture.store.restoreDiscoveredSessions(rows, on: nil)
        #expect(result.isCompleteSuccess)
        let selected = try #require(fixture.store.sessions.last)
        fixture.store.selectSession(selected.id)
        #expect(fixture.store.selectedSessionID == selected.id)
        #expect(started.duration(to: .now) < .seconds(1))
        #expect(gate.started && !gate.finished && !gate.wasMainThread)
        #expect(deliveredUsage == 0)
        #expect(resumes == 0, "Opening historical content must not resume a runtime")
        #expect(fixture.viewers.launches.allSatisfy { $0.mayCreateSession == false })
        try Data().write(to: release)
        gate.release.signal()
        #expect(await holyHostsWait { gate.finished && deliveredUsage > 0 })
        await monitor.stop()
        archive.closeTranscript()
    }

    private func bucket(now: Date, state: String = "current") -> HolyClaudeUsageBucket {
        .init(key: "gemini:gemini-weekly", label: "Gemini weekly", percent: state == "current" ? 25 : nil,
            severity: nil, resetsAt: now.addingTimeInterval(60), windowSeconds: 604800, isActive: true, status: state)
    }

    private func metadata(source: String, model: String, observed: Int) throws -> HolyHarnessMetadata {
        let id = "00000000-0000-4000-8000-000000000001"
        let owner = "v1|\(source)|100|1|200|300|0123456789abcdef01234567|\(id)"
        let metadata: [String: Any] = ["version": 1, "source": source, "conversation": id,
            "owner": owner, "observed_ms": observed, "model_observed_ms": observed, "model": model]
        let fields = ["pid": "100", "start_time": "1", "pane_pid": "200", "pane_dead": "0",
            "socket_id": "fixture", "server_epoch": String(repeating: "a", count: 64), "session_id": "$1",
            "session_created": "1", "pane_id": "%1", "window_id": "@1", "socket_path": "/fixture/socket",
            "socket_owner": "501", "session_attached": "1", "session_windows": "1", "session_name": "fixture",
            "@holy_hook_owner_v1": owner,
            "@holy_harness_metadata_v1": try JSONSerialization.data(withJSONObject: metadata).base64EncodedString()]
        return try #require(HolyHarnessMetadata(pane: HolyHostLinkPane(JSONSerialization.data(withJSONObject: fields))))
    }
}

/// Schema-only reconstruction of the observed agy 1.5.18 native stores. No
/// operator conversation, credential, or transcript is copied into fixtures.
struct NativeHistoryFixture {
    let root: URL
    let provider: HolyAntigravityArchiveProvider
    let summaries: HolyDatabase
    var project: URL { root.appendingPathComponent("Acme Platform") }

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("holy-parity-\(UUID().uuidString)")
        provider = HolyAntigravityArchiveProvider(homeDirectory: root)
        try FileManager.default.createDirectory(at: provider.sessionsDirectory, withIntermediateDirectories: true)
        summaries = try HolyDatabase.open(at: provider.summariesURL)
        try summaries.execute("PRAGMA user_version=3;")
        try summaries.execute("""
            CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, title TEXT DEFAULT '',
                preview TEXT DEFAULT '', last_modified_time TEXT DEFAULT '', workspace_uris TEXT DEFAULT '',
                parent_conversation_id TEXT DEFAULT '', step_count INTEGER DEFAULT 0);
            """)
    }

    func add(
        _ id: String,
        title: String = "Native history",
        backingID: String? = nil,
        parentID: String? = nil,
        workspace: URL? = nil,
        modifiedAt: String = "2026-11-23 17:25:57.950407+00:00",
        journalModeWAL: Bool = false
    ) throws {
        let dbURL = provider.sessionsDirectory.appendingPathComponent(id + ".db")
        let db = try HolyDatabase.open(at: dbURL)
        if journalModeWAL { try db.execute("PRAGMA journal_mode=WAL;") }
        try db.execute("PRAGMA user_version=1;")
        try db.execute("CREATE TABLE trajectory_meta(trajectory_id TEXT PRIMARY KEY, cascade_id TEXT);")
        try db.execute("INSERT INTO trajectory_meta VALUES ('native-trajectory', ?);", bindings: [.text(backingID ?? id)])
        if journalModeWAL { try db.execute("PRAGMA wal_checkpoint(TRUNCATE);") }
        db.close()
        if journalModeWAL {
            try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")
            try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        }
        let workspaces = try #require(String(data: JSONSerialization.data(withJSONObject: [(workspace ?? project).absoluteString]), encoding: .utf8))
        try summaries.execute("""
            INSERT INTO conversation_summaries VALUES (?, ?, 'Native preview only',
                ?, ?, ?, 12);
            """, bindings: [.text(id), .text(title), .text(modifiedAt), .text(workspaces), .text(parentID ?? "")])
    }

    func remove() {
        summaries.close()
        try? FileManager.default.removeItem(at: root)
    }
}

private final class ParityReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var state = (started: false, finished: false, main: false)
    let release = DispatchSemaphore(value: 0)
    var started: Bool { lock.withLock { state.started } }
    var finished: Bool { lock.withLock { state.finished } }
    var wasMainThread: Bool { lock.withLock { state.main } }

    func read() {
        lock.withLock { state = (true, false, Thread.isMainThread) }
        _ = release.wait(timeout: .now() + 5)
        lock.withLock { state.finished = true }
    }
}

private struct SlowParityProvider: HolyArchiveProviding {
    let root: URL
    let gate: ParityReadGate
    let harness = HolyArchiveHarness.codex
    var sessionsDirectory: URL { root }
    var isAvailable: Bool { false }
    func discoverSessionFiles() throws -> [URL] { [] }
    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        gate.read()
        return nil
    }
    func resumeCommand(for session: HolyArchiveSession) -> String? { nil }
}
