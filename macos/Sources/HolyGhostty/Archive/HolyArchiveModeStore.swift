import AppKit
import Foundation
import OSLog

enum HolyArchiveSort: String, CaseIterable, Sendable {
    case relevance
    case newest
    case oldest

    var label: String {
        switch self {
        case .relevance: "by relevance"
        case .newest: "newest first"
        case .oldest: "oldest first"
        }
    }
}

enum HolyArchiveAnnotationMode: Sendable {
    case tag
    case note

    var kind: HolyArchiveAnnotation.Kind { self == .tag ? .tag : .note }
    var placeholder: String {
        self == .tag ? "Enter tag name (e.g. breakthrough)" : "Enter note text"
    }
}

enum HolyArchiveNavigationPane: Sendable {
    case parents
    case children
    case detail
}

@MainActor
final class HolyArchiveModeStore: ObservableObject {
    static let logger = Logger(subsystem: "org.holyghostty.app", category: "HolyArchive")
    static let maximumDisplayedSessions = 500

    @Published private(set) var isPresented = false {
        didSet {
            if isPresented != oldValue { presentationChanged(isPresented) }
        }
    }
    private let presentationChanged: @MainActor (Bool) -> Void
    @Published private(set) var sessions: [HolyArchiveSession] = []
    @Published private var localHarnesses: [HolyArchiveHarness] = []
    @Published private(set) var children: [HolyArchiveSession] = []
    @Published private(set) var annotations: [HolyArchiveAnnotation] = []
    @Published private(set) var transcript: [HolyArchiveMessage] = []
    @Published private(set) var recentChats: [HolyArchiveResearchChat] = []
    @Published private(set) var researchMessages: [HolyArchiveResearchMessage] = []
    @Published private(set) var indexProgress: HolyArchiveIndexProgress?
    @Published private(set) var lastIndexReceipt: HolyArchiveIndexReceipt?
    /// The latest result of importing retained agent-sessions history: what
    /// was imported, what is still unreconciled, or nil before the first run.
    @Published private(set) var predecessorImport: HolyArchiveAgentSessionsImportReceipt?
    /// What the import just did, kept on the status line until the Archive
    /// is closed. A reload of the session list clears `statusMessage`.
    @Published private(set) var predecessorImportNotice: String?
    @Published private(set) var isLoading = false
    @Published private(set) var isIndexing = false
    @Published private(set) var isSearching = false
    @Published private(set) var isResearching = false
    @Published private(set) var hasUnreadResearchAnswer = false
    @Published private(set) var isGeneratingTitle = false
    @Published private(set) var totalParentCount = 0
    @Published private(set) var childCountsByParentID: [String: Int] = [:]
    @Published private(set) var semanticStatus: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var selectedSearchResult: HolyArchiveSearchResult?
    @Published private(set) var findMatchCount = 0
    @Published private(set) var findMatchIndex = 0

    @Published var query = ""
    @Published var providerFilter: HolyArchiveHarness?
    @Published var sort: HolyArchiveSort = .relevance
    @Published var selectedSessionID: String?
    @Published var selectedChildID: String?
    @Published var transcriptIsPresented = false
    @Published var transcriptFindIsPresented = false
    @Published var transcriptFindQuery = ""
    @Published var annotationMode: HolyArchiveAnnotationMode?
    @Published var annotationDraft = ""
    @Published var chatIsPresented = false {
        didSet { if chatIsPresented { hasUnreadResearchAnswer = false } }
    }
    @Published var chatIsFullscreen = false
    @Published var chatHistoryIsPresented = false
    @Published var researchDraft = ""
    @Published var selectedChatID: String?
    @Published var researchModel: String
    @Published var reasoningEffort: String
    @Published var researchProvider: HolyArchiveResearchProvider
    @Published private(set) var researchModels: [HolyArchiveResearchProvider: [HolyArchiveResearchModelOption]] = [:]
    @Published private(set) var researchCatalogErrors: [HolyArchiveResearchProvider: String] = [:]
    @Published private(set) var loadingResearchCatalogs: Set<HolyArchiveResearchProvider> = []
    /// What the researcher is doing right now, nil between turns.
    @Published private(set) var researchStatus: String?
    /// The open chat's row: its title heads the sheet.
    @Published private(set) var selectedChat: HolyArchiveResearchChat?
    @Published var searchFocusNonce = 0
    @Published var researchFocusNonce = 0
    @Published var visibleTranscriptMessageID: String?
    @Published private(set) var navigationPane: HolyArchiveNavigationPane = .parents

    let registry: HolyArchiveProviderRegistry
    private let repository: HolyArchiveRepository?
    private let indexer: HolyArchiveIndexer?
    private var embeddingWorker: HolyArchiveEmbeddingWorker?
    private let storageMigrator: HolyArchiveLegacyDatabaseMigrator?
    private let predecessorImporter: HolyArchiveAgentSessionsImporter?
    private var search: HolyArchiveHybridSearch?
    private var researchAgent: HolyArchiveResearchAgent?
    /// Owned by the store, never by a view's .task lifetime. Navigating away
    /// keeps the store and its turn alive until the answer has been saved.
    private(set) var researchTask: Task<Void, Never>?
    private let embeddingPacer: HolyArchiveWritePacer
    private let researchClient: (any HolyArchiveResearchModeling)?
    private let federation: HolyArchiveFederation
    private let remoteHostsProvider: @MainActor () -> [HolyRemoteHostRecord]
    private let resumeHandler: @MainActor (HolyArchiveSession) -> Bool
    private let copyPasteboard: NSPasteboard
    private var searchResponse: HolyArchiveSearchResponse?
    private var federatedChildCountsByParentID: [String: Int] = [:]
    private var didPrepare = false
    private var loadGeneration = 0
    private var searchGeneration = 0
    private var childrenLoadGeneration = 0
    private var annotationLoadGeneration = 0
    private var availabilityTask: Task<Void, Never>?
    private var lastLeftNavigationPane: HolyArchiveNavigationPane = .parents

    init(
        registry: HolyArchiveProviderRegistry = .init(),
        databaseURL: URL = HolyDatabasePaths.archiveDatabaseURL,
        federation: HolyArchiveFederation? = nil,
        remoteHostsProvider: @escaping @MainActor () -> [HolyRemoteHostRecord] = { [] },
        copyPasteboard: NSPasteboard = .general,
        researchClient: (any HolyArchiveResearchModeling)? = nil,
        predecessorIndexURL: URL? = nil,
        predecessorWorkingDirectory: URL? = nil,
        resumeHandler: @escaping @MainActor (HolyArchiveSession) -> Bool,
        presentationChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.presentationChanged = presentationChanged
        self.registry = registry
        self.remoteHostsProvider = remoteHostsProvider
        self.resumeHandler = resumeHandler
        self.copyPasteboard = copyPasteboard
        let initialResearchModel = Self.initialResearchModel(defaults: .standard)
        self.researchModel = initialResearchModel
        self.researchProvider = UserDefaults.standard.string(forKey: "holy.archive.research.provider")
            .flatMap(HolyArchiveResearchProvider.init(rawValue:)) ?? .infer(initialResearchModel)
        self.reasoningEffort = UserDefaults.standard.string(forKey: "holy.archive.research.effort") ?? "xhigh"
        let pacer = HolyArchiveWritePacer(isForeground: {
            await MainActor.run { NSApp.isActive }
        })
        self.embeddingPacer = pacer
        self.researchClient = researchClient
        self.federation = federation ?? HolyArchiveFederation(pacer: pacer)
        do {
            let repository = try HolyArchiveRepository(databaseURL: databaseURL)
            let search = HolyArchiveHybridSearch(repository: repository)
            let tools = HolyArchiveResearchTools(
                repository: repository, search: search, registry: registry
            )
            self.repository = repository
            let indexer = HolyArchiveIndexer(
                repository: repository,
                registry: registry,
                pacer: pacer
            )
            self.indexer = indexer
            self.embeddingWorker = HolyArchiveEmbeddingWorker(
                repository: repository,
                pacer: pacer
            )
            let isDefaultArchive = databaseURL.standardizedFileURL
                == HolyDatabasePaths.archiveDatabaseURL.standardizedFileURL
            self.storageMigrator = HolyArchiveLegacyDatabaseMigrator(
                sourceURL: isDefaultArchive ? HolyDatabasePaths.databaseURL : nil,
                destinationURL: databaseURL,
                pacer: pacer
            )
            // Only the running app's own Archive reads the operator's
            // agent-sessions index; any other database, and any test host,
            // imports solely what it is handed.
            self.predecessorImporter = HolyArchiveAgentSessionsImporter(
                sourceURL: predecessorIndexURL
                    ?? Self.defaultPredecessorIndexURL(isDefaultArchive: isDefaultArchive),
                repository: repository,
                indexer: indexer,
                workingDirectory: predecessorWorkingDirectory
                    ?? (isDefaultArchive
                        ? HolyArchiveAgentSessionsImporter.defaultWorkingDirectory
                        : databaseURL.deletingLastPathComponent()
                            .appendingPathComponent("AgentSessionsImport", isDirectory: true)),
                registry: registry,
                pacer: pacer
            )
            self.search = search
            self.researchAgent = HolyArchiveResearchAgent(repository: repository, tools: tools, model: researchClient)
        } catch {
            repository = nil
            indexer = nil
            embeddingWorker = nil
            storageMigrator = nil
            predecessorImporter = nil
            search = nil
            researchAgent = nil
            errorMessage = "Library storage could not open: \(error.localizedDescription)"
        }
    }

    static func initialResearchModel(defaults: UserDefaults) -> String {
        if let saved = defaults.string(forKey: "holy.archive.research.model") { return saved }
        if defaults.string(forKey: "holy.intelligence.deep.source") == nil,
           let legacy = defaults.string(forKey: "holy.intelligence.deep.model")?.holyArchiveNilIfBlank,
           legacy.hasPrefix("gpt-") || legacy.hasPrefix("claude-") { return legacy }
        return defaults.string(forKey: "holy.archive.research.provider") == "anthropic"
            ? "claude-opus-4-6" : HolyIntelligenceRole.deep.defaultModel
    }

    var availableHarnesses: [HolyArchiveHarness] {
        guard !remoteHosts.isEmpty else { return localHarnesses }
        return HolyArchiveHarness.allCases
    }

    private func refreshProviderAvailability() {
        guard availabilityTask == nil else { return }
        let registry = registry
        availabilityTask = Task { [weak self] in
            let local = await Task.detached(priority: .utility) {
                registry.availableProviders.map(\.harness)
            }.value
            self?.localHarnesses = local
            self?.availabilityTask = nil
        }
    }

    var canModifySelectedSession: Bool {
        selectedSession?.isRemoteArchiveSession == false
    }

    private var remoteHosts: [HolyArchiveRemoteHost] {
        remoteHostsProvider()
            .map(HolyArchiveRemoteHost.init)
            .filter { $0.sshDestination.holyArchiveNilIfBlank != nil }
    }

    var selectedParent: HolyArchiveSession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }

    var selectedSession: HolyArchiveSession? {
        if let selectedChildID, let child = children.first(where: { $0.id == selectedChildID }) { return child }
        return selectedParent
    }

    var headerTitle: String {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Search: \(query) (\(sessions.count) sessions, \(matchingChildCount) child matches · \(sort.label))"
        }
        if let providerFilter {
            return "\(providerFilter.displayName) (\(totalParentCount) sessions)"
        }
        if totalParentCount > Self.maximumDisplayedSessions {
            return "All Sessions (\(sessions.count)/\(totalParentCount) newest first)"
        }
        return "All Sessions (\(totalParentCount))"
    }

    var matchingChildCount: Int {
        searchResponse?.matchingChildrenByParentID.values.reduce(0) { $0 + $1.count } ?? 0
    }

    /// True while the list shows search results rather than the newest sessions.
    var isSearchActive: Bool {
        searchResponse != nil
    }

    var childCountForSelectedParent: Int {
        selectedParent.flatMap { childCountsByParentID[$0.id] } ?? 0
    }

    func present() {
        isPresented = true
        refreshProviderAvailability()
        if chatIsPresented { hasUnreadResearchAnswer = false }
        if !didPrepare {
            didPrepare = true
            prepare()
        } else {
            refreshSessions()
        }
    }

    /// Starts background Library indexing without presenting the Library face,
    /// so first-launch intro playback warms the SQLite index before the user presses ⌘L.
    func warmInBackgroundIfNeeded() {
        guard !didPrepare else { return }
        didPrepare = true
        prepare()
    }

    func dismiss() {
        isPresented = false
        chatIsFullscreen = false
        predecessorImportNotice = nil
    }

    func clearError() {
        errorMessage = nil
    }

    func toggle() {
        if isPresented { dismiss() } else { present() }
    }

    func prepare() {
        guard repository != nil else { return }
        isLoading = true
        statusMessage = "Loading indexed sessions..."
        refreshSessions()
        let storedProgress = try? repository?.storedIndexProgress()
        if let storedProgress { indexProgress = storedProgress }
        let explicitAutoIndex = UserDefaults.standard.object(forKey: "holy.archive.autoIndex") as? Bool
        let shouldIndex = explicitAutoIndex ?? true
        // Availability checks run on the indexer's executor, never while the
        // main actor is opening history or accepting terminal navigation.
        if !registry.providers.isEmpty, shouldIndex || storedProgress != nil {
            incrementalIndex()
        } else {
            migrateLegacyStorageOnly()
        }
        refreshRecentChats()
    }

    func refreshSessions() {
        guard let repository else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let filter = providerFilter
        let activeResponse = searchResponse
        let hosts = remoteHosts
        Task {
            do {
                if let activeResponse {
                    let loaded = Self.sorted(activeResponse.results, by: sort).map(\.session)
                    let localIDs = loaded.filter { !$0.isRemoteArchiveSession }.map(\.id)
                    let localCounts = try await Task.detached {
                        try repository.childCounts(parentIDs: localIDs)
                    }.value
                    guard generation == loadGeneration else { return }
                    sessions = loaded
                    totalParentCount = loaded.count
                    childCountsByParentID = localCounts.merging(
                        federatedChildCountsByParentID,
                        uniquingKeysWith: { _, remote in remote }
                    )
                    finishSessionLoad(loaded: loaded, clearStatus: false)
                    return
                }

                let query = HolyArchiveSearchQuery(
                    text: "", harness: filter, rawHarness: nil,
                    project: nil, after: nil, before: nil, tags: []
                )
                let local = try await Task.detached {
                    try repository.sessions(query: query, parentsOnly: true)
                }.value
                let cached = await federation.parents(
                    hosts: hosts,
                    query: query,
                    limit: Self.maximumDisplayedSessions,
                    policy: .cacheOnly
                )
                guard generation == loadGeneration else { return }
                try await applySessionLoad(
                    local: local,
                    remote: cached,
                    repository: repository,
                    generation: generation
                )

                guard !hosts.isEmpty, generation == loadGeneration else { return }
                let refreshed = await federation.parents(
                    hosts: hosts,
                    query: query,
                    limit: Self.maximumDisplayedSessions,
                    policy: .refresh
                )
                guard generation == loadGeneration else { return }
                try await applySessionLoad(
                    local: local,
                    remote: refreshed,
                    repository: repository,
                    generation: generation
                )
                if !refreshed.notices.isEmpty {
                    statusMessage = refreshed.notices.joined(separator: " ")
                }
            } catch {
                isLoading = false
                fail("Loading the library failed", error)
            }
        }
    }

    private func applySessionLoad(
        local: [HolyArchiveSession],
        remote: HolyArchiveFederatedSessions,
        repository: HolyArchiveRepository,
        generation: Int
    ) async throws {
        let loaded = Array(
            (local + remote.sessions)
                .sorted {
                    if $0.activityAt != $1.activityAt { return $0.activityAt > $1.activityAt }
                    return $0.id < $1.id
                }
                .prefix(Self.maximumDisplayedSessions)
        )
        let localIDs = loaded.filter { !$0.isRemoteArchiveSession }.map(\.id)
        let localCounts = try await Task.detached {
            try repository.childCounts(parentIDs: localIDs)
        }.value
        guard generation == loadGeneration else { return }
        federatedChildCountsByParentID = remote.childCounts
        sessions = loaded
        totalParentCount = local.count + remote.total
        childCountsByParentID = localCounts.merging(remote.childCounts) { _, remote in remote }
        finishSessionLoad(loaded: loaded)
    }

    private var lastLoadedRemoteParentID: String?

    private func finishSessionLoad(loaded: [HolyArchiveSession], clearStatus: Bool = true) {
        isLoading = false
        if clearStatus { statusMessage = nil }
        if selectedSessionID.flatMap({ id in loaded.first { $0.id == id } }) == nil {
            selectedSessionID = loaded.first?.id
        }
        if searchResponse == nil,
           let id = selectedSessionID,
           let selected = loaded.first(where: { $0.id == id }),
           selected.isRemoteArchiveSession,
           lastLoadedRemoteParentID == id {
            return
        }
        selectParent(selectedSessionID)
    }

    func incrementalIndex() {
        refreshProviderAvailability()
        guard let indexer, let repository, !isIndexing else { return }
        isIndexing = true
        statusMessage = "Checking for new sessions..."
        Task {
            guard await migrateLegacyStorageIfNeeded() else {
                indexProgress = nil
                isIndexing = false
                return
            }
            var receipt = await indexer.incrementalUpdate(maxAgeHours: HolyArchiveIndexer.startupWindowHours) { progress in
                await MainActor.run { self.indexProgress = progress }
            }
            // After the native pass, so a session whose transcript is still
            // on disk is indexed from it and never imported as a retained copy.
            let imported = await importPredecessorHistory(force: false)
            do {
                _ = try await Task.detached {
                    try HolyArchiveLegacySummaryImporter.migrate(repository: repository)
                }.value
            } catch {
                receipt.failures.append("Legacy title migration: \(error.localizedDescription)")
            }
            lastIndexReceipt = receipt
            indexProgress = nil
            isIndexing = false
            statusMessage = receipt.sessionsIndexed == 0
                ? "Library is current."
                : "Indexed \(receipt.sessionsIndexed) new or changed sessions."
            if !receipt.failures.isEmpty {
                errorMessage = "Library update completed with \(receipt.failures.count) failure(s): \(receipt.failures[0])"
            }
            report(imported)
            await search?.invalidateCache()
            refreshSessions()
        }
    }

    func fullReindex() {
        guard let indexer, let repository, !isIndexing else { return }
        isIndexing = true
        statusMessage = "Rebuilding the library..."
        Task {
            guard await migrateLegacyStorageIfNeeded() else {
                indexProgress = nil
                isIndexing = false
                return
            }
            var receipt = await indexer.fullReindex { progress in
                await MainActor.run { self.indexProgress = progress }
            }
            // A rebuild the user asked for re-reads every source, the
            // agent-sessions index included; rows the Archive holds are
            // verified again and nothing is written twice.
            let imported = await importPredecessorHistory(force: true)
            do {
                _ = try await Task.detached {
                    try HolyArchiveLegacySummaryImporter.migrate(repository: repository)
                }.value
            } catch {
                receipt.failures.append("Legacy title migration: \(error.localizedDescription)")
            }
            lastIndexReceipt = receipt
            indexProgress = nil
            isIndexing = false
            statusMessage = "Indexed \(receipt.sessionsIndexed) sessions, \(receipt.messagesIndexed) messages, and \(receipt.chunksCreated) chunks."
            if !receipt.failures.isEmpty {
                errorMessage = "Reindex completed with \(receipt.failures.count) failure(s): \(receipt.failures[0])"
            }
            report(imported)
            await search?.invalidateCache()
            searchResponse = nil
            refreshSessions()
        }
    }

    var canChangeEmbeddingConfiguration: Bool { !isIndexing && !isSearching && !isResearching }

    /// Rebind the canonical search, embedding worker and research tools together.
    /// Changing configuration never starts a model request or an embedding backfill.
    func refreshEmbeddingConfiguration() {
        guard canChangeEmbeddingConfiguration, let repository else { return }
        let embedder = HolyArchiveEmbeddingProviderFactory.makeConfigured()
        let search = HolyArchiveHybridSearch(repository: repository, embedder: embedder)
        self.search = search
        embeddingWorker = HolyArchiveEmbeddingWorker(repository: repository, embedder: embedder, pacer: embeddingPacer)
        researchAgent = HolyArchiveResearchAgent(repository: repository,
            tools: HolyArchiveResearchTools(repository: repository, search: search, registry: registry), model: researchClient)
        searchGeneration += 1
        searchResponse = nil
        selectedSearchResult = nil
        semanticStatus = nil
        statusMessage = "Search model updated. Run a search to use it."
        refreshSessions()
    }

    func generateMissingEmbeddings() {
        guard let embeddingWorker, !isIndexing else { return }
        isIndexing = true
        Task {
            guard await migrateLegacyStorageIfNeeded() else {
                indexProgress = nil
                isIndexing = false
                return
            }
            let receipt = await embeddingWorker.generateMissingEmbeddings { progress in
                await MainActor.run { self.indexProgress = progress }
            }
            lastIndexReceipt = receipt
            indexProgress = nil
            isIndexing = false
            statusMessage = "Generated \(receipt.embeddingsCreated) embeddings."
            errorMessage = receipt.failures.first
            await search?.invalidateCache()
        }
    }

    private func migrateLegacyStorageOnly() {
        guard !isIndexing else { return }
        isIndexing = true
        Task {
            var imported: HolyArchiveAgentSessionsImportReceipt?
            if await migrateLegacyStorageIfNeeded() {
                imported = await importPredecessorHistory(force: false)
            }
            indexProgress = nil
            isIndexing = false
            report(imported)
            if imported?.written.total ?? 0 > 0 { await search?.invalidateCache() }
            refreshSessions()
        }
    }

    /// The agent-sessions index an Archive imports when it is handed none:
    /// the operator's own, and only for the running app's default database.
    /// A test host that opens that database still imports nothing by
    /// default, so no test copies the operator's history by accident.
    nonisolated static func defaultPredecessorIndexURL(
        isDefaultArchive: Bool,
        hostedByTests: Bool = HolyArchiveProviderCredentials.isHostedByTests
    ) -> URL? {
        isDefaultArchive && !hostedByTests ? HolyArchiveAgentSessionsImporter.defaultSourceURL : nil
    }

    /// Imports the history agent-sessions retained, resumes an interrupted
    /// import, or returns the recorded result without touching either store.
    private func importPredecessorHistory(force: Bool) async -> HolyArchiveAgentSessionsImportReceipt? {
        guard let predecessorImporter else { return nil }
        let receipt = await predecessorImporter.importIfNeeded(force: force) { progress in
            await MainActor.run { self.indexProgress = progress }
        }
        predecessorImport = receipt
        return receipt
    }

    /// Says what the import did, or that it is not finished. A recorded
    /// result that changed nothing this time stays quiet unless it is a
    /// problem the reader still has to know about.
    private func report(_ receipt: HolyArchiveAgentSessionsImportReceipt?) {
        guard let receipt else { return }
        switch receipt.outcome {
        case .sourceAbsent:
            break
        case .complete:
            guard !receipt.wasNoOp else { return }
            predecessorImportNotice = receipt.headline
        case .paused:
            predecessorImportNotice = receipt.headline
        case .incomplete, .failed:
            Self.logger.error("\(receipt.headline, privacy: .public)")
            errorMessage = [errorMessage, receipt.headline].compactMap { $0 }.joined(separator: " ")
        }
    }

    private func migrateLegacyStorageIfNeeded() async -> Bool {
        guard let storageMigrator else { return true }
        do {
            let receipt = try await storageMigrator.migrateIfNeeded { progress in
                await MainActor.run { self.indexProgress = progress }
            }
            if receipt.totalRows > 0 {
                statusMessage = "Moved \(receipt.completedRows) legacy Library rows into \(HolyArchiveDatabaseSchema.filename)."
                refreshSessions()
            }
            return receipt.didComplete
        } catch {
            fail("Library database migration failed", error)
            return false
        }
    }

    func performSearch() {
        guard let search, !isSearching else { return }
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            clearSearch()
            return
        }
        var effective = value
        if let providerFilter, HolyArchiveSearchParser.parse(value).harness == nil {
            effective += " harness:\"\(providerFilter.rawValue)\""
        }
        searchGeneration += 1
        let generation = searchGeneration
        let hosts = remoteHosts
        isSearching = true
        statusMessage = "Searching the library..."
        Task {
            do {
                let local = try await search.search(effective, limit: 50)
                let cached = await federation.search(
                    hosts: hosts,
                    query: local.query,
                    semanticQueryVector: local.semanticQueryVector,
                    limit: 50,
                    policy: .cacheOnly
                )
                guard generation == searchGeneration else { return }
                applySearch(local: local, remote: cached)

                guard !hosts.isEmpty, generation == searchGeneration else { return }
                let refreshed = await federation.search(
                    hosts: hosts,
                    query: local.query,
                    semanticQueryVector: local.semanticQueryVector,
                    limit: 50,
                    policy: .refresh
                )
                guard generation == searchGeneration else { return }
                applySearch(local: local, remote: refreshed)
            } catch {
                guard generation == searchGeneration else { return }
                isSearching = false
                fail("Search failed", error)
            }
        }
    }

    private func applySearch(
        local: HolyArchiveSearchResponse,
        remote: HolyArchiveFederatedSearch
    ) {
        let combined = Self.sorted(local.results + remote.results, by: .relevance)
        let visible = Array(combined.prefix(50))
        let visibleIDs = Set(visible.map(\.session.id))
        let children = local.matchingChildrenByParentID
            .merging(remote.matchingChildren) { local, remote in local + remote }
            .filter { visibleIDs.contains($0.key) }
        let response = HolyArchiveSearchResponse(
            query: local.query,
            results: visible,
            matchingChildrenByParentID: children,
            semanticStatus: local.semanticStatus,
            semanticQueryVector: local.semanticQueryVector,
            elapsedMilliseconds: local.elapsedMilliseconds
        )
        searchResponse = response
        federatedChildCountsByParentID = remote.childCounts
        semanticStatus = remote.results.isEmpty
            ? local.semanticStatus
            : [
                local.semanticStatus,
                local.semanticQueryVector == nil
                    ? "Remote hosts contribute indexed keyword matches."
                    : "Remote hosts contribute indexed keyword and semantic matches.",
            ].compactMap { $0 }.joined(separator: " ")
        selectedSearchResult = response.results.first
        sort = .relevance
        isSearching = false
        if response.results.isEmpty {
            statusMessage = remote.notices.isEmpty
                ? "No sessions matched."
                : "No sessions matched. \(remote.notices.joined(separator: " "))"
        } else {
            statusMessage = "Found \(response.results.count) sessions in \(Int(response.elapsedMilliseconds)) ms."
            if !remote.notices.isEmpty {
                statusMessage? += " \(remote.notices.joined(separator: " "))"
            }
        }
        refreshSessions()
    }

    func clearSearch() {
        searchGeneration += 1
        query = ""
        searchResponse = nil
        selectedSearchResult = nil
        semanticStatus = nil
        sort = .relevance
        refreshSessions()
    }

    func cycleProviderFilter() {
        let options: [HolyArchiveHarness?] = [nil] + availableHarnesses.map(Optional.some)
        let index = options.firstIndex { $0 == providerFilter } ?? 0
        providerFilter = options[(index + 1) % options.count]
        searchResponse = nil
        if query.holyArchiveNilIfBlank != nil { performSearch() } else { refreshSessions() }
    }

    func setProviderFilter(_ filter: HolyArchiveHarness?) {
        providerFilter = filter
        searchResponse = nil
        if query.holyArchiveNilIfBlank != nil { performSearch() } else { refreshSessions() }
    }

    func cycleSort() {
        guard searchResponse != nil else { return }
        let values = HolyArchiveSort.allCases
        let index = values.firstIndex(of: sort) ?? 0
        sort = values[(index + 1) % values.count]
        refreshSessions()
    }

    func selectParent(_ id: String?) {
        navigationPane = .parents
        lastLeftNavigationPane = .parents
        selectedSessionID = id
        selectedChildID = nil
        transcriptIsPresented = false
        transcriptFindIsPresented = false
        childrenLoadGeneration += 1
        let generation = childrenLoadGeneration
        guard let id, let repository else {
            lastLoadedRemoteParentID = nil
            children = []
            annotations = []
            return
        }
        if let response = searchResponse {
            lastLoadedRemoteParentID = nil
            selectedSearchResult = response.results.first { $0.session.id == id }
            children = response.matchingChildrenByParentID[id] ?? []
        } else if let session = selectedParent, session.isRemoteArchiveSession {
            lastLoadedRemoteParentID = session.id
            selectedSearchResult = nil
            children = []
            if childCountsByParentID[session.id] != 0 {
                Task {
                    let cached = await federation.children(of: session, policy: .cacheOnly)
                    guard generation == childrenLoadGeneration, selectedSessionID == session.id else { return }
                    children = cached
                    if selectedChildID.flatMap({ childID in cached.first { $0.id == childID } }) == nil {
                        selectedChildID = nil
                    }
                    let refreshed = await federation.children(of: session, policy: .refresh)
                    guard generation == childrenLoadGeneration, selectedSessionID == session.id else { return }
                    children = refreshed
                    if selectedChildID.flatMap({ childID in refreshed.first { $0.id == childID } }) == nil {
                        selectedChildID = nil
                    }
                }
            }
        } else {
            lastLoadedRemoteParentID = nil
            selectedSearchResult = nil
            children = (try? repository.relatedChildren(of: id)) ?? []
        }
        reloadAnnotations()
    }

    func selectChild(_ id: String?) {
        navigationPane = .children
        lastLeftNavigationPane = .children
        selectedChildID = id
        transcriptIsPresented = false
        transcriptFindIsPresented = false
        reloadAnnotations()
    }

    func reloadAnnotations() {
        annotationLoadGeneration += 1
        let generation = annotationLoadGeneration
        guard let session = selectedSession, let repository else {
            annotations = []
            return
        }
        if session.isRemoteArchiveSession {
            annotations = []
            Task {
                let cached = await federation.annotations(for: session, policy: .cacheOnly)
                guard generation == annotationLoadGeneration, selectedSession?.id == session.id else { return }
                annotations = cached
                let refreshed = await federation.annotations(for: session, policy: .refresh)
                guard generation == annotationLoadGeneration, selectedSession?.id == session.id else { return }
                annotations = refreshed
            }
            return
        }
        do {
            annotations = try repository.annotations(sessionID: session.id)
        } catch {
            fail("Loading annotations failed", error)
        }
    }

    func beginAnnotation(_ mode: HolyArchiveAnnotationMode) {
        guard let session = selectedSession else { return }
        guard !session.isRemoteArchiveSession else {
            errorMessage = "Remote libraries are read-only. Tags and notes stay on their owning host."
            return
        }
        annotationDraft = ""
        annotationMode = mode
    }

    func cancelAnnotation() {
        annotationDraft = ""
        annotationMode = nil
    }

    func saveAnnotation() {
        guard let repository, let session = selectedSession, let mode = annotationMode else { return }
        guard !session.isRemoteArchiveSession else {
            errorMessage = "Remote libraries are read-only. No annotation was written."
            cancelAnnotation()
            return
        }
        do {
            _ = try repository.addAnnotation(
                sessionID: session.id, kind: mode.kind, value: annotationDraft
            )
            statusMessage = "\(mode == .tag ? "Tag" : "Note") saved."
            cancelAnnotation()
            reloadAnnotations()
        } catch {
            fail("Saving the annotation failed", error)
        }
    }

    func deleteAnnotation(_ annotation: HolyArchiveAnnotation) {
        guard let repository, let session = selectedSession else { return }
        guard !session.isRemoteArchiveSession else {
            errorMessage = "Remote libraries are read-only. No annotation was deleted."
            return
        }
        do {
            try repository.deleteAnnotation(id: annotation.id)
            reloadAnnotations()
        } catch {
            fail("Deleting the annotation failed", error)
        }
    }

    func showTranscript() {
        guard let session = selectedSession, let repository else { return }
        if let unavailable = session.transcriptUnavailableReason {
            statusMessage = unavailable
            return
        }
        transcriptIsPresented = true
        transcript = []
        visibleTranscriptMessageID = nil
        statusMessage = "Loading transcript..."
        if session.isRemoteArchiveSession {
            Task {
                let cached = await federation.messages(for: session, policy: .cacheOnly)
                guard transcriptIsPresented, selectedSession?.id == session.id else { return }
                if !cached.isEmpty {
                    transcript = cached
                    statusMessage = nil
                    recomputeFind()
                }
                let loaded = await federation.messages(for: session, policy: .refresh)
                guard transcriptIsPresented, selectedSession?.id == session.id else { return }
                transcript = loaded
                statusMessage = loaded.isEmpty ? "No cached or live messages found." : nil
                recomputeFind()
            }
            return
        }
        let provider = registry.provider(for: session.harness)
        Task {
            do {
                var loaded = try await Task.detached {
                    try repository.messages(sessionID: session.id)
                }.value
                let nonEmpty = loaded.filter { $0.content.holyArchiveNilIfBlank != nil }.count
                if loaded.isEmpty || nonEmpty * 2 <= loaded.count,
                   !session.isRetainedFromAgentSessions,
                   let provider,
                   let parsed = try await Task.detached(operation: {
                       try provider.parseSession(at: URL(fileURLWithPath: session.rawPath))
                   }).value {
                    loaded = parsed.1
                }
                guard transcriptIsPresented, selectedSession?.id == session.id else { return }
                transcript = loaded
                statusMessage = loaded.isEmpty ? "No messages found." : nil
                recomputeFind()
            } catch {
                guard transcriptIsPresented else { return }
                fail("Loading the transcript failed", error)
            }
        }
    }

    func closeTranscript() {
        transcriptIsPresented = false
        transcriptFindIsPresented = false
        transcriptFindQuery = ""
        transcript = []
        visibleTranscriptMessageID = nil
        findMatchCount = 0
        findMatchIndex = 0
    }

    func showTranscriptFind() {
        guard transcriptIsPresented, !transcript.isEmpty else {
            statusMessage = "Transcript is still loading."
            return
        }
        transcriptFindIsPresented = true
        recomputeFind()
    }

    func recomputeFind() {
        let needle = transcriptFindQuery
        findMatchCount = transcript.reduce(0) {
            $0 + HolyArchiveTranscriptFind.ranges(of: needle, in: $1.content).count
        }
        findMatchIndex = findMatchCount == 0 ? 0 : min(findMatchIndex, findMatchCount - 1)
    }

    func nextFindMatch(_ direction: Int = 1) {
        guard findMatchCount > 0 else { return }
        findMatchIndex = (findMatchIndex + direction + findMatchCount) % findMatchCount
    }

    func copyResumeCommand() {
        guard let session = selectedSession else { return }
        guard !session.isRemoteArchiveSession else {
            errorMessage = "That resume command belongs on \(session.archiveSource.hostLabel). Use Resume to run it through Holy's managed remote roster."
            return
        }
        guard let command = session.resumeCommand else {
            errorMessage = session.resumeUnavailableReason ?? "This provider has no safe native resume command."
            return
        }
        copy(command, success: "Resume command copied.")
    }

    func copyTranscript() {
        let rendered = transcript.map { "[\($0.role.rawValue.capitalized)]\n\($0.content)" }.joined(separator: "\n\n")
        guard !rendered.isEmpty else { return }
        copy(rendered, success: "Copied \(rendered.components(separatedBy: .newlines).count) transcript lines.")
    }

    func copyVisibleTranscriptMessage() {
        guard let message = visibleTranscriptMessageID.flatMap({ id in
            transcript.first { $0.id == id }
        }) ?? transcript.first else { return }
        copy(message.content, success: "Copied visible \(message.role.rawValue) message.")
    }

    func resumeSelected() {
        guard let session = selectedSession else { return }
        if let reason = session.resumeUnavailableReason {
            errorMessage = reason
            return
        }
        guard HolyArchiveResumeLaunchSpec.make(for: session) != nil else {
            errorMessage = "\(session.harness.displayName) does not expose a safe in-process resume target."
            return
        }
        if resumeHandler(session) {
            statusMessage = "Resumed \(session.shortID) in the roster."
            dismiss()
        } else {
            errorMessage = "Holy could not create the roster session. No alternate path was used."
        }
    }

    func generateTitle() {
        guard let session = selectedSession, let repository, !isGeneratingTitle else { return }
        if let unavailable = session.transcriptUnavailableReason {
            errorMessage = unavailable
            return
        }
        guard !session.isRemoteArchiveSession else {
            errorMessage = "Remote libraries are read-only. Generate the title on \(session.archiveSource.hostLabel)."
            return
        }
        isGeneratingTitle = true
        Task {
            do {
                let messages = try await Task.detached { try repository.messages(sessionID: session.id) }.value
                let transcript = Self.boundedTranscript(messages)
                let response = try await HolyIntelligenceRouter.shared.complete(
                    role: .fast,
                    prompt: """
                    Write a 6-8 word title for this coding session. Be specific about what was built or fixed. Use past tense and no punctuation at the end.

                    Examples:
                    - Added dark mode toggle to settings page
                    - Fixed auth token refresh race condition
                    - Built CSV export for analytics dashboard
                    - Debugged memory leak in worker pool

                    FULL SESSION TRANSCRIPT:
                    \(transcript)

                    Title:
                    """,
                    workingDirectory: session.projectPath
                )
                let title = Self.normalizedTitle(response.text)
                guard !title.isEmpty else { throw HolyIntelligenceError.emptyResponse }
                try repository.saveSummary(
                    sessionID: session.id, summary: title,
                    model: response.model, contentHash: session.contentHash
                )
                statusMessage = "Generated title: \(title)"
                isGeneratingTitle = false
                refreshSessions()
            } catch {
                isGeneratingTitle = false
                fail("Title generation failed", error)
            }
        }
    }

    func toggleChat() {
        if chatIsPresented {
            chatIsPresented = false
            chatIsFullscreen = false
        } else {
            chatIsPresented = true
            ensureChat()
        }
    }

    var researchTabTitle: String {
        if isResearching { return "ask · working" }
        return hasUnreadResearchAnswer ? "ask · ready" : "ask"
    }

    var researchModelOption: HolyArchiveResearchModelOption {
        researchModels[researchProvider]?.first(where: { $0.id == researchModel })
            ?? (researchProvider == .openai ? .openAI(researchModel)
                : .init(id: researchModel, title: researchModel, efforts: ["default"]))
    }

    var canSubmitResearch: Bool {
        !isResearching && researchDraft.holyArchiveNilIfBlank != nil && researchModel.holyArchiveNilIfBlank != nil
    }

    var researchEfforts: [String] {
        let efforts = researchModelOption.efforts
        // An existing chat's saved setting remains visible until explicitly changed.
        return efforts.contains(reasoningEffort) ? efforts : efforts + [reasoningEffort]
    }

    /// The sheet head: the model's title once it lands, the prompt until then,
    /// "new chat" before anything is sent.
    var researchTitle: String {
        guard let title = selectedChat?.title.holyArchiveNilIfBlank, title != "New chat" else { return "new chat" }
        return title
    }

    /// The newest top-tier model of every family each lab serves right now.
    var researchShortlist: [HolyArchiveResearchShortlist.Group] {
        HolyArchiveResearchShortlist.groups(
            openAI: researchModels[.openai] ?? [], anthropic: researchModels[.anthropic] ?? []
        )
    }

    var isLoadingResearchCatalogs: Bool { !loadingResearchCatalogs.isEmpty }

    /// Both catalogs at once; a lab whose key is missing reports it in its own
    /// menu section and never blocks the other.
    func refreshResearchCatalogs() async {
        await withTaskGroup(of: Void.self) { group in
            for provider in HolyArchiveResearchProvider.allCases {
                group.addTask { await self.refreshResearchModels(provider) }
            }
        }
    }

    func selectResearchProvider(_ provider: HolyArchiveResearchProvider) {
        guard !isResearching, researchProvider != provider else { return }
        researchProvider = provider
        researchModel = UserDefaults.standard.string(forKey: "holy.archive.research.\(provider.rawValue).model")
            ?? ""
        reasoningEffort = "default"
        saveResearchSelection()
    }

    /// The lab follows the model: a shortlist pick names it, a typed id infers it.
    func selectResearchModel(_ model: String, provider: HolyArchiveResearchProvider? = nil) {
        guard !isResearching else { return }
        researchProvider = provider ?? .infer(model)
        researchModel = model
        if !researchModelOption.efforts.contains(reasoningEffort) { reasoningEffort = "default" }
        saveResearchSelection()
    }

    func selectResearchEffort(_ effort: String) {
        guard !isResearching else { return }
        reasoningEffort = effort
        saveResearchSelection()
    }

    private func saveResearchSelection() {
        let defaults = UserDefaults.standard
        defaults.set(researchProvider.rawValue, forKey: "holy.archive.research.provider")
        defaults.set(researchModel, forKey: "holy.archive.research.model")
        defaults.set(researchModel, forKey: "holy.archive.research.\(researchProvider.rawValue).model")
        defaults.set(reasoningEffort, forKey: "holy.archive.research.effort")
    }

    func refreshResearchModels(_ provider: HolyArchiveResearchProvider) async {
        guard !loadingResearchCatalogs.contains(provider) else { return }
        loadingResearchCatalogs.insert(provider)
        defer { loadingResearchCatalogs.remove(provider) }
        do {
            let models = try await HolyArchiveResearchAPI().models(provider: provider)
            researchModels[provider] = models
            researchCatalogErrors[provider] = models.isEmpty ? "No models returned. Enter a model ID or refresh." : nil
        } catch {
            researchCatalogErrors[provider] = error.localizedDescription
        }
    }

    func resolveResearchModel() async {
        let provider = researchProvider
        let name = researchModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider == .anthropic, !name.isEmpty,
              researchModels[provider]?.contains(where: { $0.id == name }) != true else { return }
        do {
            // Debounce custom IDs; cancellation prevents requests for every keystroke.
            try await Task.sleep(nanoseconds: 400_000_000)
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
            let option = try HolyArchiveResearchModelOption.anthropic(
                await HolyArchiveResearchAPI().json(provider: provider, path: "models/\(encoded)")
            )
            guard researchProvider == provider, researchModel == name else { return }
            let alias = HolyArchiveResearchModelOption(
                id: name, title: option.title, efforts: option.efforts,
                adaptiveThinking: option.adaptiveThinking, budgetThinking: option.budgetThinking,
                maxTokens: option.maxTokens
            )
            researchModels[provider, default: []].removeAll { $0.id == name }
            researchModels[provider, default: []].append(alias)
            researchCatalogErrors[provider] = nil
        } catch is CancellationError {
            return
        } catch {
            guard researchProvider == provider, researchModel == name, !Task.isCancelled else { return }
            researchCatalogErrors[provider] = error.localizedDescription
        }
    }

    func showOrFocusChat() {
        if !chatIsPresented {
            chatIsPresented = true
            ensureChat()
        }
        researchFocusNonce += 1
    }

    func ensureChat() {
        if let selectedChatID { loadChat(selectedChatID); return }
        newChat()
    }

    func newChat() {
        guard let researchAgent, !isResearching else { return }
        let model = researchModel
        let effort = reasoningEffort
        let provider = researchProvider
        Task {
            do {
                let chat = try await researchAgent.startChat(
                    model: model,
                    reasoningEffort: effort,
                    provider: provider
                )
                selectedChatID = chat.id
                selectedChat = chat
                researchMessages = []
                researchStatus = nil
                researchDraft = ""
                chatHistoryIsPresented = false
                refreshRecentChats()
            } catch {
                fail("Creating a research chat failed", error)
            }
        }
    }

    /// Send displays the message immediately, shows research activity while work runs, places
    /// the answer in the conversation, and names the chat from its first exchange.
    func submitResearch() {
        guard let researchAgent, let chatID = selectedChatID, !isResearching else { return }
        let value = researchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let model = researchModel
        let effort = reasoningEffort
        let provider = researchProvider
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        researchDraft = ""
        hasUnreadResearchAnswer = false
        isResearching = true
        researchStatus = HolyArchiveResearchAgent.thinkingStatus
        let firstTurn = !researchMessages.contains { $0.role == .user }
        researchMessages.append(.pending(
            chatID: chatID, sequence: (researchMessages.last?.sequence ?? -1) + 1, content: value
        ))
        if firstTurn, var chat = selectedChat {
            chat.title = HolyArchiveResearchAgent.chatTitle(value)
            selectedChat = chat
        }
        researchTask = Task {
            let result = await researchAgent.runTurn(
                chatID: chatID, userText: value,
                modelName: model, reasoningEffort: effort, provider: provider,
                onEvent: { [weak self] event in self?.applyResearchEvent(event, chatID: chatID) }
            )
            isResearching = false
            researchStatus = nil
            loadChat(chatID)
            refreshRecentChats()
            hasUnreadResearchAnswer = !isPresented || !chatIsPresented
            if isPresented, chatIsPresented, let id = result.recommendedSessionID {
                selectRecommendedSession(id)
            }
            researchTask = nil
            if firstTurn { await generateResearchTitle(chatID) }
        }
    }

    private func applyResearchEvent(_ event: HolyArchiveResearchTurnEvent, chatID: String) {
        guard selectedChatID == chatID else { return }
        switch event {
        case let .status(text):
            researchStatus = text
        case let .message(message):
            if message.role == .user, let pending = researchMessages.lastIndex(where: \.isPending) {
                researchMessages[pending] = message
            } else if !researchMessages.contains(where: { $0.id == message.id }) {
                researchMessages.append(message)
            }
        }
    }

    private func generateResearchTitle(_ chatID: String) async {
        guard let researchAgent, let title = await researchAgent.generateTitle(chatID: chatID) else { return }
        if selectedChatID == chatID, var chat = selectedChat {
            chat.title = title
            selectedChat = chat
        }
        refreshRecentChats()
    }

    func loadChat(_ id: String) {
        guard let repository, !isResearching else { return }
        do {
            selectedChatID = id
            researchMessages = HolyArchiveResearchCitations.displayMessages(try repository.researchMessages(chatID: id))
            researchStatus = nil
            if let chat = try repository.chat(id: id) {
                selectedChat = chat
                researchModel = chat.model
                reasoningEffort = Self.effort(from: chat.metadataJSON)
                researchProvider = HolyArchiveResearchProvider(rawValue: chat.backend) ?? .infer(chat.model)
            }
            chatHistoryIsPresented = false
        } catch {
            fail("Loading the research chat failed", error)
        }
    }

    func refreshRecentChats() {
        guard let repository else { return }
        do {
            recentChats = try repository.recentChats()
        } catch {
            fail("Loading recent chats failed", error)
        }
    }

    func deleteSelectedChat() {
        guard let repository, let selectedChatID, !isResearching else { return }
        do {
            try repository.deleteChat(id: selectedChatID)
            self.selectedChatID = nil
            selectedChat = nil
            researchMessages = []
            refreshRecentChats()
            newChat()
        } catch {
            fail("Deleting the chat failed", error)
        }
    }

    func copyResearchTranscript() {
        let visible = researchMessages.filter { $0.role == .user || ($0.role == .assistant && $0.toolCallJSON == nil) }
            .map { "\($0.role == .user ? "You" : "Assistant")\n\($0.content)" }
            .joined(separator: "\n\n")
        copy(visible, success: "Ask transcript copied.")
    }

    func openCitation(_ id: String) {
        selectRecommendedSession(id)
        chatIsPresented = false
        chatIsFullscreen = false
    }

    func handleEscape() -> Bool {
        if transcriptFindIsPresented {
            transcriptFindIsPresented = false
            transcriptFindQuery = ""
            recomputeFind()
            return true
        }
        if chatIsFullscreen { chatIsFullscreen = false; return true }
        if chatIsPresented { chatIsPresented = false; return true }
        if annotationMode != nil { cancelAnnotation(); return true }
        if transcriptIsPresented { closeTranscript(); return true }
        if searchResponse != nil || query.holyArchiveNilIfBlank != nil { clearSearch(); return true }
        return false
    }

    func handleKeyEquivalent(_ event: NSEvent, textInputActive: Bool) -> Bool {
        guard event.type == .keyDown else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let characters = event.characters ?? ""
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if event.keyCode == 53, flags.isEmpty {
            if !handleEscape() { dismiss() }
            return true
        }
        if flags == .control {
            switch key {
            case "t" where !chatIsPresented:
                beginAnnotation(.tag)
                return true
            case "n" where chatIsPresented:
                newChat()
                return true
            case "n":
                beginAnnotation(.note)
                return true
            case "r", "h":
                guard chatIsPresented else { break }
                refreshRecentChats()
                chatHistoryIsPresented.toggle()
                return true
            case "y" where chatIsPresented:
                copyResearchTranscript()
                return true
            default: break
            }
        }
        if transcriptFindIsPresented, textInputActive, flags.isEmpty {
            if event.keyCode == 125 { nextFindMatch(); return true }
            if event.keyCode == 126 { nextFindMatch(-1); return true }
        }
        if key == "z", flags.isEmpty, chatIsPresented, !textInputActive {
            chatIsFullscreen.toggle()
            return true
        }
        if textInputActive { return false }
        if event.keyCode == 48 {
            if flags.isEmpty { switchListPane(); return true }
            if flags == .shift { toggleDetailPane(); return true }
        }
        if event.keyCode == 36, flags.isEmpty {
            copyResumeCommand()
            return true
        }
        if characters == "?" || (key == "/" && flags == .shift) {
            showOrFocusChat()
            return true
        }
        if key == "/", flags.isEmpty {
            if transcriptIsPresented { showTranscriptFind() } else {
                searchFocusNonce += 1
            }
            return true
        }
        if key == "n", transcriptFindIsPresented {
            nextFindMatch(flags.contains(.shift) ? -1 : 1)
            return true
        }
        guard flags.isEmpty else { return false }
        if !transcriptIsPresented {
            switch event.keyCode {
            case 125: return moveSelection(by: 1)
            case 126: return moveSelection(by: -1)
            case 115: return moveSelectionToBoundary(last: false)
            case 119: return moveSelectionToBoundary(last: true)
            case 116: return moveSelection(by: -10)
            case 121: return moveSelection(by: 10)
            default: break
            }
            if key == "j" { return moveSelection(by: 1) }
            if key == "k" { return moveSelection(by: -1) }
        }
        switch key {
        case "q": dismiss()
        case "r": resumeSelected()
        case "t": showTranscript()
        case "y", "a":
            guard transcriptIsPresented else { return false }
            copyTranscript()
        case "c" where transcriptIsPresented: copyVisibleTranscriptMessage()
        case "f": cycleProviderFilter()
        case "s": cycleSort()
        case "i": incrementalIndex()
        default: return false
        }
        return true
    }

    private func switchListPane() {
        guard !chatIsPresented else { return }
        if navigationPane == .children || children.isEmpty {
            selectParent(selectedSessionID ?? sessions.first?.id)
        } else {
            selectChild(selectedChildID ?? children.first?.id)
        }
    }

    private func toggleDetailPane() {
        if navigationPane == .detail {
            navigationPane = lastLeftNavigationPane
        } else {
            lastLeftNavigationPane = navigationPane
            navigationPane = .detail
        }
    }

    @discardableResult
    private func moveSelection(by offset: Int) -> Bool {
        guard navigationPane != .detail else { return false }
        let ids = navigationPane == .children ? children.map(\.id) : sessions.map(\.id)
        guard !ids.isEmpty else { return false }
        let selectedID = navigationPane == .children ? selectedChildID : selectedSessionID
        let current = selectedID.flatMap(ids.firstIndex(of:)) ?? 0
        let target = min(max(0, current + offset), ids.count - 1)
        if navigationPane == .children { selectChild(ids[target]) } else { selectParent(ids[target]) }
        return true
    }

    @discardableResult
    private func moveSelectionToBoundary(last: Bool) -> Bool {
        guard navigationPane != .detail else { return false }
        let ids = navigationPane == .children ? children.map(\.id) : sessions.map(\.id)
        guard let id = last ? ids.last : ids.first else { return false }
        if navigationPane == .children { selectChild(id) } else { selectParent(id) }
        return true
    }

    private func selectRecommendedSession(_ id: String) {
        guard let repository else { return }
        do {
            guard let session = try repository.session(id: id) else { return }
            let parentID = session.parentID ?? session.id
            guard let parent = session.isChild ? try repository.session(id: parentID) : session else { return }
            searchResponse = nil
            query = ""
            if let existing = sessions.firstIndex(where: { $0.id == parent.id }) {
                sessions[existing] = parent
            } else {
                sessions.insert(parent, at: 0)
                if sessions.count > Self.maximumDisplayedSessions { sessions.removeLast() }
            }
            selectedSessionID = parentID
            selectParent(parentID)
            if session.isChild { selectedChildID = session.id; reloadAnnotations() }
            statusMessage = "Selected \(session.shortID)."
        } catch {
            fail("Opening the cited session failed", error)
        }
    }

    private func copy(_ value: String, success: String) {
        let pasteboard = copyPasteboard
        pasteboard.clearContents()
        let wrote = pasteboard.writeObjects([value as NSString])
        if wrote, pasteboard.string(forType: .string) == value {
            statusMessage = success
        } else {
            errorMessage = "Failed to copy to the macOS pasteboard."
        }
    }

    private func fail(_ prefix: String, _ error: Error) {
        errorMessage = "\(prefix): \(error.localizedDescription)"
        Self.logger.error("\(prefix, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    private static func sorted(
        _ results: [HolyArchiveSearchResult],
        by sort: HolyArchiveSort
    ) -> [HolyArchiveSearchResult] {
        switch sort {
        case .relevance: results.sorted { $0.score > $1.score }
        case .newest: results.sorted { $0.session.activityAt > $1.session.activityAt }
        case .oldest: results.sorted { $0.session.activityAt < $1.session.activityAt }
        }
    }

    private static func boundedTranscript(_ messages: [HolyArchiveMessage]) -> String {
        let full = messages
            .filter { ($0.role == .user || $0.role == .assistant) && !$0.content.isEmpty }
            .map { "[\($0.role == .user ? "USER" : "ASSISTANT")]: \($0.content)" }
            .joined(separator: "\n\n")
        guard full.count > 80_000 else { return full }
        return String(full.prefix(40_000))
            + "\n\n[... transcript truncated ...]\n\n"
            + String(full.suffix(40_000))
    }

    private static func normalizedTitle(_ value: String) -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        return String(normalized.prefix(80))
    }

    private static func effort(from json: String) -> String {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "xhigh" }
        return object["reasoning_effort"] as? String ?? "xhigh"
    }
}

extension HolyArchiveResearchMessage {
    /// The row shown the instant a message is sent, before the turn's own row
    /// replaces it. A negative id never comes from the database.
    static let pendingID: Int64 = -1

    static func pending(chatID: String, sequence: Int, content: String) -> Self {
        .init(
            id: pendingID, chatID: chatID, sequence: sequence, role: .user, content: content,
            toolCallJSON: nil, toolOutputJSON: nil, citedSessionIDs: [], createdAt: .now
        )
    }

    var isPending: Bool { id == Self.pendingID }
}
