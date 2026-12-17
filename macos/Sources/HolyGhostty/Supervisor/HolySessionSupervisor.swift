import AppKit
import Foundation
import UserNotifications

struct HolyWorkspaceRestoreResult {
    let state: HolySessionStoreState
    let pendingEvents: [HolySessionEventDraft]

    static let empty = Self(
        state: .init(
            sessions: [],
            savedTemplates: [],
            archivedSessions: [],
            selectedSessionID: nil,
            selectedArchivedSessionID: nil
        ),
        pendingEvents: []
    )
}

struct HolySessionCreationResult {
    let state: HolySessionStoreState
    let sessionID: UUID
    let pendingEvents: [HolySessionEventDraft]
}

struct HolySessionArchiveResult {
    let state: HolySessionStoreState
    let archivedSessionID: UUID
    let pendingEvents: [HolySessionEventDraft]
}

private struct LocalHolyTmuxProbe {
    private static let localHostID = UUID(
        uuidString: "00000000-0000-0000-0000-000000000001"
    )!

    var metadataBySessionName: [String: LocalHolyTmuxSessionMetadata]
    var unavailableReason: String?
    /// When the live server was born (`#{start_time}`). A roster session
    /// absent from a server YOUNGER than the session's last activity died
    /// with a previous server: cold-boot semantics, never "no longer
    /// available". Nil when the probe could not read it (conservative:
    /// the validator decides).
    var serverStartedAt: Date?

    var isUnavailable: Bool {
        unavailableReason != nil
    }

    static func available(
        _ metadataBySessionName: [String: LocalHolyTmuxSessionMetadata],
        serverStartedAt: Date? = nil
    ) -> Self {
        .init(
            metadataBySessionName: metadataBySessionName,
            unavailableReason: nil,
            serverStartedAt: serverStartedAt
        )
    }

    static func unavailable(_ reason: String) -> Self {
        .init(metadataBySessionName: [:], unavailableReason: reason, serverStartedAt: nil)
    }

    var discoveredSessions: [HolyDiscoveredTmuxSession] {
        metadataBySessionName.values.map { metadata in
            HolyDiscoveredTmuxSession(
                hostID: Self.localHostID,
                hostLabel: ProcessInfo.processInfo.hostName,
                hostDestination: "localhost",
                tmuxSocketName: HolySessionTmuxSpec.defaultSocketName,
                sessionName: metadata.sessionName,
                title: metadata.title,
                runtimeRawValue: metadata.runtimeRawValue,
                objective: metadata.objective,
                workingDirectory: metadata.workingDirectory,
                bootstrapCommand: metadata.command,
                taskTitle: nil,
                taskSource: nil,
                gitSummary: nil,
                attachedClientCount: 0,
                windowCount: 0,
                discoveredAt: .now
            )
        }
    }
}

private struct LocalHolyTmuxSessionMetadata {
    let sessionName: String
    let title: String?
    let runtimeRawValue: String?
    let workingDirectory: String?
    let objective: String?
    let command: String?
}

private struct RevivedArchivedLocalSession {
    let archiveID: UUID
    let record: HolySessionRecord
}

private enum HolyTmuxRestorePreflightDecision {
    case restore(HolySessionRecord)
    case quarantine(reason: String)
}

private struct HolyQuarantinedRestoreRecord {
    let archivedSession: HolyArchivedSession
    let pendingEvent: HolySessionEventDraft
}

private struct HolyTmuxRestorePreflightResult {
    let restorableRecords: [HolySessionRecord]
    let quarantinedRecords: [HolyQuarantinedRestoreRecord]
    let deferredTmuxIdentityRecordIDs: Set<UUID>
}

@MainActor
final class HolySessionSupervisor {
    /// Stable prefix of the recovery reason stamped on sessions archived
    /// because the whole tmux server was gone at launch (a crash/reboot).
    /// The crash-restore engine classifies its candidates by this prefix, so
    /// rows persisted by earlier builds keep matching.
    nonisolated static let coldBootRecoveryReasonPrefix =
        "Saved layout — the holy tmux server was not running at launch"

    private let ghostty: Ghostty.App
    private let seedDefaultSession: Bool
    typealias SaveWorkspace = (
        HolyWorkspaceSnapshot, [HolySession], [UUID: HolySessionAttention], [HolySessionEventDraft]
    ) -> Void
    private let saveWorkspace: SaveWorkspace
    private let scheduleWorkspaceSave: SaveWorkspace
    /// What this supervisor and every session it creates reach outside the app.
    private let sessionEnvironment: HolySessionEnvironment
    private let alertCoordinator: HolySessionAlertCoordinator
    private let tmuxRecoveryValidator = HolyTmuxRecoveryValidator()
    private var scheduledPersistTask: Task<Void, Never>?
    private var bufferedMutationEvents: [HolySessionEventDraft] = []
    private var observedRuntimeStatesBySessionID: [UUID: HolyObservedRuntimeState] = [:]
    private var lastRoutineMutationPersistenceAt: Date = .distantPast

    private static let mutationPersistenceDebounceNanoseconds: UInt64 = 350_000_000
    private static let routineMutationPersistenceInterval: TimeInterval = 10

    init(
        ghostty: Ghostty.App,
        seedDefaultSession: Bool,
        saveWorkspace: SaveWorkspace? = nil,
        scheduleWorkspaceSave: SaveWorkspace? = nil,
        sessionEnvironment: HolySessionEnvironment = .production
    ) {
        self.ghostty = ghostty
        self.seedDefaultSession = seedDefaultSession
        self.saveWorkspace = saveWorkspace ?? HolyWorkspaceRepository.save
        // Injected test/embedding stores stay wholly isolated from production.
        self.scheduleWorkspaceSave = scheduleWorkspaceSave ?? saveWorkspace ?? HolyWorkspaceRepository.scheduleSave
        self.sessionEnvironment = sessionEnvironment
        self.alertCoordinator = HolySessionAlertCoordinator(
            inboxAlertStore: sessionEnvironment.alertHistory,
            requestsAuthorization: sessionEnvironment.requestsNotificationAuthorization
        )
    }

    func restoreWorkspace() -> HolyWorkspaceRestoreResult {
        guard let app = ghostty.app else { return .empty }

        let snapshot = HolyWorkspaceRepository.loadSnapshot()
        let orphanCleanupSummaries = HolyWorktreeManager.cleanupOrphanedManagedWorktrees(
            referencedPaths: referencedManagedWorktreePaths(in: snapshot)
        )
        for summary in orphanCleanupSummaries {
            AppDelegate.logger.notice("Holy Ghostty recovery cleanup: \(summary, privacy: .public)")
        }
        let liveLocalHolySessions = Self.probeLocalHolyTmuxSessions()
        let recovery = recoverActiveRecords(snapshot.sessions, localTmuxProbe: liveLocalHolySessions)

        // Cold-boot detection. After a macOS reboot the `holy` tmux server is
        // gone along with every session's process, pty, and scrollback. Auto-
        // bootstrapping fresh empty shells with stale Claude/Codex labels
        // lies about state. Probe the server: saved local-managed sessions
        // are archived only when Holy cannot inspect the local tmux server at
        // all. If the server is alive, a per-record stale path or stale title
        // must not make a live session drop from the roster.
        var presentRecords: [HolySessionRecord] = []
        var dormantRecords: [HolySessionRecord] = []
        for record in recovery.restorableRecords {
            let sessionName = Self.localManagedTmuxSessionName(for: record)
            if Self.belongsToColdBootSweep(
                record: record,
                localServerUnavailable: liveLocalHolySessions.isUnavailable,
                sessionPresentOnServer: sessionName.map {
                    liveLocalHolySessions.metadataBySessionName[$0] != nil
                } ?? false,
                serverStartedAt: liveLocalHolySessions.serverStartedAt
            ) {
                if let sessionName {
                    AppDelegate.logger.notice(
                        "Holy Ghostty restore archived dormant local tmux session \(sessionName, privacy: .public): server unavailable"
                    )
                }
                dormantRecords.append(record)
            } else {
                presentRecords.append(record)
            }
        }

        let alreadyRestoredLocalSessionNames = Set(presentRecords.compactMap {
            Self.localManagedTmuxSessionName(for: $0)
        })
        let revivedArchivedSessions = Self.liveArchivedLocalSessions(
            from: snapshot.archivedSessions,
            localTmuxProbe: liveLocalHolySessions,
            excludingSessionNames: alreadyRestoredLocalSessionNames
        )
        if !revivedArchivedSessions.isEmpty {
            presentRecords.append(contentsOf: revivedArchivedSessions.map(\.record))
        }
        let revivedArchiveIDs = Set(revivedArchivedSessions.map(\.archiveID))
        // One id per cold-boot pass: every session swept by THIS launch's
        // sweep shares it, giving the restore surface an exact "this reboot"
        // scope that survives persistence and later relaunches.
        let coldBootBatchID = UUID()
        // The restore resolver anchors on lastActivityAt, so it must say
        // when the CONVERSATION last spoke, not when the app last touched
        // the record: record.updatedAt rides at "a moment ago" for every
        // live pane (preview churn, git refresh), which collapsed all
        // anchors to crash time and let timestamp pairing rotate three
        // same-cwd sessions onto each other's conversations (2026-08-31).
        // Provider hook events are the honest signal; updatedAt is only the
        // fallback for sessions that never published one.
        let attentionMetadataBySessionID = Dictionary(
            snapshot.attentionMetadata.map { ($0.sessionID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let coldBootArchived = dormantRecords.map { record in
            HolyArchivedSession(
                sourceSessionID: record.id,
                record: record,
                phase: .completed,
                preview: "",
                signals: [],
                commandTelemetry: .empty,
                budgetTelemetry: .empty,
                runtimeTelemetry: .empty,
                gitSnapshot: nil,
                lastKnownWorkingDirectory: record.lastObservedWorkingDirectory,
                lastActivityAt: Self.providerActivityAnchor(
                    attentionMetadataBySessionID[record.id]
                ) ?? record.updatedAt,
                archivedAt: .now,
                recoveryReason: "\(Self.coldBootRecoveryReasonPrefix) (probably a macOS reboot). Relaunch from history to recreate.",
                recoveryBootBatchID: coldBootBatchID
            )
        }

        let restoredSessions = Self.inRosterOrder(presentRecords).map { record in
            HolySession(record: record, app: app,
                deferRemoteAttachment: record.launchSpec.transport.isRemote && record.launchSpec.tmux != nil,
                attachOnly: true,
                environment: sessionEnvironment)
        }
        let retainedArchivedSessions = snapshot.archivedSessions
            .filter { !revivedArchiveIDs.contains($0.id) }
        let archivedSessions = (retainedArchivedSessions + recovery.recoveredArchivedSessions + coldBootArchived)
            .sorted { $0.archivedAt > $1.archivedAt }

        if restoredSessions.isEmpty {
            guard Self.shouldSeedDefaultSession(
                seedEnabled: seedDefaultSession,
                deferredTmuxIdentityRecordIDs: recovery.deferredTmuxIdentityRecordIDs
            ) else {
                return .init(
                    state: .init(
                        sessions: [],
                        savedTemplates: snapshot.templates,
                        archivedSessions: archivedSessions,
                        selectedSessionID: nil,
                        selectedArchivedSessionID: archivedSessions.first?.id,
                        paneLayout: .single
                    ),
                    pendingEvents: recovery.pendingEvents
                )
            }

            HolyLocalTmuxDefaults.ensureDefaultServerStartedIfNeeded()
            let session = HolySession(
                record: .init(launchSpec: HolyLocalTmuxDefaults.launchSpec()),
                app: app,
                environment: sessionEnvironment
            )

            return .init(
                state: .init(
                    sessions: [session],
                    savedTemplates: snapshot.templates,
                    archivedSessions: archivedSessions,
                    selectedSessionID: session.id,
                    selectedArchivedSessionID: archivedSessions.first?.id,
                    paneLayout: .init(kind: .single, sessionIDs: [session.id])
                ),
                pendingEvents: recovery.pendingEvents + [
                    .created(session: session, origin: .defaultSeed, attention: nil),
                ]
            )
        }

        let selectedSessionID = snapshot.selectedSessionID
            .flatMap { desiredID in
                restoredSessions.contains(where: { $0.id == desiredID }) ? desiredID : nil
            }
            ?? restoredSessions.first?.id

        return .init(
            state: .init(
                sessions: restoredSessions,
                savedTemplates: snapshot.templates,
                archivedSessions: archivedSessions,
                selectedSessionID: selectedSessionID,
                selectedArchivedSessionID: archivedSessions.first?.id,
                paneLayout: snapshot.paneLayout.normalized(
                    availableSessionIDs: restoredSessions.map(\.id),
                    selectedSessionID: selectedSessionID
                ),
                // Without this, restore silently discarded every persisted
                // attention row: the store then fabricated fresh metadata and
                // baseline-stamped the whole roster seen-at-boot each launch,
                // destroying seen/unread/recency history and defeating every
                // seen-tracking migration (they only ever saw fresh rows).
                attentionMetadata: snapshot.attentionMetadata
            ),
            pendingEvents: recovery.pendingEvents + restoredSessions.map {
                .restored(session: $0, attention: nil)
            }
        )
    }

    /// Lists sessions live on the local managed `holy` tmux server, plus stable
    /// `@holy_*` metadata. Synchronous on purpose: the result feeds the very
    /// first restoreWorkspace decision.
    private static func probeLocalHolyTmuxSessions() -> LocalHolyTmuxProbe {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", localHolyTmuxProbeScript()]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            return .unavailable("Failed to launch local tmux probe.")
        }
        let pipeGroup = DispatchGroup()
        var errorData = Data()
        pipeGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            pipeGroup.leave()
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        pipeGroup.wait()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let reason = String(data: errorData, encoding: .utf8)?.holyTrimmed.nilIfEmpty
                ?? String(data: data, encoding: .utf8)?.holyTrimmed.nilIfEmpty
                ?? "Probe exited with status \(process.terminationStatus)."
            return .unavailable(reason)
        }

        let text = String(data: data, encoding: .utf8) ?? ""
        let fieldSeparator = Character(UnicodeScalar(0x1F)!)
        var serverStartedAt: Date?
        let metadata = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line -> LocalHolyTmuxSessionMetadata? in
                if line.hasPrefix("__HOLY_SERVER_START__") {
                    let raw = line.dropFirst("__HOLY_SERVER_START__".count)
                    if let epoch = TimeInterval(raw.trimmingCharacters(in: .whitespaces)) {
                        serverStartedAt = Date(timeIntervalSince1970: epoch)
                    }
                    return nil
                }
                let fields = line.split(separator: fieldSeparator, omittingEmptySubsequences: false)
                    .map(String.init)
                guard fields.count >= 6,
                      let sessionName = normalizedMetadataString(fields[0]) else {
                    return nil
                }

                return .init(
                    sessionName: sessionName,
                    title: normalizedMetadataString(fields[1]),
                    runtimeRawValue: normalizedMetadataString(fields[2]),
                    workingDirectory: normalizedMetadataString(fields[3]),
                    objective: normalizedMetadataString(fields[4]),
                    command: normalizedMetadataString(fields[5])
                )
            }
        return .available(
            Dictionary(uniqueKeysWithValues: metadata.map { ($0.sessionName, $0) }),
            serverStartedAt: serverStartedAt
        )
    }

    private static func localHolyTmuxProbeScript() -> String {
        """
        sep=$'\\x1f'
        tmux_cmd=(tmux -L \(HolySessionTmuxSpec.defaultSocketName))

        clean_value() {
          local value="$1"
          value=${value//$'\\n'/ }
          value=${value//$'\\r'/ }
          printf '%s' "$value"
        }

        option_value() {
          local session_name="$1"
          local option_name="$2"
          "${tmux_cmd[@]}" show-options -qv -t "$session_name" "$option_name" 2>/dev/null || true
        }

        sessions=$("${tmux_cmd[@]}" list-sessions -F '#{session_name}' 2>&1)
        exit_status=$?
        if (( exit_status != 0 )); then
          printf '%s' "$sessions" >&2
          exit "$exit_status"
        fi

        server_start=$("${tmux_cmd[@]}" display-message -p '#{start_time}' 2>/dev/null)
        printf '__HOLY_SERVER_START__%s\\n' "$server_start"

        while IFS= read -r session_name; do
          [[ -z "$session_name" ]] && continue
          printf '%s%s%s%s%s%s%s%s%s%s%s\\n' \
            "$(clean_value "$session_name")" "$sep" \
            "$(clean_value "$(option_value "$session_name" @holy_title)")" "$sep" \
            "$(clean_value "$(option_value "$session_name" @holy_runtime)")" "$sep" \
            "$(clean_value "$(option_value "$session_name" @holy_working_directory)")" "$sep" \
            "$(clean_value "$(option_value "$session_name" @holy_objective)")" "$sep" \
            "$(clean_value "$(option_value "$session_name" @holy_command)")"
        done <<<"$sessions"
        """
    }

    nonisolated private static func isLocalManagedHolySession(_ launchSpec: HolySessionLaunchSpec) -> Bool {
        launchSpec.transport.kind == .local
            && launchSpec.tmux?.socketName == HolySessionTmuxSpec.defaultSocketName
    }

    /// Which local-managed records belong to the cold-boot sweep (archived
    /// restorably under one boot-batch id) instead of the per-session
    /// validator. Two doors lead there, both proven by real losses:
    ///
    /// 1. The server is DEAD: every session merely looks individually
    ///    missing (`tmux list-sessions` exits 1 either way; 2026-08-12
    ///    drill).
    /// 2. The server is ALIVE but YOUNGER than the record's last activity,
    ///    the session died with a PREVIOUS server; something (a manual
    ///    resume, a remote spawn) rebooted the server before Holy's first
    ///    launch. Asking a 13-minute-old server about yesterday's sessions
    ///    and filing them "no longer available" lost all 12 sessions after
    ///    the real crash of 2026-08-14.
    ///
    /// An unknown server birth stays with the validator (conservative), and
    /// a session PRESENT on the live server is never swept regardless.
    /// `recoverActiveRecords` and `restoreWorkspace` must share this
    /// predicate: the two sites deciding differently is what strands real
    /// sessions in the graveyard while the batch holds only helper shells.
    /// When the provider conversation in this session last spoke, from hook
    /// events alone: user prompts (`lastUsedAt`), finished turns, and the
    /// newest authoritative lifecycle event. `lastSeenAt` is deliberately
    /// absent: a human glancing at a pane is not conversation activity.
    /// Nil when the session never published an envelope.
    nonisolated private static func providerActivityAnchor(
        _ metadata: HolySessionAttentionMetadata?
    ) -> Date? {
        guard let metadata else { return nil }
        return [
            metadata.lastUsedAt,
            metadata.lastAgentFinishedAt,
            metadata.lastAuthoritativeEventOccurredAt,
        ]
        .compactMap(\.self)
        .max()
    }

    nonisolated static func belongsToColdBootSweep(
        record: HolySessionRecord,
        localServerUnavailable: Bool,
        sessionPresentOnServer: Bool,
        serverStartedAt: Date?
    ) -> Bool {
        guard isLocalManagedHolySession(record.launchSpec) else { return false }
        if localServerUnavailable { return true }
        guard !sessionPresentOnServer else { return false }
        guard let serverStartedAt else { return false }
        return record.updatedAt < serverStartedAt
    }

    private static func localManagedTmuxSessionName(for record: HolySessionRecord) -> String? {
        guard isLocalManagedHolySession(record.launchSpec) else { return nil }
        return record.launchSpec.tmux?.sessionName?.holyTrimmed.nilIfEmpty
    }

    private static func liveArchivedLocalSessions(
        from archivedSessions: [HolyArchivedSession],
        localTmuxProbe: LocalHolyTmuxProbe,
        excludingSessionNames excludedSessionNames: Set<String>
    ) -> [RevivedArchivedLocalSession] {
        guard !localTmuxProbe.isUnavailable else { return [] }

        var seenSessionNames = excludedSessionNames
        var revived: [RevivedArchivedLocalSession] = []
        for archivedSession in archivedSessions {
            guard let sessionName = localManagedTmuxSessionName(for: archivedSession.record),
                  !seenSessionNames.contains(sessionName),
                  let metadata = localTmuxProbe.metadataBySessionName[sessionName] else {
                continue
            }

            seenSessionNames.insert(sessionName)
            var record = record(archivedSession.record, applyingLiveLocalTmuxMetadata: metadata)
            record.launchSpec = HolyTmuxCommandBuilder.attachmentLaunchSpec(record.launchSpec)
            record.launchSpec.restoreAttempt = nil
            AppDelegate.logger.notice(
                "Holy Ghostty restore revived archived local tmux session \(sessionName, privacy: .public): session is live"
            )
            revived.append(.init(archiveID: archivedSession.id, record: record))
        }
        return revived
    }

    private static func record(
        _ record: HolySessionRecord,
        applyingLiveLocalTmuxMetadata metadata: LocalHolyTmuxSessionMetadata
    ) -> HolySessionRecord {
        var copy = record
        var launchSpec = record.launchSpec
        var changed = false

        if let runtimeRawValue = metadata.runtimeRawValue,
           let runtime = HolySessionRuntime(rawValue: runtimeRawValue),
           launchSpec.runtime != runtime {
            launchSpec.runtime = runtime
            changed = true
        }

        if let workingDirectory = stableWorkingDirectory(metadata.workingDirectory),
           copy.lastObservedWorkingDirectory != workingDirectory {
            copy.lastObservedWorkingDirectory = workingDirectory
            changed = true
        }

        if HolyTmuxSessionTitle.isGenerated(launchSpec.title), launchSpec.titleUpdatedAtMilliseconds != nil {
            launchSpec.titleUpdatedAtMilliseconds = nil
            changed = true
        }
        if launchSpec.titleUpdatedAtMilliseconds == nil,
           let title = stableTitle(metadata.title),
           launchSpec.title.holyTrimmed != title {
            launchSpec.title = title
            changed = true
        } else if launchSpec.titleUpdatedAtMilliseconds == nil, isLiveAgentStatusTitle(launchSpec.title) {
            launchSpec.title = launchSpec.runtime.displayName
            changed = true
        }

        if let objective = metadata.objective,
           launchSpec.objective?.holyTrimmed.nilIfEmpty == nil {
            launchSpec.objective = objective
            changed = true
        }

        if let command = metadata.command,
           launchSpec.command?.holyTrimmed.nilIfEmpty == nil {
            launchSpec.command = command
            changed = true
        }

        guard changed else { return record }

        copy.launchSpec = launchSpec
        copy.updatedAt = .now
        AppDelegate.logger.notice(
            "Holy Ghostty restore repaired live local tmux metadata for \(metadata.sessionName, privacy: .public)"
        )
        return copy
    }

    /// Runs before any `HolySession` (and therefore any Ghostty surface) is
    /// constructed. Incomplete persisted tmux identity may only cross this
    /// boundary when a live local probe resolves it uniquely; otherwise the
    /// record is quarantined for asynchronous converge/Hosts discovery.
    nonisolated private static func restorePreflightDecision(
        _ record: HolySessionRecord,
        discoveredLocalSessions: [HolyDiscoveredTmuxSession]
    ) -> HolyTmuxRestorePreflightDecision {
        let launchSpec = record.launchSpec
        guard let tmux = launchSpec.tmux?.normalized else {
            return .restore(record)
        }

        // Keep remote rows in the roster, with no terminal process, until
        // asynchronous shared evidence can resolve their exact identity.
        if launchSpec.transport.isRemote { return .restore(record) }

        // A local worker may have been closed from another client while this
        // app retained its old launch record. Consume creation authority
        // before recovery validation, including records with complete names.
        var record = record
        record.launchSpec = HolyTmuxCommandBuilder.attachmentLaunchSpec(launchSpec)

        let missingSessionName = tmux.sessionName?.holyTrimmed.nilIfEmpty == nil
        let missingSocketName = tmux.socketName?.holyTrimmed.nilIfEmpty == nil
        let missingRemoteDestination = launchSpec.transport.isRemote
            && launchSpec.transport.normalized.sshDestination?.holyTrimmed.nilIfEmpty == nil
        guard missingSessionName || missingSocketName || missingRemoteDestination else {
            return .restore(record)
        }

        // The synchronous launch probe intentionally covers only Holy's
        // managed socket. A missing socket cannot be resolved against that
        // partial inventory because the same name may also exist on tmux's
        // default server. Likewise, an explicitly different socket is outside
        // the probe's authority. Leave those records for full converge, which
        // discovers every supported local namespace before matching.
        guard missingSessionName,
              !missingSocketName,
              tmux.socketName == HolySessionTmuxSpec.defaultSocketName else {
            return .quarantine(
                reason: "Restore deferred this local session because its saved tmux identity cannot be resolved safely from the launch-time Holy-socket probe. Holy will re-adopt it only after full local discovery confirms the exact socket and session name."
            )
        }

        guard case let .matched(discovered) = HolyTmuxIdentityResolver.resolve(
            launchSpec: launchSpec,
            among: discoveredLocalSessions
        ) else {
            return .quarantine(
                reason: "Restore deferred this local session because its saved tmux identity is incomplete and the launch-time probe found no unique live match. Use Hosts to inspect or re-attach the exact session."
            )
        }

        var repairedRecord = record
        var repairedLaunchSpec = record.launchSpec
        repairedLaunchSpec.transport = repairedLaunchSpec.transport.normalized
        repairedLaunchSpec.tmux = HolySessionTmuxSpec(
            socketName: discovered.tmuxSocketName,
            sessionName: discovered.sessionName,
            createIfMissing: false
        )
        repairedRecord.launchSpec = repairedLaunchSpec
        repairedRecord.updatedAt = .now
        return .restore(repairedRecord)
    }

    nonisolated private static func restorePreflight(
        _ records: [HolySessionRecord],
        discoveredLocalSessions: [HolyDiscoveredTmuxSession]
    ) -> HolyTmuxRestorePreflightResult {
        var restorableRecords: [HolySessionRecord] = []
        var quarantinedRecords: [HolyQuarantinedRestoreRecord] = []
        var deferredIDs: Set<UUID> = []

        for record in records {
            switch restorePreflightDecision(
                record,
                discoveredLocalSessions: discoveredLocalSessions
            ) {
            case let .restore(safeRecord):
                restorableRecords.append(safeRecord)
            case let .quarantine(reason):
                deferredIDs.insert(record.id)
                quarantinedRecords.append(
                    quarantinedRestoreRecord(record, reason: reason)
                )
            }
        }

        return .init(
            restorableRecords: restorableRecords,
            quarantinedRecords: quarantinedRecords,
            deferredTmuxIdentityRecordIDs: deferredIDs
        )
    }

    nonisolated private static func shouldSeedDefaultSession(
        seedEnabled: Bool,
        deferredTmuxIdentityRecordIDs: Set<UUID>
    ) -> Bool {
        seedEnabled && deferredTmuxIdentityRecordIDs.isEmpty
    }

    private static func stableTitle(_ title: String?) -> String? {
        guard let title = normalizedMetadataString(title),
              !isLiveAgentStatusTitle(title) else {
            return nil
        }
        return title
    }

    private static func stableWorkingDirectory(_ workingDirectory: String?) -> String? {
        guard let workingDirectory = normalizedMetadataString(workingDirectory) else {
            return nil
        }

        let url = URL(fileURLWithPath: workingDirectory).standardizedFileURL
        if isLiveAgentStatusTitle(url.lastPathComponent) {
            return nil
        }
        return url.path
    }

    private static func repairedLiveStatusWorkingDirectory(_ workingDirectory: String?) -> String? {
        guard let workingDirectory = normalizedMetadataString(workingDirectory) else {
            return nil
        }

        let url = URL(fileURLWithPath: workingDirectory).standardizedFileURL
        guard isLiveAgentStatusTitle(url.lastPathComponent) else {
            return nil
        }

        let parent = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return parent.path
    }

    private static func normalizedMetadataString(_ value: String?) -> String? {
        value?.holyTrimmed.nilIfEmpty
    }

    private static func isLiveAgentStatusTitle(_ title: String) -> Bool {
        guard let first = title.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return false
        }

        return "✱✳✻✽✢⏺●○◐◓◑◒•·⠂⠄⠆⠇⠋⠐⠴⠼⠿".contains(first)
    }

    func createSession(
        with launchSpec: HolySessionLaunchSpec,
        in state: HolySessionStoreState,
        origin: HolySessionEventOrigin,
        sourceTemplateID: UUID? = nil,
        relaunchedFrom archivedSession: HolyArchivedSession? = nil,
        userAction: Bool = false,
        hibernateRemoteViewer: Bool = false
    ) -> HolySessionCreationResult? {
        guard let app = ghostty.app else { return nil }
        var realizedLaunchSpec = HolyTmuxCommandBuilder.realizedLaunchSpec(launchSpec)
        if realizedLaunchSpec.transport.isRemote, realizedLaunchSpec.tmux?.createIfMissing == true,
           realizedLaunchSpec.tmux?.observedIdentity == nil, realizedLaunchSpec.tmux?.pendingCreateID == nil {
            realizedLaunchSpec.tmux?.pendingCreateID = UUID()
        }
        let record: HolySessionRecord
        if let archivedSession {
            guard !state.sessions.contains(where: { $0.id == archivedSession.sourceSessionID }) else { return nil }
            record = Self.readoptedRecord(archivedSession, launchSpec: realizedLaunchSpec, updatedAt: .now)
        } else {
            let orders = state.sessions.compactMap { $0.record.launchSpec.rosterOrder }
                + state.archivedSessions.compactMap { $0.record.launchSpec.rosterOrder }
            realizedLaunchSpec.rosterOrder = (orders.max() ?? (state.sessions.count - 1)) + 1
            record = .init(launchSpec: realizedLaunchSpec)
        }
        let session = HolySession(
            record: record, app: app, hibernateRemoteViewer: hibernateRemoteViewer,
            paneLaunchIsUserAction: userAction, environment: sessionEnvironment
        )

        var nextState = state
        nextState.sessions.append(session)
        Self.sortRoster(&nextState.sessions)
        if let archivedSession {
            nextState.archivedSessions.removeAll { $0.sourceSessionID == archivedSession.sourceSessionID }
            if nextState.selectedArchivedSessionID == archivedSession.id {
                nextState.selectedArchivedSessionID = nextState.archivedSessions.first?.id
            }
        }
        nextState.selectedSessionID = session.id

        let pendingEvents: [HolySessionEventDraft]
        if let archivedSession {
            pendingEvents = [
                .relaunched(session: session, archivedSession: archivedSession, attention: nil),
            ]
        } else {
            pendingEvents = [
                .created(
                    session: session,
                    origin: origin,
                    sourceTemplateID: sourceTemplateID,
                    attention: nil
                ),
            ]
        }

        return .init(
            state: nextState,
            sessionID: session.id,
            pendingEvents: pendingEvents
        )
    }

    /// Re-links a positively discovered live tmux session to its archived
    /// record without manufacturing a new session UUID or changing selection.
    /// The caller supplies a discovery-backed launch spec with
    /// `createIfMissing == false`, so constructing the surface only attaches.
    func readoptArchivedSession(
        _ archivedSession: HolyArchivedSession,
        with launchSpec: HolySessionLaunchSpec,
        in state: HolySessionStoreState,
        userAction: Bool = false,
        hibernateRemoteViewer: Bool = false
    ) -> HolySessionCreationResult? {
        guard launchSpec.tmux?.createIfMissing == false,
              launchSpec.tmux?.pendingCreateID == nil,
              let app = ghostty.app,
              !state.sessions.contains(where: {
                  $0.id == archivedSession.sourceSessionID || (
                      HolyTmuxSessionKey(launchSpec: launchSpec) != nil
                          && HolyTmuxSessionKey(launchSpec: $0.record.launchSpec) == HolyTmuxSessionKey(launchSpec: launchSpec)
                  )
              }) else {
            return nil
        }

        let record = Self.readoptedRecord(
            archivedSession,
            launchSpec: launchSpec,
            updatedAt: .now
        )
        let session = HolySession(
            record: record, app: app, hibernateRemoteViewer: hibernateRemoteViewer,
            paneLaunchIsUserAction: userAction, environment: sessionEnvironment
        )
        var nextState = state
        nextState.archivedSessions.removeAll { $0.sourceSessionID == archivedSession.sourceSessionID }
        if nextState.selectedArchivedSessionID == archivedSession.id {
            nextState.selectedArchivedSessionID = nextState.archivedSessions.first?.id
        }
        nextState.sessions.append(session)
        Self.sortRoster(&nextState.sessions)

        return .init(
            state: nextState,
            sessionID: session.id,
            pendingEvents: [
                .relaunched(session: session, archivedSession: archivedSession, attention: nil),
            ]
        )
    }

    nonisolated private static func readoptedRecord(
        _ archivedSession: HolyArchivedSession,
        launchSpec: HolySessionLaunchSpec,
        updatedAt: Date
    ) -> HolySessionRecord {
        var restoredLaunchSpec = HolyTmuxCommandBuilder.attachmentLaunchSpec(launchSpec)
        var metadata = HolyTmuxSessionMetadataMerge.resolve(
            archivedSession.record.launchSpec,
            from: .stored(in: launchSpec)
        ).launchSpec
        if HolyTmuxSessionTitle.isGenerated(metadata.title),
           !HolyTmuxSessionTitle.isGenerated(restoredLaunchSpec.title) {
            // A fresh discovery name repairs an archived default immediately;
            // it still carries no edit authority of its own.
            metadata.title = restoredLaunchSpec.title
            metadata.titleUpdatedAtMilliseconds = restoredLaunchSpec.titleUpdatedAtMilliseconds
        }
        restoredLaunchSpec.title = metadata.title
        restoredLaunchSpec.titleUpdatedAtMilliseconds = metadata.titleUpdatedAtMilliseconds
        restoredLaunchSpec.note = metadata.note
        restoredLaunchSpec.noteUpdatedAtMilliseconds = metadata.noteUpdatedAtMilliseconds
        restoredLaunchSpec.isFocused = metadata.isFocused
        restoredLaunchSpec.todayPinUpdatedAtMilliseconds = metadata.todayPinUpdatedAtMilliseconds
        restoredLaunchSpec.isLead = metadata.isLead
        restoredLaunchSpec.leadUpdatedAtMilliseconds = metadata.leadUpdatedAtMilliseconds
        restoredLaunchSpec.parentLead = metadata.parentLead
        restoredLaunchSpec.parentLeadUpdatedAtMilliseconds = metadata.parentLeadUpdatedAtMilliseconds
        restoredLaunchSpec.rosterOrder = archivedSession.record.launchSpec.rosterOrder
        restoredLaunchSpec.restoreAttempt = nil
        let downgradedToShell = launchSpec.runtime == .shell
            && archivedSession.record.launchSpec.runtime != .shell

        return HolySessionRecord(
            id: archivedSession.sourceSessionID,
            launchSpec: restoredLaunchSpec,
            harnessSessionID: downgradedToShell ? nil
                : (launchSpec.providerSessionID ?? archivedSession.record.effectiveHarnessSessionID),
            lastObservedWorkingDirectory: archivedSession.lastKnownWorkingDirectory
                ?? archivedSession.record.lastObservedWorkingDirectory,
            createdAt: archivedSession.record.createdAt,
            updatedAt: updatedAt
        )
    }

    nonisolated static func inRosterOrder(_ records: [HolySessionRecord]) -> [HolySessionRecord] {
        records.enumerated().sorted {
            let left = $0.element.launchSpec.rosterOrder ?? $0.offset
            let right = $1.element.launchSpec.rosterOrder ?? $1.offset
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    private static func sortRoster(_ sessions: inout [HolySession]) {
        let records = inRosterOrder(sessions.map(\.record))
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        sessions = records.compactMap { byID[$0.id] }
    }

    func reattach(
        _ session: HolySession,
        in state: HolySessionStoreState,
        userAction: Bool = false,
        hibernateRemoteViewer: Bool = false,
        foreground: Bool = false
    ) -> HolySessionStoreMutationResult? {
        guard let app = ghostty.app,
              let index = state.sessions.firstIndex(where: { $0.id == session.id }) else {
            return nil
        }

        var record = session.record
        record.updatedAt = .now
        if record.launchSpec.transport.isRemote { record.launchSpec.initialInput = nil }

        let replacement = HolySession(
            record: record,
            app: app,
            hibernateRemoteViewer: hibernateRemoteViewer,
            paneLaunchIsUserAction: userAction,
            attachOnly: true,
            environment: sessionEnvironment
        )
        if foreground && !hibernateRemoteViewer {
            replacement.markForegroundPaneLaunch()
        }
        replacement.inheritPresentationSnapshot(from: session)

        var nextState = state
        nextState.sessions[index] = replacement

        return .init(state: nextState, pendingEvents: [])
    }

    func archive(_ session: HolySession, in state: HolySessionStoreState) -> HolySessionArchiveResult {
        if let order = state.sessions.firstIndex(where: { $0.id == session.id }) {
            session.setRosterOrder(order)
        }
        let archivedSession = session.archiveSnapshot()
        var nextState = state
        nextState.archivedSessions.removeAll { $0.sourceSessionID == session.id }
        nextState.archivedSessions.insert(archivedSession, at: 0)
        nextState.selectedArchivedSessionID = archivedSession.id
        nextState.sessions.removeAll { $0.id == session.id }
        if nextState.selectedSessionID == session.id {
            nextState.selectedSessionID = nextState.sessions.first?.id
        }

        return .init(
            state: nextState,
            archivedSessionID: archivedSession.id,
            pendingEvents: [.archived(archivedSession)]
        )
    }

    func deleteArchive(
        _ archivedSession: HolyArchivedSession,
        in state: HolySessionStoreState
    ) -> HolySessionStoreMutationResult {
        var nextState = state
        nextState.archivedSessions.removeAll { $0.id == archivedSession.id }
        if nextState.selectedArchivedSessionID == archivedSession.id {
            nextState.selectedArchivedSessionID = nextState.archivedSessions.first?.id
        }

        return .init(state: nextState, pendingEvents: [])
    }

    func saveTemplate(
        from draft: HolySessionDraft,
        in state: HolySessionStoreState
    ) -> HolySessionStoreMutationResult {
        let templateLaunchSpec = draft.launchSpec.normalizedForTemplate
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? draft.runtime.displayName : title
        let summary = draft.objective.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            ?? "Reusable \(draft.runtime.displayName) session template."

        let template = HolySessionTemplate(
            name: name,
            summary: summary,
            launchSpec: templateLaunchSpec
        )

        var nextState = state
        nextState.savedTemplates.append(template)
        nextState.savedTemplates.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return .init(state: nextState, pendingEvents: [])
    }

    func persist(
        state: HolySessionStoreState,
        attentionBySessionID: [UUID: HolySessionAttention],
        pendingEvents: [HolySessionEventDraft] = [],
        waitForDisk: Bool = true
    ) {
        flushScheduledPersistence(
            state: state,
            attentionBySessionID: attentionBySessionID,
            additionalEvents: pendingEvents,
            routine: !waitForDisk
        )
    }

    func schedulePersistence(
        state: HolySessionStoreState,
        attentionBySessionID: [UUID: HolySessionAttention],
        pendingEvents: [HolySessionEventDraft] = []
    ) {
        let hasRuntimeEvents = !pendingEvents.isEmpty
        if hasRuntimeEvents {
            bufferedMutationEvents.append(contentsOf: pendingEvents)
        } else if scheduledPersistTask != nil {
            return
        }

        scheduledPersistTask?.cancel()
        let elapsed = Date().timeIntervalSince(lastRoutineMutationPersistenceAt)
        let routineDelay = max(
            0.35,
            Self.routineMutationPersistenceInterval - elapsed
        )
        let delayNanoseconds = hasRuntimeEvents
            ? Self.mutationPersistenceDebounceNanoseconds
            : UInt64(routineDelay * 1_000_000_000)

        scheduledPersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self?.flushScheduledPersistence(
                    state: state,
                    attentionBySessionID: attentionBySessionID,
                    routine: true
                )
            }
        }
    }

    func sessionBindingsDidChange(for state: HolySessionStoreState) {
        let activeSessionIDs = Set(state.sessions.map(\.id))
        observedRuntimeStatesBySessionID = observedRuntimeStatesBySessionID.filter { activeSessionIDs.contains($0.key) }

        for session in state.sessions {
            observedRuntimeStatesBySessionID[session.id] = observedRuntimeState(for: session)
        }
    }

    func sessionDidMutate(
        _ session: HolySession,
        in state: HolySessionStoreState,
        attentionBySessionID: [UUID: HolySessionAttention]
    ) {
        let pendingEvents = runtimeEvents(
            for: session,
            attention: attentionBySessionID[session.id]
        )
        schedulePersistence(
            state: state,
            attentionBySessionID: attentionBySessionID,
            pendingEvents: pendingEvents
        )
    }

    func reconcileAlerts(
        sessions: [HolySession],
        coordinationBySessionID: [UUID: HolySessionCoordination]
    ) {
        alertCoordinator.reconcile(
            sessions: sessions,
            coordinationBySessionID: coordinationBySessionID
        )
    }

    private func flushScheduledPersistence(
        state: HolySessionStoreState,
        attentionBySessionID: [UUID: HolySessionAttention],
        additionalEvents: [HolySessionEventDraft] = [],
        routine: Bool = false
    ) {
        scheduledPersistTask?.cancel()
        scheduledPersistTask = nil

        let combinedEvents = bufferedMutationEvents + additionalEvents
        bufferedMutationEvents.removeAll()
        lastRoutineMutationPersistenceAt = .now
        (routine ? scheduleWorkspaceSave : saveWorkspace)(
            state.snapshot,
            state.sessions,
            attentionBySessionID,
            combinedEvents
        )
    }

    private func recoverActiveRecords(
        _ records: [HolySessionRecord],
        localTmuxProbe: LocalHolyTmuxProbe
    ) -> HolyActiveRecoveryResult {
        let preflight = Self.restorePreflight(
            records,
            discoveredLocalSessions: localTmuxProbe.discoveredSessions
        )
        var restorableRecords: [HolySessionRecord] = []
        var recoveredArchivedSessions = preflight.quarantinedRecords.map(\.archivedSession)
        var pendingEvents = preflight.quarantinedRecords.map(\.pendingEvent)

        for record in preflight.restorableRecords {
            if let sessionName = Self.localManagedTmuxSessionName(for: record),
               let metadata = localTmuxProbe.metadataBySessionName[sessionName] {
                restorableRecords.append(Self.record(record, applyingLiveLocalTmuxMetadata: metadata))
                continue
            }

            // The metadata-present branch above already adopted live
            // sessions, so any local-managed record here is absent from
            // the server (or the server is gone entirely).
            if Self.belongsToColdBootSweep(
                record: record,
                localServerUnavailable: localTmuxProbe.isUnavailable,
                sessionPresentOnServer: false,
                serverStartedAt: localTmuxProbe.serverStartedAt
            ) {
                restorableRecords.append(record)
                continue
            }

            if record.launchSpec.transport.isRemote, record.launchSpec.tmux != nil {
                var retained = record
                if retained.launchSpec.tmux?.pendingCreateID == nil {
                    retained.launchSpec.tmux?.createIfMissing = false
                    retained.launchSpec.initialInput = nil
                }
                restorableRecords.append(retained)
                continue
            }

            let evaluation = recoveryEvaluation(for: record)
            guard let reason = evaluation.issue else {
                restorableRecords.append(record)
                continue
            }

            let archivedSession = Self.recoveredArchivedSession(
                for: record,
                reason: reason,
                cleanupSummary: evaluation.cleanupSummary
            )
            recoveredArchivedSessions.append(archivedSession)
            pendingEvents.append(.recovered(record: record, archivedSession: archivedSession, reason: reason))
        }

        return .init(
            restorableRecords: restorableRecords,
            recoveredArchivedSessions: recoveredArchivedSessions,
            pendingEvents: pendingEvents,
            deferredTmuxIdentityRecordIDs: preflight.deferredTmuxIdentityRecordIDs
        )
    }

    /// Startup retains remote rows and defers absence to the same current
    /// evidence used by Sync. No synchronous per-host SSH probe is permitted.
    nonisolated static func remotePresence(
        launchSpec: HolySessionLaunchSpec,
        evidence: HolyHostLinkEvidence,
        resolvedIdentity: HolyHostLinkSessionIdentity? = nil
    ) -> HolyHostLinkEvidence.Presence {
        guard launchSpec.transport.isRemote,
              launchSpec.transport.normalized.sshDestination == evidence.route,
              let tmux = launchSpec.tmux?.normalized else { return .unknown("route_or_identity_missing") }
        guard tmux.pendingCreateID == nil else { return .unknown("creation_pending") }
        return evidence.presence(tmux: tmux, resolvedIdentity: resolvedIdentity)
    }

    private func recoveryEvaluation(for record: HolySessionRecord) -> HolyWorktreeRecoveryEvaluation {
        if !record.launchSpec.transport.isRemote {
            let worktreeEvaluation = HolyWorktreeManager.recoveryEvaluation(for: record.launchSpec)
            if worktreeEvaluation.issue != nil {
                return worktreeEvaluation
            }
        }

        if let tmuxIssue = tmuxRecoveryValidator.recoveryIssue(for: record.launchSpec) {
            return .init(issue: tmuxIssue, cleanupSummary: nil)
        }

        return .empty
    }

    nonisolated private static func quarantinedRestoreRecord(
        _ record: HolySessionRecord,
        reason: String
    ) -> HolyQuarantinedRestoreRecord {
        let archivedSession = recoveredArchivedSession(
            for: record,
            reason: reason,
            cleanupSummary: nil
        )
        return .init(
            archivedSession: archivedSession,
            pendingEvent: .recovered(
                record: record,
                archivedSession: archivedSession,
                reason: reason
            )
        )
    }

    nonisolated private static func recoveredArchivedSession(
        for record: HolySessionRecord,
        reason: String,
        cleanupSummary: String?
    ) -> HolyArchivedSession {
        let signal = HolySessionSignal(
            kind: .failure,
            headline: "Restore recovery archived this session",
            detail: reason
        )
        let runtimeTelemetry = HolySessionRuntimeTelemetry(
            activityKind: .failure,
            headline: "Session recovery archived this session",
            detail: reason,
            command: nil,
            filePath: record.launchSpec.workingDirectory,
            nextStepHint: "Review the archived session and relaunch after fixing the workspace.",
            artifactSummary: nil,
            artifactPath: nil,
            progressPercent: nil,
            stagnantSeconds: nil,
            repeatedEvidenceCount: nil,
            lastUpdatedAt: .now,
            evidence: reason
        )

        return .init(
            sourceSessionID: record.id,
            record: record,
            phase: .failed,
            preview: reason,
            signals: [signal],
            commandTelemetry: .empty,
            budgetTelemetry: .empty,
            runtimeTelemetry: runtimeTelemetry,
            gitSnapshot: nil,
            lastKnownWorkingDirectory: record.lastObservedWorkingDirectory ?? record.launchSpec.workingDirectory,
            lastActivityAt: record.updatedAt,
            archivedAt: .now,
            recoveryReason: reason,
            recoveryCleanupSummary: cleanupSummary
        )
    }

    private func referencedManagedWorktreePaths(in snapshot: HolyWorkspaceSnapshot) -> [String] {
        let activePaths = snapshot.sessions.compactMap { record -> String? in
            guard record.launchSpec.workspace?.strategy == .createManagedWorktree,
                  let workingDirectory = record.launchSpec.workingDirectory else {
                return nil
            }

            return URL(fileURLWithPath: workingDirectory).standardizedFileURL.path
        }

        let archivedPaths = snapshot.archivedSessions.compactMap { archivedSession -> String? in
            guard archivedSession.record.launchSpec.workspace?.strategy == .createManagedWorktree,
                  let workingDirectory = archivedSession.lastKnownWorkingDirectory ?? archivedSession.record.launchSpec.workingDirectory else {
                return nil
            }

            return URL(fileURLWithPath: workingDirectory).standardizedFileURL.path
        }

        return activePaths + archivedPaths
    }

    private func runtimeEvents(
        for session: HolySession,
        attention: HolySessionAttention?
    ) -> [HolySessionEventDraft] {
        let current = observedRuntimeState(for: session)
        defer { observedRuntimeStatesBySessionID[session.id] = current }

        guard let previous = observedRuntimeStatesBySessionID[session.id],
              previous != current else {
            return []
        }

        var events: [HolySessionEventDraft] = []

        if current.agentStateEventID != previous.agentStateEventID,
           let event = HolySessionEventDraft.agentStateChanged(
               session: session,
               attention: attention
           ) {
            events.append(event)
        }

        if session.runtimeTelemetry.isMeaningful,
           current.phase != previous.phase || current.runtimeTelemetry != previous.runtimeTelemetry {
            events.append(.runtimeUpdated(session: session, attention: attention))
        }

        if current.artifactSignature != previous.artifactSignature,
           current.artifactSignature != nil {
            events.append(.artifactDetected(session: session, attention: attention))
        }

        return events
    }

    private func observedRuntimeState(for session: HolySession) -> HolyObservedRuntimeState {
        .init(
            phase: session.phase,
            runtimeTelemetry: session.runtimeTelemetry,
            // The fact, not the delivery: a working claim renewed by each
            // tool completion is one timeline transition, not one per tool.
            agentStateEventID: session.agentStateEnvelope?.lifecycleFactIdentity
        )
    }
}

#if DEBUG
extension HolySessionSupervisor {
    nonisolated static func preflightRestoredRecordForTesting(
        _ record: HolySessionRecord,
        discoveredLocalSessions: [HolyDiscoveredTmuxSession]
    ) -> HolySessionRecord? {
        switch restorePreflightDecision(record, discoveredLocalSessions: discoveredLocalSessions) {
        case let .restore(record):
            return record
        case .quarantine:
            return nil
        }
    }

    struct RestorePreflightPartition {
        let restorableRecords: [HolySessionRecord]
        let archivedSessions: [HolyArchivedSession]
        let pendingEvents: [HolySessionEventDraft]
        let deferredTmuxIdentityRecordIDs: Set<UUID>
    }

    nonisolated static func restorePreflightPartitionForTesting(
        _ records: [HolySessionRecord],
        discoveredLocalSessions: [HolyDiscoveredTmuxSession]
    ) -> RestorePreflightPartition {
        let result = restorePreflight(
            records,
            discoveredLocalSessions: discoveredLocalSessions
        )
        return .init(
            restorableRecords: result.restorableRecords,
            archivedSessions: result.quarantinedRecords.map(\.archivedSession),
            pendingEvents: result.quarantinedRecords.map(\.pendingEvent),
            deferredTmuxIdentityRecordIDs: result.deferredTmuxIdentityRecordIDs
        )
    }

    nonisolated static func quarantinedRestoreRecordForTesting(
        _ record: HolySessionRecord,
        reason: String = "Deferred incomplete tmux identity"
    ) -> (archivedSession: HolyArchivedSession, pendingEvent: HolySessionEventDraft) {
        let quarantine = quarantinedRestoreRecord(record, reason: reason)
        return (quarantine.archivedSession, quarantine.pendingEvent)
    }

    nonisolated static func shouldSeedDefaultSessionForTesting(
        seedEnabled: Bool,
        deferredTmuxIdentityRecordIDs: Set<UUID>
    ) -> Bool {
        shouldSeedDefaultSession(
            seedEnabled: seedEnabled,
            deferredTmuxIdentityRecordIDs: deferredTmuxIdentityRecordIDs
        )
    }

    nonisolated static func readoptedRecordForTesting(
        _ archivedSession: HolyArchivedSession,
        launchSpec: HolySessionLaunchSpec,
        updatedAt: Date
    ) -> HolySessionRecord {
        readoptedRecord(archivedSession, launchSpec: launchSpec, updatedAt: updatedAt)
    }
}
#endif

private struct HolyActiveRecoveryResult {
    let restorableRecords: [HolySessionRecord]
    let recoveredArchivedSessions: [HolyArchivedSession]
    let pendingEvents: [HolySessionEventDraft]
    let deferredTmuxIdentityRecordIDs: Set<UUID>
}

private struct HolyObservedRuntimeState: Equatable {
    let phase: HolySessionPhase
    let runtimeTelemetry: HolySessionRuntimeTelemetry
    let agentStateEventID: String?

    var artifactSignature: String? {
        let summary = runtimeTelemetry.artifactSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = runtimeTelemetry.artifactPath?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard summary?.isEmpty == false || path?.isEmpty == false else {
            return nil
        }

        return [summary, path]
            .compactMap { $0?.isEmpty == true ? nil : $0 }
            .joined(separator: "::")
    }
}

private final class HolyTmuxRecoveryValidator {
    private enum SessionListResult {
        case available(Set<String>)
        case unavailable(String)
    }

    private struct LocalServerKey: Hashable {
        let socketName: String?
    }

    private struct CommandResult {
        let stdout: String
        let stderr: String
        let exitCode: Int32
    }

    private var localSessionListCache: [LocalServerKey: SessionListResult] = [:]

    func recoveryIssue(for launchSpec: HolySessionLaunchSpec) -> String? {
        let realizedLaunchSpec = HolyTmuxCommandBuilder.realizedLaunchSpec(launchSpec)
        guard let tmux = realizedLaunchSpec.tmux?.normalized,
              !tmux.createIfMissing,
              let sessionName = tmux.sessionName?.holyTrimmed.nilIfEmpty else {
            return nil
        }

        let sessionTarget = targetDescription(
            transport: realizedLaunchSpec.transport,
            socketName: tmux.socketName,
            sessionName: sessionName
        )

        switch sessionListResult(for: realizedLaunchSpec.transport, tmux: tmux) {
        case let .available(sessionNames):
            guard sessionNames.contains(sessionName) else {
                return "Recovery archived this session because its tmux session is no longer available: \(sessionTarget). Rediscover or relaunch it when the tmux session exists again."
            }

            return nil

        case let .unavailable(reason):
            return "Recovery archived this session because Holy could not inspect its tmux server for \(sessionTarget): \(reason)"
        }
    }

    private func sessionListResult(
        for transport: HolySessionTransportSpec,
        tmux: HolySessionTmuxSpec
    ) -> SessionListResult {
        let socketName = tmux.socketName?.holyTrimmed.nilIfEmpty

        // Remote recovery is handled asynchronously by Host Link/Sync.
        if transport.isRemote { return .unavailable("Remote evidence must come from Host Link.") }

        let key = LocalServerKey(socketName: socketName)
        if let cached = localSessionListCache[key] {
            return cached
        }

        let result = localSessionListResult(socketName: socketName)
        localSessionListCache[key] = result
        return result
    }

    private func localSessionListResult(socketName: String?) -> SessionListResult {
        guard let result = runCommand(
            executablePath: "/bin/zsh",
            arguments: ["-lc", tmuxListScript(socketName: socketName)]
        ) else {
            return .unavailable("Failed to launch local tmux probe.")
        }

        return sessionListResult(from: result)
    }

    private func sessionListResult(from result: CommandResult) -> SessionListResult {
        guard result.exitCode == 0 else {
            let stderr = result.stderr.holyTrimmed.nilIfEmpty
            let stdout = result.stdout.holyTrimmed.nilIfEmpty
            let detail = stderr ?? stdout ?? "Probe exited with status \(result.exitCode)."
            return .unavailable(detail)
        }

        let sessionNames = Set(
            result.stdout
                .split(whereSeparator: \.isNewline)
                .map(String.init)
                .map { $0.holyTrimmed }
                .filter { !$0.isEmpty }
        )
        return .available(sessionNames)
    }

    private func runCommand(executablePath: String, arguments: [String]) -> CommandResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            return nil
        }

        let pipeGroup = DispatchGroup()
        var stderrData = Data()
        pipeGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
            pipeGroup.leave()
        }
        let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
        pipeGroup.wait()
        process.waitUntilExit()

        return .init(
            stdout: String(bytes: stdoutData, encoding: .utf8) ?? "",
            stderr: String(bytes: stderrData, encoding: .utf8) ?? "",
            exitCode: process.terminationStatus
        )
    }

    private func tmuxListScript(socketName: String?) -> String {
        let socketBinding = socketName?.holyTrimmed.nilIfEmpty.map(posixQuote) ?? "''"

        return """
        socket_name=\(socketBinding)
        if ! command -v tmux >/dev/null 2>&1; then
          printf 'tmux not found\\n' >&2
          exit 127
        fi

        tmux_cmd=(tmux)
        if [[ -n "$socket_name" ]]; then
          tmux_cmd+=(-L "$socket_name")
        fi

        # Exit 1 means the server is unreachable ("no server running…"), never
        # an empty list: a tmux server exits with its last session, so an
        # alive server always lists at least one. Propagate the failure with
        # tmux's own message; remapping it to an empty list once misfiled
        # every session on a dead server as individually vanished.
        output=$("${tmux_cmd[@]}" list-sessions -F '#{session_name}' 2>&1)
        tmux_status=$?
        if [[ $tmux_status -ne 0 ]]; then
          printf '%s\\n' "$output" >&2
          exit $tmux_status
        fi

        printf '%s\\n' "$output"
        """
    }

    private func targetDescription(
        transport: HolySessionTransportSpec,
        socketName: String?,
        sessionName: String
    ) -> String {
        let serverDescription: String
        if transport.isRemote {
            serverDescription = "SSH \(transport.destinationDisplayName)"
        } else {
            serverDescription = "local tmux"
        }

        let socketDescription = socketName?.holyTrimmed.nilIfEmpty.map { "socket `\($0)`" } ?? "default socket"
        return "\(serverDescription) \(socketDescription) session `\(sessionName)`"
    }

    private func posixQuote(_ value: String) -> String {
        if value.isEmpty {
            return "''"
        }

        let escaped = value.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }
}

@MainActor
private final class HolySessionAlertCoordinator {
    private var authorizationRequested = false
    private var hasEstablishedBaseline = false
    private var previousStates: [UUID: HolySessionAlertState] = [:]
    /// Delivery also lands in the alerts table as history. Notifications are
    /// the user-facing surface. Nil keeps no history and opens no database.
    private let inboxAlertStore: HolyInboxAlertStore?
    private var collisionBacklogRetired = false

    init(inboxAlertStore: HolyInboxAlertStore?, requestsAuthorization: Bool) {
        self.inboxAlertStore = inboxAlertStore
        // A supervisor that may not ask has, for this purpose, already asked.
        self.authorizationRequested = !requestsAuthorization
    }

    /// One launch-time sweep: collision alerts are retired (2026-08-10), and
    /// the accumulated backlog would otherwise sit unacknowledged in the
    /// inbox forever. Acknowledge, never delete: history stays queryable.
    private func retireCollisionAlertBacklogIfNeeded() {
        guard !collisionBacklogRetired else { return }
        collisionBacklogRetired = true
        guard let store = inboxAlertStore else { return }
        Task.detached(priority: .utility) {
            store.acknowledgeAll(ofType: "collision")
        }
    }

    func reconcile(
        sessions: [HolySession],
        coordinationBySessionID: [UUID: HolySessionCoordination]
    ) {
        requestAuthorizationIfNeeded()
        retireCollisionAlertBacklogIfNeeded()

        let nextStates = Dictionary(
            uniqueKeysWithValues: sessions.map { session in
                (
                    session.id,
                    HolySessionAlertState(
                        hasBlockingConflict: coordinationBySessionID[session.id]?.hasBlockingConflict == true,
                        hasBranchOwnershipDrift: session.hasBranchOwnershipDrift,
                        budgetStatus: session.budgetStatus
                    )
                )
            }
        )

        guard hasEstablishedBaseline else {
            previousStates = nextStates
            hasEstablishedBaseline = true
            return
        }

        for session in sessions {
            guard let previous = previousStates[session.id],
                  let current = nextStates[session.id] else {
                continue
            }

            let coordination = coordinationBySessionID[session.id] ?? .empty
            notifyIfNeeded(
                for: session,
                previous: previous,
                current: current,
                coordination: coordination
            )
        }

        previousStates = nextStates
    }

    private func requestAuthorizationIfNeeded() {
        guard !authorizationRequested else { return }
        authorizationRequested = true

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                AppDelegate.logger.error("Holy Ghostty notification authorization failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func notifyIfNeeded(
        for session: HolySession,
        previous: HolySessionAlertState,
        current: HolySessionAlertState,
        coordination: HolySessionCoordination
    ) {
        // Emit at most one alert per session per poll. Shared-repository overlap is expected
        // during parallel work and belongs in coordination indicators, not repeated collision
        // alerts. The startup sweep clears persisted collision-alert backlog.
        if !previous.hasBranchOwnershipDrift && current.hasBranchOwnershipDrift {
            deliver(
                for: session,
                alertType: "ownership_drift",
                title: "Branch ownership drift",
                body: session.ownershipStatusText,
                requestAttention: true
            )
            return
        }

        if previous.budgetStatus != .exceeded && current.budgetStatus == .exceeded {
            deliver(
                for: session,
                alertType: "budget_exceeded",
                title: "Budget exceeded",
                body: session.budgetSummaryText,
                requestAttention: true
            )
            return
        }

        if previous.budgetStatus != .warning && current.budgetStatus == .warning {
            deliver(
                for: session,
                alertType: "budget_warning",
                title: "Budget nearing limit",
                body: session.budgetRemainingText,
                requestAttention: false
            )
            return
        }

        // Screen-derived phase/activity transitions are diagnostics only. They
        // must never create an agent notification.
    }

    private func deliver(
        for session: HolySession,
        alertType: String,
        title: String,
        body: String,
        requestAttention: Bool
    ) {
        if requestAttention {
            NSApplication.shared.requestUserAttention(.criticalRequest)
        }

        // Persist delivery history off the main thread. A failed write never
        // blocks the notification.
        if let store = inboxAlertStore {
            let sessionID = session.id
            Task.detached(priority: .utility) {
                store.recordDelivery(
                    sessionID: sessionID,
                    alertType: alertType,
                    severity: requestAttention ? "critical" : "warning",
                    title: title,
                    body: body
                )
            }
        }

        // Route through SurfaceView so foreground presentation, click-to-focus,
        // dismissal, and delivered-notification cleanup all use Ghostty's
        // registered surface contract. A bare UN request is silently suppressed
        // while the app is foreground and cannot focus a session when clicked.
        session.surfaceView.showUserNotification(
            title: "\(title): \(session.title)",
            body: body,
            requireFocus: false,
            identifier: "holy-alert-\(session.id.uuidString)-\(UUID().uuidString)",
            holySessionID: session.id
        )
    }
}

private struct HolySessionAlertState: Equatable {
    let hasBlockingConflict: Bool
    let hasBranchOwnershipDrift: Bool
    let budgetStatus: HolySessionBudgetStatus
}

private extension String {
    var holyTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
