import AppKit
import Combine
import Foundation

extension HolySession {
    /// Whether this row represents a Lead / Orchestrator session (explicitly
    /// toggled via the `...` menu, opened via Fresh Lead, or carrying a legacy
    /// `Lead` session note).
    var isLeadSession: Bool {
        if let explicit = record.launchSpec.isLead { return explicit }
        if record.launchSpec.objective == "Fresh Lead" { return true }
        if let name = record.launchSpec.tmux?.sessionName, name.hasPrefix("holy-lead-") { return true }
        guard let raw = note?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return false
        }
        return raw == "lead"
            || raw.hasPrefix("lead ")
            || raw.hasPrefix("lead:")
            || raw.hasPrefix("lead ·")
            || raw.hasPrefix("lead -")
    }

    /// The Manna item this row works, lowercased (`mn-6db5a4`), read from the
    /// Board's dispatch stamps in a fixed order: note, objective, roster
    /// title, launch title, tmux name. A federated `board:mn-…` reference
    /// yields its bare id. A PR number or freeform note is not an item.
    var assignedMannaItemID: String? {
        let spec = record.launchSpec
        for text in [note, spec.objective, rosterTitleOverride, spec.title, spec.tmux?.sessionName] {
            if let id = Self.mannaItemID(in: text) { return id }
        }
        return nil
    }

    private static let mannaItemIDPattern = try? NSRegularExpression(
        pattern: #"\bmn-[0-9a-f]{6,}\b"#, options: [.caseInsensitive]
    )

    static func mannaItemID(in text: String?) -> String? {
        guard let text, !text.isEmpty, let pattern = mannaItemIDPattern,
              let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else {
            return nil
        }
        return text[range].lowercased()
    }
}

/// Holds the per-session fog readings and the running Fresh Lead warm-ups.
/// Transcript work runs on the freshness reader's actor; this object only
/// publishes results and turns lifecycle changes into at-most-once rounds.
@MainActor
final class HolyFreshLeadCoordinator: ObservableObject {
    static let warmupsStateRelativePath = ".agent-do/holy/fresh-lead-warmups.json"

    @Published private(set) var freshness: [UUID: HolySessionFreshnessReading] = [:]
    @Published private(set) var warmups: [UUID: HolyFreshLeadWarmup] = [:]
    @Published private(set) var replacing: Set<UUID> = []
    @Published private(set) var errors: [UUID: String] = [:]
    @Published var standaloneLaunchError: String?

    private let reader: HolySessionFreshnessReader
    /// The native follow-up channel; replaceable so tests never touch a socket.
    var followUp: HolyFreshLeadFollowUp
    var home: URL
    var now: () -> Date
    private var sessionsSubscription: AnyCancellable?
    private var envelopeSubscriptions: [UUID: AnyCancellable] = [:]
    private var tracked: [UUID: HolySession] = [:]
    private var readsInFlight: Set<UUID> = []
    private var readAgain: Set<UUID> = []
    private var pendingRemoteReads: [String: [UUID: (HolySessionRuntime, String)]] = [:]
    private var remoteRoutesInFlight: Set<String> = []
    private var rechecks: [UUID: Task<Void, Never>] = [:]
    var applySessionNote: (@MainActor (HolySession, String?) -> Void)?
    var readRemoteFreshness: @Sendable (String, [(HolySessionRuntime, String)]) async throws -> [String: HolySessionFreshnessReading] = {
        try await HolyFreshLeadCoordinator.fetchRemoteFreshness(route: $0, queries: $1)
    }

    /// Launch seams. Production resolves the runtime on the execution host,
    /// checks the directory there, and opens the session through the store;
    /// tests replace them so no harness or tmux server is ever started.
    var resolveExecutable: @Sendable (HolySessionRuntime, String?) async throws -> String = {
        try await HolyMannaWorkerExecutableResolver.shared.binaryPath(runtime: $0, remoteHost: $1)
    }
    var requireDirectory: @Sendable (String, String?) async throws -> Void = {
        try await HolyMannaWorkerDirectoryProbe.live.requireDirectory($0, remoteHost: $1)
    }
    var resolvePaneWorkingDirectory: @Sendable (HolySessionLaunchSpec) async -> String? = {
        await HolyFreshLeadFollowUp.localPaneWorkingDirectory($0)
    }
    var requireAntigravityReady: @Sendable (String, String, String?, String?) async throws -> Void = {
        try await HolyAntigravityLaunch.requireReady(
            command: $0, directory: $1, remoteHost: $2, socketName: $3
        )
    }
    var openSession: (@MainActor (HolySessionLaunchSpec) -> HolySession?)?

    init(
        reader: HolySessionFreshnessReader = .shared,
        followUp: HolyFreshLeadFollowUp = .live,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping () -> Date = Date.init
    ) {
        self.reader = reader
        self.followUp = followUp
        self.home = home
        self.now = now
        self.warmups = Self.loadPersistedWarmups(home: home)
    }

    /// Follows the roster: every session's lifecycle changes drive its fog
    /// reading and, for a fresh lead, its warm-up.
    func track(_ sessions: Published<[HolySession]>.Publisher) {
        sessionsSubscription = sessions.sink { [weak self] in self?.sessionsChanged($0) }
    }

    func sessionsChanged(_ sessions: [HolySession]) {
        let ids = Set(sessions.map(\.id))
        var warmupsMutated = false
        for id in tracked.keys where !ids.contains(id) {
            envelopeSubscriptions[id] = nil
            tracked[id] = nil
            freshness[id] = nil
            for route in Array(pendingRemoteReads.keys) {
                pendingRemoteReads[route]?.removeValue(forKey: id)
            }
            rechecks[id]?.cancel()
            rechecks[id] = nil
            if warmups.removeValue(forKey: id) != nil { warmupsMutated = true }
        }
        for session in sessions where tracked[session.id] !== session {
            tracked[session.id] = session
            if let existingWarmup = warmups[session.id] {
                syncLeadNote(for: session, to: existingWarmup.sessionNoteText)
            }
            envelopeSubscriptions[session.id] = Publishers.CombineLatest4(
                session.$agentStateEnvelope.removeDuplicates(),
                session.$record.map(\.effectiveHarnessSessionID).removeDuplicates(),
                session.$inferredRuntime.removeDuplicates(),
                session.$record.map(\.launchSpec.runtime).removeDuplicates()
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak session] envelope, _, _, _ in
                guard let self, let session, self.tracked[session.id] === session else { return }
                self.lifecycleChanged(session, envelope: envelope)
            }
        }
        if warmupsMutated { persistWarmups() }
    }

    func reading(for sessionID: UUID) -> HolySessionFreshnessReading? { freshness[sessionID] }
    func warmup(for sessionID: UUID) -> HolyFreshLeadWarmup? { warmups[sessionID] }
    func error(for sessionID: UUID) -> String? { errors[sessionID] }
    func isReplacing(_ sessionID: UUID) -> Bool { replacing.contains(sessionID) }

    func clearError(for sessionID: UUID) { errors[sessionID] = nil }

    // MARK: - Fog

    private func lifecycleChanged(_ session: HolySession, envelope: HolyAgentStateEnvelope?) {
        // A turn boundary (or the first observation) is when the transcript
        // has new compaction or context facts worth reading.
        if freshness[session.id] == nil || envelope == nil || envelope?.lifecycle != .working {
            refreshFreshness(session)
        }
        if warmups[session.id] != nil { advanceWarmup(session) }
    }

    private static let freshnessRuntimes: [HolySessionRuntime] = [.antigravity, .claude, .codex]

    func refreshFreshness(_ session: HolySession) {
        let id = session.id
        guard let conversation = session.harnessSessionID,
              HolyRestoreCommandBuilder.isSafeProviderSessionID(conversation) else { return }
        let fallbackRuntime = session.agentStateEnvelope.flatMap { session.record.harnessRuntime(for: $0) }
            ?? session.record.launchSpec.recoveryIdentity?.runtime
        let runtime: HolySessionRuntime = session.displayRuntime != .shell ? session.displayRuntime : (fallbackRuntime ?? .shell)
        guard Self.freshnessRuntimes.contains(runtime) || runtime == .shell else { return }
        if session.record.launchSpec.transport.isRemote {
            guard let route = session.record.launchSpec.transport.normalized.sshDestination,
                  HolyHostLinkLaunch.isValidDestination(route) else { return }
            pendingRemoteReads[route, default: [:]][id] = (runtime, conversation)
            drainRemoteFreshnessIfNeeded(route: route)
            return
        }
        guard readsInFlight.insert(id).inserted else {
            readAgain.insert(id)
            return
        }
        let candidateRuntimes = runtime == .shell ? Self.freshnessRuntimes : [runtime]
        let (reader, home) = (reader, home)
        // Transcript reading is background work; never at the UI's priority.
        Task(priority: .utility) { [weak self] in
            var reading: HolySessionFreshnessReading?
            for candidate in candidateRuntimes {
                if let found = await reader.read(runtime: candidate, conversationID: conversation, home: home) {
                    reading = found
                    break
                }
            }
            guard let self else { return }
            self.readsInFlight.remove(id)
            if self.tracked[id] != nil, self.tracked[id]?.harnessSessionID == conversation {
                if self.freshness[id] != reading { self.freshness[id] = reading }
            }
            if self.readAgain.remove(id) != nil, let session = self.tracked[id] {
                self.refreshFreshness(session)
            }
        }
    }

    private func drainRemoteFreshnessIfNeeded(route: String) {
        guard let batch = pendingRemoteReads[route], !batch.isEmpty,
              remoteRoutesInFlight.insert(route).inserted else { return }
        pendingRemoteReads[route] = nil
        var uniqueQueries: [(HolySessionRuntime, String)] = []
        var seenKeys: Set<String> = []
        for (runtime, conversation) in batch.values {
            let candidates = runtime == .shell ? Self.freshnessRuntimes : [runtime]
            for candidate in candidates {
                let key = "\(candidate.rawValue)|\(conversation)"
                if seenKeys.insert(key).inserted {
                    uniqueQueries.append((candidate, conversation))
                }
            }
        }
        let readRemote = readRemoteFreshness
        Task(priority: .utility) { [weak self] in
            let fetched = try? await readRemote(route, uniqueQueries)
            guard let self else { return }
            self.remoteRoutesInFlight.remove(route)
            if let fetched {
                for (sessionID, (runtime, conversation)) in batch {
                    guard let current = self.tracked[sessionID],
                          current.harnessSessionID == conversation else { continue }
                    let candidates = runtime == .shell ? Self.freshnessRuntimes : [runtime]
                    let reading = candidates.lazy
                        .compactMap { fetched["\($0.rawValue)|\(conversation)"] }
                        .first
                    if self.freshness[sessionID] != reading {
                        self.freshness[sessionID] = reading
                    }
                }
            }
            self.drainRemoteFreshnessIfNeeded(route: route)
        }
    }

    nonisolated static func fetchRemoteFreshness(
        route: String,
        queries: [(HolySessionRuntime, String)]
    ) async throws -> [String: HolySessionFreshnessReading] {
        var out: [String: HolySessionFreshnessReading] = [:]
        var start = 0
        while start < queries.count {
            let end = min(queries.count, start + 256)
            let wire = queries[start ..< end]
                .map { "\($0.0.rawValue)|\($0.1)" }
                .joined(separator: ",")
            let result = try await HolyHostLinkHostsAdapter.routes.perform(
                route: route,
                operation: .init(
                    kind: .sessionFreshness,
                    arguments: ["queries": wire],
                    budgetMilliseconds: 15_000
                )
            )
            for (key, encoded) in result.values {
                if let parsed = parseRemoteFreshnessValue(encoded) {
                    out[key] = parsed
                }
            }
            start = end
        }
        return out
    }

    nonisolated static func parseRemoteFreshnessValue(_ encoded: String) -> HolySessionFreshnessReading? {
        let parts = encoded.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let compactions = Int(parts[0]), compactions >= 0 else { return nil }
        let contextTokens: Int?
        if parts[1].isEmpty {
            contextTokens = nil
        } else {
            guard let parsed = Int(parts[1]), parsed >= 0 else { return nil }
            contextTokens = parsed
        }
        return .init(compactions: compactions, contextTokens: contextTokens)
    }

    // MARK: - Warm-up

    func beginWarmup(
        for session: HolySession,
        prompts: HolyFreshLeadPrompts,
        runtime: HolySessionRuntime? = nil,
        launchedAt: Date? = nil
    ) {
        let liveSession = tracked[session.id] ?? session
        let effectiveRuntime = runtime ?? liveSession.displayRuntime
        let settleInterval = effectiveRuntime == .antigravity
            ? HolyFreshLeadWarmup.antigravitySettleInterval
            : HolyCoordWakeReadinessPolicy.runtimeIdleInterval
        let warmup = HolyFreshLeadWarmup(
            sessionID: liveSession.id,
            prompts: prompts,
            launchedAt: launchedAt ?? now(),
            settleInterval: settleInterval
        )
        warmups[liveSession.id] = warmup
        syncLeadNote(for: liveSession, to: warmup.sessionNoteText)
        persistWarmups()
        advanceWarmup(liveSession)
    }

    static func evidence(for session: HolySession) -> HolyFreshLeadEvidence {
        let envelope = session.agentStateEnvelope
        return .init(lifecycle: envelope?.lifecycle, occurredAt: envelope?.occurredAt,
                     reasonCode: envelope?.reasonCode, harnessSessionID: session.harnessSessionID)
    }

    func advanceWarmup(_ session: HolySession) {
        guard var warmup = warmups[session.id] else { return }
        let evidence = Self.evidence(for: session)
        let step = warmup.observe(evidence, now: now())
        if warmups[session.id] != warmup {
            warmups[session.id] = warmup
            syncLeadNote(for: session, to: warmup.sessionNoteText)
            persistWarmups()
        }
        rechecks[session.id]?.cancel()
        rechecks[session.id] = nil
        switch step {
        case .none:
            if let wait = warmup.settleRemaining(evidence, now: now()) { scheduleRecheck(session, after: wait) }
        case let .deliver(round, prompt, requestID):
            let request = HolyFreshLeadFollowUp.Request(
                launchSpec: session.record.launchSpec, runtime: session.displayRuntime,
                harnessSessionID: warmup.conversationID ?? session.harnessSessionID,
                round: round, prompt: prompt, requestID: requestID
            )
            let followUp = followUp
            let id = session.id
            Task { [weak self] in
                let outcome = await followUp.deliver(request)
                guard let self, var current = self.warmups[id] else { return }
                current.record(outcome, now: self.now())
                self.warmups[id] = current
                let liveSession = self.tracked[id]
                if let liveSession {
                    self.syncLeadNote(for: liveSession, to: current.sessionNoteText)
                }
                self.persistWarmups()
                guard let liveSession else { return }
                switch outcome {
                case .submitted:
                    // The round now waits for its own turn to run and finish.
                    self.advanceWarmup(liveSession)
                case .notSent where HolyFreshLeadFollowUp.unavailableReason(
                    runtime: request.runtime, launchSpec: request.launchSpec) == nil:
                    // Nothing was written; a settled lead may publish no new
                    // lifecycle, so ask again after the runtime's retry interval.
                    self.scheduleRecheck(id: id, after: max(current.settleInterval, 5))
                case .notSent, .unknown:
                    break
                }
            }
        }
    }

    /// Re-check just past the settle boundary, never on it.
    static let settleMargin: TimeInterval = 1

    private func scheduleRecheck(_ session: HolySession, after seconds: TimeInterval) {
        scheduleRecheck(id: session.id, after: seconds)
    }

    private func scheduleRecheck(id: UUID, after seconds: TimeInterval) {
        rechecks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((seconds + Self.settleMargin) * 1_000_000_000))
            guard !Task.isCancelled, let self, let liveSession = self.tracked[id] else { return }
            self.advanceWarmup(liveSession)
        }
    }

    private func syncLeadNote(for session: HolySession, to desiredNote: String?) {
        guard session.record.launchSpec.tmux != nil else { return }
        let existing = session.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isManagedWarmupNote: Bool = {
            guard let lower = existing?.lowercased(), !lower.isEmpty else { return true }
            return lower.hasPrefix("round 1/3")
                || lower.hasPrefix("round 2/3")
                || lower.hasPrefix("round 3/3")
                || lower.hasPrefix("lead · round ")
                || lower == "warmup stopped"
                || lower == "lead · warmup stopped"
        }()
        guard isManagedWarmupNote else { return }
        guard existing != desiredNote else { return }
        if let applySessionNote {
            applySessionNote(session, desiredNote)
        } else {
            session.setNote(desiredNote)
        }
    }

    private static func loadPersistedWarmups(home: URL) -> [UUID: HolyFreshLeadWarmup] {
        let url = home.appendingPathComponent(warmupsStateRelativePath)
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([HolyFreshLeadWarmup].self, from: data) else {
            return [:]
        }
        var loaded: [UUID: HolyFreshLeadWarmup] = [:]
        for item in list where !item.isFinished {
            loaded[item.sessionID] = item.restoredFromDisk()
        }
        return loaded
    }

    private func persistWarmups() {
        let url = home.appendingPathComponent(Self.warmupsStateRelativePath)
        let active = warmups.values.filter { !$0.isFinished }
        if active.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(Array(active))
            try data.write(to: url, options: .atomic)
        } catch {}
    }

    // MARK: - Launch bookkeeping

    func markReplacing(_ sessionID: UUID) -> Bool {
        errors[sessionID] = nil
        return replacing.insert(sessionID).inserted
    }

    func finishReplacing(_ sessionID: UUID, error: Error?) {
        replacing.remove(sessionID)
        errors[sessionID] = error.map { ($0 as? LocalizedError)?.errorDescription ?? $0.localizedDescription }
    }
}

extension HolyWorkspaceStore {
    /// Explicitly marks or unmarks a session as a Lead from the `...` menu,
    /// automatically clearing a redundant bare `"lead"` session note so the
    /// row never says Lead twice.
    func setLead(_ session: HolySession, _ lead: Bool) {
        session.setLead(lead)
        if let raw = session.note?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           raw == "lead" || (lead && raw == "new lead") {
            session.setNote(nil)
        }
        if lead {
            freshLead.refreshFreshness(session)
        }
        objectWillChange.send()
        persist()
    }

    /// Whether the header offers Fresh Lead for this row.
    func canOfferFreshLead(_ session: HolySession) -> Bool {
        (HolyFreshLeadLaunchPlan.sourceRuntimes.contains(session.displayRuntime) || session.isLeadSession)
            && session.record.launchSpec.tmux != nil
    }

    /// Opens a clean Fresh Lead conversation right beside the current session
    /// (keeping the current session open so the operator closes it on their own
    /// schedule), stamps its `Lead` session note, starts the three-round warm-up,
    /// and immediately selects and focuses the new Lead in the workspace.
    func startFreshLead(replacing session: HolySession) {
        let outgoingID = session.id
        let outgoingIsFocused = session.isFocused
        let outgoingIsLead = session.isLeadSession
        let runtime = session.displayRuntime
        let outgoingSpec = session.record.launchSpec
        let selection = session.modelSelection
        let knownDirectory = session.workingDirectory
        let needsLivePaneDirectory = (knownDirectory?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") != true)
            && !outgoingSpec.transport.isRemote
            && outgoingSpec.tmux != nil

        let immediatePlan: HolyFreshLeadLaunchPlan?
        if needsLivePaneDirectory {
            immediatePlan = nil
        } else {
            do {
                immediatePlan = try HolyFreshLeadLaunchPlan.make(
                    runtime: runtime, launchSpec: outgoingSpec,
                    selection: selection, workingDirectory: knownDirectory,
                    isLead: outgoingIsLead
                )
            } catch {
                guard freshLead.markReplacing(outgoingID) else { return }
                freshLead.finishReplacing(outgoingID, error: error)
                return
            }
        }
        if freshLead.applySessionNote == nil {
            freshLead.applySessionNote = { [weak self] target, note in self?.setNote(target, to: note) }
        }
        guard freshLead.markReplacing(outgoingID) else { return }
        let prompts = HolyFreshLeadPrompts.load(home: freshLead.home)

        Task { [weak self] in
            guard let self else { return }
            do {
                let plan: HolyFreshLeadLaunchPlan
                if let immediatePlan {
                    plan = immediatePlan
                } else {
                    let liveDirectory = await self.freshLead.resolvePaneWorkingDirectory(outgoingSpec)
                    plan = try HolyFreshLeadLaunchPlan.make(
                        runtime: runtime, launchSpec: outgoingSpec,
                        selection: selection, workingDirectory: liveDirectory,
                        isLead: outgoingIsLead
                    )
                }
                if !HolyCoordWakeConsumer.isHostedByTests, plan.remoteHost == nil {
                    HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes()
                }
                let executable = try await self.freshLead.resolveExecutable(plan.runtime, plan.remoteHost)
                try await self.freshLead.requireDirectory(plan.workingDirectory, plan.remoteHost)
                let spec = plan.launchSpec(executablePath: executable, round1: prompts.round1)
                if plan.runtime == .antigravity, let command = spec.command {
                    try await self.freshLead.requireAntigravityReady(
                        command, plan.workingDirectory, plan.remoteHost, plan.tmuxSocketName
                    )
                }
                let isRealLaunch = self.freshLead.openSession == nil
                // Capture current partnerships before the new Lead enters the
                // roster and changes repository fallback ownership.
                let partneredWorkers = outgoingIsLead
                    ? HolyLeadParentage(self.sessions).workersByLead[outgoingID] ?? [] : []
                let opened = self.freshLead.openSession.map { $0(spec) } ?? self.createSession(with: spec, origin: .directLaunch)
                guard let fresh = opened else {
                    throw HolyFreshLeadError.launchFailed
                }
                let newToken = HolyLeadParentage.token(for: fresh)
                for worker in partneredWorkers {
                    self.setParentLead(newToken, for: worker.id)
                }
                if outgoingIsFocused {
                    self.setFocus(fresh, true)
                }
                self.placeFreshLeadBeside(fresh.id, sourceSessionID: outgoingID)
                self.handleRosterSelect(fresh.id)
                if isRealLaunch {
                    Ghostty.moveFocus(to: fresh.surfaceView)
                }
                self.freshLead.beginWarmup(for: fresh, prompts: prompts, runtime: plan.runtime)
                self.freshLead.finishReplacing(outgoingID, error: nil)
            } catch {
                self.freshLead.finishReplacing(outgoingID, error: error)
            }
        }
    }

    /// Places the new Fresh Lead immediately after the session it was spawned
    /// from so both remain easy to find side-by-side in the roster.
    private func placeFreshLeadBeside(_ sessionID: UUID, sourceSessionID: UUID) {
        if let sourceIndex = sessions.firstIndex(where: { $0.id == sourceSessionID }) {
            let desiredIndex = sourceIndex + 1
            if desiredIndex < sessions.count {
                let target = sessions[desiredIndex]
                if target.id != sessionID {
                    moveSession(sessionID, to: target.id)
                }
            }
        }
        persistSessionOrder()
    }

    /// Opens a native macOS folder picker and immediately boots a brand-new
    /// Antigravity Lead (`gemini-4-carbon`, `medium`) with the full three-round
    /// cold-boot warm-up in the chosen project directory.
    func presentNewLeadFolderPicker() {
        let panel = NSOpenPanel()
        panel.title = "Start New Lead in Folder"
        panel.message = "Choose a project folder to launch an Antigravity Lead with the 3-round warm-up."
        panel.prompt = "Start Lead"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = defaultNewLeadPickerDirectoryURL()

        guard panel.runModal() == .OK, let url = panel.url else { return }
        startNewLead(inDirectory: url.path)
    }

    private func defaultNewLeadPickerDirectoryURL() -> URL {
        let customCoding = freshLead.home.appendingPathComponent("Custom-Coding", isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: customCoding.path, isDirectory: &isDir), isDir.boolValue {
            return customCoding
        }
        if let selected = selectedSession,
           !selected.record.launchSpec.transport.isRemote,
           let cwd = selected.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           cwd.hasPrefix("/"),
           FileManager.default.fileExists(atPath: cwd) {
            let url = URL(fileURLWithPath: cwd, isDirectory: true)
            let parent = url.deletingLastPathComponent()
            if parent.path != "/", FileManager.default.fileExists(atPath: parent.path) {
                return parent
            }
            return url
        }
        return URL(fileURLWithPath: HolyLocalTmuxDefaults.workingDirectory, isDirectory: true)
    }

    /// Boots a standalone Antigravity Lead (`gemini-4-carbon`, `medium`) in
    /// `directory`, pins it to Today, focuses its terminal surface, and starts
    /// the three-round cold-boot warm-up (`Round 1/3` -> `Round 2/3` -> `Round 3/3`).
    func startNewLead(
        inDirectory directory: String,
        transport: HolySessionTransportSpec = .init(kind: .local),
        tmuxSocketName: String? = nil,
        title: String? = nil
    ) {
        let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let folderName = URL(fileURLWithPath: trimmed).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = !trimmedTitle.isEmpty ? trimmedTitle : (!folderName.isEmpty && folderName != "/" ? folderName : "Lead")
        var seedSpec = HolySessionLaunchSpec.interactiveTmuxShell(title: resolvedTitle)
        seedSpec.workingDirectory = trimmed
        seedSpec.transport = transport
        seedSpec.tmux?.socketName = tmuxSocketName ?? HolySessionTmuxSpec.defaultSocketName

        let plan: HolyFreshLeadLaunchPlan
        do {
            plan = try HolyFreshLeadLaunchPlan.make(
                runtime: HolyFreshLeadLaunchPlan.pinnedLeadRuntime,
                launchSpec: seedSpec,
                selection: nil,
                workingDirectory: trimmed,
                isLead: true
            )
        } catch {
            freshLead.standaloneLaunchError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }

        if freshLead.applySessionNote == nil {
            freshLead.applySessionNote = { [weak self] target, note in self?.setNote(target, to: note) }
        }
        freshLead.standaloneLaunchError = nil
        let prompts = HolyFreshLeadPrompts.load(home: freshLead.home)

        Task { [weak self] in
            guard let self else { return }
            do {
                if !HolyCoordWakeConsumer.isHostedByTests, plan.remoteHost == nil {
                    HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes()
                }
                let executable = try await self.freshLead.resolveExecutable(plan.runtime, plan.remoteHost)
                try await self.freshLead.requireDirectory(plan.workingDirectory, plan.remoteHost)
                let spec = plan.launchSpec(executablePath: executable, round1: prompts.round1)
                if plan.runtime == .antigravity, let command = spec.command {
                    try await self.freshLead.requireAntigravityReady(
                        command, plan.workingDirectory, plan.remoteHost, plan.tmuxSocketName
                    )
                }
                let isRealLaunch = self.freshLead.openSession == nil
                let opened = self.freshLead.openSession.map { $0(spec) }
                    ?? self.createSession(with: spec, origin: .directLaunch)
                guard let fresh = opened else {
                    throw HolyFreshLeadError.launchFailed
                }
                self.setFocus(fresh, true)
                self.handleRosterSelect(fresh.id)
                if isRealLaunch {
                    Ghostty.moveFocus(to: fresh.surfaceView)
                }
                self.freshLead.beginWarmup(for: fresh, prompts: prompts, runtime: plan.runtime)
            } catch {
                self.freshLead.standaloneLaunchError = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }
}
