import Foundation

struct HolyRemoteHostRecord: Codable, Equatable, Identifiable {
    let id: UUID
    var label: String
    var sshDestination: String
    var tmuxSocketName: String?
    var createdAt: Date
    var updatedAt: Date
    var lastDiscoveredAt: Date?

    init(
        id: UUID = UUID(),
        label: String = "Machine",
        sshDestination: String = "",
        tmuxSocketName: String? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        lastDiscoveredAt: Date? = nil
    ) {
        self.id = id
        self.label = label
        self.sshDestination = sshDestination
        self.tmuxSocketName = tmuxSocketName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastDiscoveredAt = lastDiscoveredAt
    }

    var displayTitle: String {
        label.holyTrimmed.nilIfEmpty
            ?? sshDestination.holyTrimmed.nilIfEmpty
            ?? "Remote Host"
    }

    var subtitle: String {
        sshDestination.holyTrimmed.nilIfEmpty ?? "No SSH destination"
    }

    var tmuxSummary: String {
        let socketName = tmuxSocketName?.holyTrimmed.nilIfEmpty
        return socketName.map { "tmux -L \($0)" } ?? "Automatic: default tmux + holy"
    }

    func normalized() -> HolyRemoteHostRecord {
        let normalizedDestination = sshDestination.holyTrimmed.nilIfEmpty ?? ""
        let normalizedLabel = label.holyTrimmed.nilIfEmpty
            ?? normalizedDestination.nilIfEmpty
            ?? "Machine"

        return .init(
            id: id,
            label: normalizedLabel,
            sshDestination: normalizedDestination,
            tmuxSocketName: tmuxSocketName?.holyTrimmed.nilIfEmpty,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastDiscoveredAt: lastDiscoveredAt
        )
    }
}

/// Inventory progress is independent of runtime classification. Every known
/// session already has a row, including while its details are still loading.
struct HolyHostsDiscoveryProgress: Equatable {
    var inspectedSocketCount = 0
    let socketCount: Int
    var coreInventoryOnly = false
    var lastSuccessAt: Date?
    var isStale = false
    var linkStatus: String?
    var failure: String?
    var journalIssue: String?
    var scopeIssues: [String: String] = [:]
    var observedSocketNames: Set<String> = []
    /// Sessions the census listed on the servers it reached, and how many of
    /// them this refresh has inspected. Progress alone: the rows are already
    /// on screen, so counting never has to move one.
    var detailCount = 0
    var inspectedDetailCount = 0

    /// Only a successful census may replace rows for its own namespace.
    /// Refresh start, a failed sibling, and an all-failed refresh retain rows.
    ///
    /// A census row that is still waiting for its inspection keeps the details
    /// the list already shows for that same session, so a refresh adds facts
    /// and never takes them back for a moment.
    func merging(_ observed: [HolyDiscoveredTmuxSession], retaining previous: [HolyDiscoveredTmuxSession]) -> [HolyDiscoveredTmuxSession] {
        let observedIDs = Set(observed.map(\.id))
        let retained = previous.filter {
            !observedSocketNames.contains($0.tmuxSocketName ?? "default") && !observedIDs.contains($0.id)
        }
        let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = observed.map { row in
            previousByID[row.id].map(row.inheritingKnownDetails(from:)) ?? row
        }
        // Ordered by identity, which costs nothing to compare. Where a row
        // stands on screen belongs to the list, and a title sort on every
        // publication was the measured main-thread cost.
        return (retained + current).holySorted(by: \.id, <)
    }

    var inventoryComplete: Bool { inspectedSocketCount == socketCount }

    func summary(sessionCount: Int, isBusy: Bool, error: String?) -> String {
        inventorySummary(sessionCount: sessionCount, isBusy: isBusy, error: error)
            + (journalIssue.map { " " + $0 } ?? "")
            + (scopeIssues.isEmpty ? "" : " Unavailable tmux servers: " + HolyHostLinkHostsAdapter.describe(scopeIssues) + ".")
    }

    private func inventorySummary(sessionCount: Int, isBusy: Bool, error: String?) -> String {
        if coreInventoryOnly {
            let age = lastSuccessAt.map { " Last observation: \($0.formatted(date: .omitted, time: .standard))." } ?? ""
            if let reason = failure ?? error {
                return "Showing \(sessionCount) retained sessions. Inventory incomplete: \(reason).\(age)"
            }
            if isStale { return "Showing \(sessionCount) retained sessions. \(linkStatus ?? "Inventory is stale.")\(age)" }
            return "\(sessionCount) tmux sessions. Session list is current.\(age)"
        }
        let count = "Showing \(sessionCount) of \(sessionCount) discovered so far."
        if let error {
            return "\(count) Discovery incomplete. \(error)"
        }
        if isBusy {
            let phase = inventoryComplete
                ? "Reading session details."
                : "Inventory incomplete: checked \(inspectedSocketCount) of \(socketCount) tmux servers."
            return "\(count) \(phase)"
        }
        return sessionCount == 1 ? "1 tmux session discovered" : "\(sessionCount) tmux sessions discovered"
    }
}

/// The badge and the rendered groups consume exactly the same row set.
struct HolyHostsSessionList {
    struct Group: Identifiable {
        let runtime: HolySessionRuntime?
        let sessions: [HolyDiscoveredTmuxSession]

        var id: String { runtime?.rawValue ?? "unclassified" }
    }

    let groups: [Group]
    var sessions: [HolyDiscoveredTmuxSession] { groups.flatMap(\.sessions) }
    var count: Int { groups.reduce(0) { $0 + $1.sessions.count } }

    init(_ sessions: [HolyDiscoveredTmuxSession]) {
        let grouped = Dictionary(grouping: sessions, by: \.runtime)
        let order: [HolySessionRuntime?] = [.claude, .codex, .opencode, .shell, nil]
        groups = order.compactMap { runtime in
            guard let rows = grouped[runtime], !rows.isEmpty else { return nil }
            return Group(runtime: runtime, sessions: rows.holySorted(by: { ($0.hostsDisplayTitle, $0.id) }, { lhs, rhs in
                let comparison = lhs.0.localizedCaseInsensitiveCompare(rhs.0)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return lhs.1 < rhs.1
            }))
        }
    }
}

extension Array where Element == HolyDiscoveredTmuxSession {
    /// Sorts on a key derived once per row. A display title runs several
    /// regular expressions and a path parse, so recomputing it inside the
    /// comparator multiplies that work by every comparison the sort makes.
    func holySorted<Key>(
        by key: (HolyDiscoveredTmuxSession) -> Key,
        _ areInIncreasingOrder: (Key, Key) -> Bool
    ) -> [HolyDiscoveredTmuxSession] {
        map { (key: key($0), row: $0) }
            .sorted { areInIncreasingOrder($0.key, $1.key) }
            .map(\.row)
    }
}

struct HolyDiscoveredTmuxSession: Equatable, Identifiable {
    let hostID: UUID
    let hostLabel: String
    let hostDestination: String
    let tmuxSocketName: String?
    let sessionName: String
    let title: String?
    let runtimeRawValue: String?
    let objective: String?
    let workingDirectory: String?
    let bootstrapCommand: String?
    let taskTitle: String?
    let taskSource: String?
    let gitSummary: HolyRemoteGitSummary?
    var synchronizedMetadata: HolyTmuxSessionMetadataSnapshot = .empty
    /// Read from tmux user options before any title/runtime/path inference.
    var hasHolySessionOptions: Bool = false
    let attachedClientCount: Int
    let windowCount: Int
    let discoveredAt: Date
    var liveIdentity: HolyHostLinkSessionIdentity?
    var isMetadataComplete = true
    /// Set on a census row that carries the details an earlier inspection of
    /// the same session found. Never drawn: it only says where the details
    /// came from, so a row nobody ever inspected has nothing to hand on.
    var remembersInspection = false
    /// The directory Holy stamped on the session when it created it
    /// (`@holy_working_directory`), on a report that carries it apart from
    /// the live pane path. `workingDirectory` is where the session is now.
    /// A pane that moved keeps both facts: the stamp is evidence of which
    /// session Holy made, the live path is where its board, its git state
    /// and its name are. Read as one field, a shell created at the umbrella
    /// and moved into a project reported the umbrella, and its board link
    /// stopped there (mn-8993cd). Never drawn.
    var launchWorkingDirectory: String?

    var id: String {
        if let identity = liveIdentity {
            return [hostID.uuidString, identity.socket, identity.serverEpoch, identity.sessionID, identity.created].joined(separator: ":")
        }
        return [
            hostID.uuidString,
            tmuxSocketName?.holyTrimmed.nilIfEmpty ?? "default",
            sessionName,
        ]
        .joined(separator: ":")
    }

    var runtime: HolySessionRuntime? {
        runtimeRawValue.flatMap(HolySessionRuntime.init(rawValue:))
    }

    var connectionRuntime: HolySessionRuntime {
        runtime ?? .shell
    }

    var hostsDisplayTitle: String { runtime == nil ? sessionName : displayTitle }

    /// The same row as seen at another moment. An observation time is not a
    /// display fact: two refreshes that found nothing new must compare equal.
    func observed(at date: Date) -> HolyDiscoveredTmuxSession {
        var copy = HolyDiscoveredTmuxSession(
            hostID: hostID, hostLabel: hostLabel, hostDestination: hostDestination,
            tmuxSocketName: tmuxSocketName, sessionName: sessionName, title: title,
            runtimeRawValue: runtimeRawValue, objective: objective, workingDirectory: workingDirectory,
            bootstrapCommand: bootstrapCommand, taskTitle: taskTitle, taskSource: taskSource,
            gitSummary: gitSummary, attachedClientCount: attachedClientCount, windowCount: windowCount,
            discoveredAt: date
        )
        copy.synchronizedMetadata = synchronizedMetadata
        copy.hasHolySessionOptions = hasHolySessionOptions
        copy.liveIdentity = liveIdentity
        copy.isMetadataComplete = isMetadataComplete
        copy.remembersInspection = remembersInspection
        copy.launchWorkingDirectory = launchWorkingDirectory
        return copy
    }

    /// True when a list would draw both rows identically. Neither the moment
    /// of observation, nor whether an inspection is still pending, nor where
    /// the details came from, nor the creation directory is drawn.
    func hasSameDisplay(as other: HolyDiscoveredTmuxSession) -> Bool {
        var comparable = observed(at: other.discoveredAt)
        comparable.isMetadataComplete = other.isMetadataComplete
        comparable.remembersInspection = other.remembersInspection
        comparable.launchWorkingDirectory = other.launchWorkingDirectory
        return comparable == other
    }

    /// A census row knows who is there; an inspection knows what it is. While
    /// this refresh's inspection is still pending, the row keeps what the last
    /// inspection of the same session found, with the census's own facts on
    /// top. The result stays marked incomplete: it is remembered, not observed.
    ///
    /// A remote row is held to its exact incarnation. Local tmux discovery
    /// reports no incarnation, so a local row inherits only while nothing the
    /// census itself reads contradicts the remembered details: the registers
    /// Holy writes once at creation must all still agree.
    func inheritingKnownDetails(from previous: HolyDiscoveredTmuxSession) -> HolyDiscoveredTmuxSession {
        guard !isMetadataComplete, id == previous.id, hostID == previous.hostID,
              liveIdentity == previous.liveIdentity,
              sessionName == previous.sessionName,
              hasSameCreationRegisters(as: previous) else {
            return self
        }
        // Only an inspection has details to keep. A row that was only ever a
        // census row would hand on older census facts in place of these.
        guard previous.isMetadataComplete || previous.remembersInspection else { return self }
        // An inspection never replaces a runtime Holy recorded, other than
        // refining a bare shell. A different recorded runtime is a different
        // session behind the same name.
        if let recordedRuntime = runtimeRawValue, recordedRuntime != HolySessionRuntime.shell.rawValue,
           recordedRuntime != previous.runtimeRawValue {
            return self
        }

        var merged = HolyDiscoveredTmuxSession(
            hostID: hostID, hostLabel: hostLabel, hostDestination: hostDestination,
            tmuxSocketName: tmuxSocketName, sessionName: sessionName, title: previous.title,
            runtimeRawValue: previous.runtimeRawValue, objective: previous.objective,
            workingDirectory: previous.workingDirectory, bootstrapCommand: previous.bootstrapCommand,
            taskTitle: previous.taskTitle, taskSource: previous.taskSource,
            gitSummary: previous.gitSummary, attachedClientCount: attachedClientCount,
            windowCount: windowCount, discoveredAt: discoveredAt
        )
        // A remote census reads the synchronized registers itself; a local
        // census does not, so only the inspection knows them.
        merged.synchronizedMetadata = synchronizedMetadata == .empty
            ? previous.synchronizedMetadata : synchronizedMetadata
        // The inspector and the census decide this differently. The row keeps
        // the inspector's answer, the one it already shows.
        merged.hasHolySessionOptions = previous.hasHolySessionOptions
        merged.liveIdentity = liveIdentity
        merged.isMetadataComplete = false
        merged.remembersInspection = true
        // The census reads the creation register itself; an inspection
        // prints only where the pane is.
        merged.launchWorkingDirectory = launchWorkingDirectory ?? previous.launchWorkingDirectory
        return merged
    }

    /// The registers Holy writes once, when it creates a session: the only
    /// evidence a name-addressed row carries of which session is behind its
    /// name. A census reads each raw option and the inspector prints it on one
    /// line, so two reports of one session may differ in line breaks and
    /// surrounding space and in nothing else. They are compared without them.
    struct CreationRegisters: Equatable, Sendable {
        let objective: String?
        let command: String?
        let taskTitle: String?
        let taskSource: String?

        init(_ session: HolyDiscoveredTmuxSession) {
            objective = Self.comparable(session.objective)
            command = Self.comparable(session.bootstrapCommand)
            taskTitle = Self.comparable(session.taskTitle)
            taskSource = Self.comparable(session.taskSource)
        }

        private static let lineBreaks = CharacterSet(charactersIn: "\n\r\u{1F}")

        private static func comparable(_ value: String?) -> String? {
            value?.components(separatedBy: lineBreaks).joined(separator: " ").holyTrimmed.nilIfEmpty
        }
    }

    func hasSameCreationRegisters(as other: HolyDiscoveredTmuxSession) -> Bool {
        // Nearly always identical as written. Only a difference is normalized.
        if objective == other.objective, bootstrapCommand == other.bootstrapCommand,
           taskTitle == other.taskTitle, taskSource == other.taskSource {
            return true
        }
        return CreationRegisters(self) == CreationRegisters(other)
    }

    var unclassifiedHostsDetail: String? {
        guard runtime == nil else { return nil }
        return workingDirectory?.holyTrimmed.nilIfEmpty ?? "Working directory unavailable"
    }

    var isHolyManaged: Bool {
        [
            title,
            runtimeRawValue,
            objective,
            workingDirectory,
            bootstrapCommand,
            taskTitle,
            taskSource,
        ]
        .contains { ($0?.holyTrimmed.nilIfEmpty) != nil }
    }

    /// Inferred presentation metadata is not proof of Holy ancestry.
    var hasHolyProvenance: Bool {
        sessionName.hasPrefix("holy-") || hasHolySessionOptions
    }

    var shouldHideFromDiscovery: Bool {
        if isGeneratedHolyShellSessionName && !hasMeaningfulDiscoveryIdentity {
            return true
        }

        if isSymbolOnlyShellSession {
            return true
        }

        return isHolyManagedShellSession && isGenericWorkspaceSession && !hasMeaningfulDiscoveryIdentity
    }

    private var isGeneratedHolyShellSessionName: Bool {
        Self.isGeneratedHolyShellSessionName(sessionName)
    }

    /// A generated placeholder name for a bare Holy shell (e.g. "holy-shell-1a2b").
    /// Single source of truth shared with converge's roster snapshot so both the
    /// discovery filter and the roster hide the same sessions.
    static func isGeneratedHolyShellSessionName(_ sessionName: String) -> Bool {
        let normalized = sessionName.holyTrimmed.lowercased()
        return normalized.hasPrefix("holy-shell-") && normalized.contains("-shell-")
    }

    /// Shared branch checks reused verbatim by both the discovery filter (the
    /// instance vars below) and converge's roster snapshot, so the two sides can
    /// never drift on what counts as a hidden shell.

    static func isSymbolOnlyShellSession(
        runtime: HolySessionRuntime,
        title: String?,
        sessionName: String
    ) -> Bool {
        guard runtime == .shell else { return false }

        let candidate = title?.holyTrimmed.nilIfEmpty ?? sessionName
        let trimmed = candidate.holyTrimmed
        guard !trimmed.isEmpty, trimmed.count <= 2 else { return false }

        return !trimmed.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    static func isGenericWorkspaceSession(
        sessionName: String,
        title: String?,
        workingDirectory: String?
    ) -> Bool {
        if isGenericWorkspaceName(sessionName) {
            return true
        }

        if let title = title?.holyTrimmed.nilIfEmpty,
           isGenericWorkspaceName(title) {
            return true
        }

        if let workingDirectory = workingDirectory?.holyTrimmed.nilIfEmpty,
           isGenericWorkspaceName(URL(fileURLWithPath: workingDirectory).lastPathComponent) {
            return true
        }

        return false
    }

    /// Converge mirror of `shouldHideFromDiscovery`, evaluated from a LIVE
    /// session's derivable inputs (tmux session name, live title, working
    /// directory, runtime). Discovery deliberately hides some of Holy's own
    /// managed shells, so their absence from a sweep does NOT mean they are
    /// gone; converge must never archive a session discovery could have hidden.
    ///
    /// Errs toward protection. The discovery-only signals that make an identity
    /// "meaningful" (git summary, task metadata, bootstrap command, and the
    /// discovery-time pane title) are not reliably reconstructable from a live
    /// roster entry, so the `!hasMeaningfulDiscoveryIdentity` guard in branches
    /// 1 and 3 is treated as always-possible, and every roster session is
    /// Holy-managed so `isHolyManagedShellSession` reduces to a shell check.
    /// Over-protecting leaves one stale roster row a user archives by hand;
    /// under-protecting would let converge destroy a live pane.
    static func rosterEntryCouldBeHiddenFromDiscovery(
        sessionName: String,
        title: String?,
        workingDirectory: String?,
        runtime: HolySessionRuntime
    ) -> Bool {
        // Branch 1: generated bare-shell name ("holy-shell-...").
        if isGeneratedHolyShellSessionName(sessionName) {
            return true
        }

        // Branch 2: symbol-only shell title (e.g. an agent status glyph).
        if isSymbolOnlyShellSession(runtime: runtime, title: title, sessionName: sessionName) {
            return true
        }

        // Branch 3: Holy-managed shell whose only identity is a generic
        // workspace name/title/directory.
        return runtime == .shell
            && isGenericWorkspaceSession(
                sessionName: sessionName,
                title: title,
                workingDirectory: workingDirectory
            )
    }

    private var isHolyManagedShellSession: Bool {
        isHolyManaged && connectionRuntime == .shell
    }

    private var isSymbolOnlyShellSession: Bool {
        Self.isSymbolOnlyShellSession(
            runtime: connectionRuntime,
            title: title,
            sessionName: sessionName
        )
    }

    private var isGenericWorkspaceSession: Bool {
        Self.isGenericWorkspaceSession(
            sessionName: sessionName,
            title: title,
            workingDirectory: workingDirectory
        )
    }

    private var hasMeaningfulDiscoveryIdentity: Bool {
        if usableExplicitTitle != nil {
            return true
        }

        if (objective?.holyTrimmed.nilIfEmpty) != nil
            || (bootstrapCommand?.holyTrimmed.nilIfEmpty) != nil
            || (taskTitle?.holyTrimmed.nilIfEmpty) != nil
            || (taskSource?.holyTrimmed.nilIfEmpty) != nil {
            return true
        }

        if gitSummary != nil || projectTitleForDefaultSession != nil {
            return true
        }

        return false
    }

    var displayTitle: String {
        if let projectTitle = projectTitleForDefaultSession {
            return projectTitle
        }

        if let title = usableExplicitTitle {
            return title
        }

        if let gitSummary {
            return Self.displayName(fromPathComponent: gitSummary.repositoryName) ?? gitSummary.repositoryName
        }

        if isLocalHost {
            return sessionName
        }

        return "\(hostLabel)/\(sessionName)"
    }

    private var normalizedTitle: String? {
        title?.holyTrimmed.nilIfEmpty
    }

    private var usableExplicitTitle: String? {
        guard let title = normalizedTitle,
              !Self.isGeneratedDefaultTitle(title),
              !Self.isInternalHolyTmuxTitle(title),
              !Self.isLocalMachineTitle(title),
              !Self.isGenericWorkspaceName(title),
              !Self.isLiveAgentStatusTitle(title) else {
            return nil
        }

        return Self.displayName(fromPathComponent: title) ?? title
    }

    private var projectTitleForDefaultSession: String? {
        guard usableExplicitTitle == nil else {
            return nil
        }

        if let gitSummary {
            return Self.displayName(fromPathComponent: gitSummary.repositoryName) ?? gitSummary.repositoryName
        }

        guard let workingDirectory = workingDirectory?.holyTrimmed.nilIfEmpty else {
            return nil
        }

        let directoryName = URL(fileURLWithPath: workingDirectory)
            .standardizedFileURL
            .lastPathComponent
            .holyTrimmed
        guard let directoryName = directoryName.nilIfEmpty,
              !Self.isGenericWorkspaceName(directoryName) else {
            return nil
        }

        return Self.displayName(fromPathComponent: directoryName) ?? directoryName
    }

    private static func isGeneratedDefaultTitle(_ title: String) -> Bool {
        let normalized = title.holyTrimmed
        guard !normalized.isEmpty else { return true }

        if normalized.range(
            of: #"^Shell\s+\d+$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return true
        }

        return ["Shell", "Claude", "Codex", "OpenCode"].contains { defaultTitle in
            normalized.caseInsensitiveCompare(defaultTitle) == .orderedSame
        }
    }

    private static func isInternalHolyTmuxTitle(_ title: String) -> Bool {
        let isInternalComponent: (String) -> Bool = { component in
            component.range(
                of: #"^holy-[a-z0-9-]+-[0-9A-Fa-f]{8}$"#,
                options: .regularExpression
            ) != nil
        }

        if isInternalComponent(title) {
            return true
        }

        return title
            .components(separatedBy: CharacterSet(charactersIn: "/: "))
            .contains(where: isInternalComponent)
    }

    private static func isLocalMachineTitle(_ title: String) -> Bool {
        let key = normalizedComparisonKey(title)
        guard !key.isEmpty else { return true }

        let genericKeys: Set<String> = [
            "local",
            "local mac",
            "mac",
            "machine",
            "this mac",
            "localhost",
        ]
        if genericKeys.contains(key) || key.hasSuffix(" local") {
            return true
        }

        return localMachineTitleKeys.contains(key)
    }

    private static func isGenericWorkspaceName(_ name: String) -> Bool {
        switch normalizedComparisonKey(name) {
        case "custom coding", "projects", "repos", "repositories", "workspace", "workspaces":
            return true
        default:
            return false
        }
    }

    private static func isLiveAgentStatusTitle(_ title: String) -> Bool {
        guard let first = title.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return false
        }

        return "✱✳✻✽✢⏺●○◐◓◑◒•·⠂⠄⠆⠇⠋⠐⠴⠼⠿".contains(first)
    }

    /// The names this Mac answers to, normalized once per launch. Asking for
    /// them is not free: `Host.current().localizedName` is a System
    /// Configuration round trip and `ProcessInfo.environment` copies the whole
    /// environment. A sample of the installed app (2026-11-06) caught both
    /// inside a sort comparator, 41 of 69 main-thread samples deep in a title
    /// comparison. `HolyLocalMachineIdentity` reads the same names once, too.
    private static let localMachineTitleKeys: Set<String> = {
        let processInfo = ProcessInfo.processInfo
        return Set([
            Host.current().localizedName,
            processInfo.hostName,
            processInfo.environment["HOSTNAME"],
        ].compactMap { $0?.holyTrimmed.nilIfEmpty }.map(normalizedComparisonKey))
    }()

    private static func normalizedComparisonKey(_ value: String) -> String {
        let scalars = value
            .lowercased()
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }

        return String(scalars)
            .split(separator: " ")
            .joined(separator: " ")
    }

    private static func displayName(fromPathComponent component: String) -> String? {
        let normalized = component
            .holyTrimmed
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let words = normalized
            .split(separator: " ")
            .map(String.init)
        guard !words.isEmpty else { return nil }

        return words.map { word in
            if word.contains(".") || word == word.uppercased() {
                return word
            }

            return word.prefix(1).uppercased() + String(word.dropFirst())
        }
        .joined(separator: " ")
    }

    var subtitle: String {
        if let objective = objective?.holyTrimmed.nilIfEmpty {
            return objective
        }

        if let runtime {
            return runtime.displayName
        }

        return sessionName
    }

    var statusSummary: String {
        let attachmentSummary = attachedClientCount == 1
            ? "1 client"
            : "\(attachedClientCount) clients"
        let windowSummary = windowCount == 1
            ? "1 window"
            : "\(windowCount) windows"
        var segments = [attachmentSummary, windowSummary]

        if let gitSummary {
            segments.append(gitSummary.changeSummaryText)
        }

        if isHolyManaged {
            segments.append("Holy metadata")
        }

        return segments.joined(separator: " · ")
    }

    var connectionRosterSummary: String {
        let attachmentSummary = attachedClientCount == 1
            ? "1 client"
            : "\(attachedClientCount) clients"
        let windowSummary = windowCount == 1
            ? "1 window"
            : "\(windowCount) windows"
        var segments = [attachmentSummary, windowSummary]

        if let gitSummary {
            segments.append(gitSummary.changeSummaryText)
        }

        return segments.joined(separator: " · ")
    }

    var tmuxServerSummary: String {
        if let tmuxSocketName = tmuxSocketName?.holyTrimmed.nilIfEmpty {
            return "tmux -L \(tmuxSocketName)"
        }

        return "Default tmux server"
    }

    private var isLocalHost: Bool {
        let normalizedDestination = hostDestination.holyTrimmed.lowercased()
        return normalizedDestination == "localhost"
            || normalizedDestination == "127.0.0.1"
            || normalizedDestination == "::1"
    }
}

struct HolyRemoteGitSummary: Equatable {
    let repositoryRoot: String
    let branch: String
    let isDetachedHead: Bool
    let aheadCount: Int
    let behindCount: Int
    let stagedCount: Int
    let unstagedCount: Int
    let untrackedCount: Int
    let conflictedCount: Int

    var repositoryName: String {
        URL(fileURLWithPath: repositoryRoot).lastPathComponent
    }

    var branchDisplayName: String {
        if isDetachedHead {
            return "Detached HEAD"
        }

        return branch.holyTrimmed.nilIfEmpty ?? "Unknown Branch"
    }

    var changeCount: Int {
        stagedCount + unstagedCount + untrackedCount + conflictedCount
    }

    var changeSummaryText: String {
        if conflictedCount > 0 {
            return conflictedCount == 1 ? "1 conflict" : "\(conflictedCount) conflicts"
        }

        if changeCount == 0 {
            return "Clean"
        }

        return changeCount == 1 ? "1 change" : "\(changeCount) changes"
    }

    var syncStatusText: String {
        switch (aheadCount, behindCount) {
        case (0, 0):
            return "Current"
        case let (ahead, 0):
            return "Ahead \(ahead)"
        case let (0, behind):
            return "Behind \(behind)"
        case let (ahead, behind):
            return "Ahead \(ahead), Behind \(behind)"
        }
    }
}

private extension String {
    var holyTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

extension HolyConvergePlanner {
    static func canAdoptDiscovered(
        _ session: HolyDiscoveredTmuxSession,
        knownLaunchSpecs: [HolySessionLaunchSpec]
    ) -> Bool {
        session.hasHolyProvenance && !knownLaunchSpecs.contains {
            HolyTmuxIdentityResolver.couldRefer(launchSpec: $0, to: session)
        }
    }
}
