import Foundation
import Testing
@testable import Ghostty

private actor HostsDiscoverySnapshots {
    struct Entry {
        let sessions: [HolyDiscoveredTmuxSession]
        let progress: HolyHostsDiscoveryProgress
    }
    private(set) var entries: [Entry] = []

    func append(_ sessions: [HolyDiscoveredTmuxSession], _ progress: HolyHostsDiscoveryProgress) {
        entries.append(.init(sessions: sessions, progress: progress))
    }
}

private actor HostsDiscoveryInspections {
    private(set) var names: [String] = []
    func record(_ name: String) { names.append(name) }
}

struct HolyHostsDiscoveryTests {
    @Test func localCensusServerPIDSurvivesRichInspectionAndObservationCopy() async throws {
        let census = row("worker") + "\u{1F}12345"
        // Field 11 in rich discovery is a git path, never a server PID.
        let detail = row("worker") + "\u{1F}" + Array(repeating: "0", count: 14).joined(separator: "\u{1F}")
        let sessions = try await HolyRemoteTmuxDiscoveryService.localDiscoveryForTesting(
            host: .init(sshDestination: "localhost", tmuxSocketName: "holy-test-census")
        ) { _, name in .output(name == nil ? census : detail) }
        let session = try #require(sessions.first)
        #expect(session.serverPID == 12345)
        #expect(session.observed(at: .now).serverPID == 12345)
        let script = await HolyRemoteTmuxDiscoveryService.identityDiscoveryScriptForTesting(socketName: "holy-test-census")
        #expect(script.contains("${sep}#{pid}"))
        #expect(!script.contains("display-message"), "The census must not add a second tmux subprocess")
    }

    @Test func availableSourcesSkipUnusedDefaultAndPublishCompletion() async throws {
        let snapshots = HostsDiscoverySnapshots()
        let fixtures: [String: Reply] = ["holy": .output(row("same")), "research": .output(row("same"))]
        let result = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(sshDestination: "localhost"), inventory: fixtures, details: fixtures,
            sources: .init(scopes: ["holy", "research"], issues: [:]),
            onProgress: { await snapshots.append($0, $1) })
        #expect(result.count == 2)
        #expect(Set(result.map(\.id)).count == 2)
        #expect(Set(result.compactMap(\.tmuxSocketName)) == ["holy", "research"])
        let final = try #require(await snapshots.entries.last?.progress)
        #expect(final.isFinished && final.checkedSocketCount == 2)
        #expect(final.scopeIssues.isEmpty)
    }

    @Test func noAvailableSourcesIsACompletedEmptyPresentation() async throws {
        let snapshots = HostsDiscoverySnapshots()
        let result = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(sshDestination: "localhost"), inventory: [:], details: [:],
            sources: .init(scopes: [], issues: [:]), onProgress: { await snapshots.append($0, $1) })
        #expect(result.isEmpty)
        #expect(await snapshots.entries.last?.progress.isFinished == true)
    }

    @Test @MainActor func mannaWorktreeSuppliesRepositoryTitleNoteAndObjective() throws {
        let configuration = try TemporaryConfig("shell-integration = none\nwindow-vsync = false\n")
        let ghostty = Ghostty.App(configPath: configuration.temporaryFile.path)
        let supervisor = HolySessionSupervisor(ghostty: ghostty, seedDefaultSession: false, saveWorkspace: { _, _, _, _ in })
        let store = HolyWorkspaceStore(sessionSupervisor: supervisor)
        for title in ["", "manna-mn-a1b2c3", "manna-worker-mn-a1b2c3-12345678", "My title"] {
            var spec = HolySessionLaunchSpec.localTmuxClientShell(title: title, workingDirectory: "/repo/project/.dev/worktrees/manna-mn-a1b2c3")
            spec = store.discoveredTmuxLaunchSpec(spec, synchronizedMetadata: .init())
            #expect(spec.title == (title == "My title" ? title : "Project"))
            #expect(spec.note == "mn-a1b2c3")
            #expect(spec.objective == "Claim and build mn-a1b2c3")
        }
        let original = HolySessionLaunchSpec.localTmuxClientShell(title: "manna-mn-a1b2c3", workingDirectory: "/repo/project/.dev/worktrees/manna-mn-a1b2c3")
        let edited = store.discoveredTmuxLaunchSpec(original, synchronizedMetadata: .init(
            note: .init(value: nil, updatedAtMilliseconds: 100, isPresent: true),
            title: .init(value: "My worker", updatedAtMilliseconds: 100, isPresent: true)))
        #expect(edited.title == "My worker" && edited.titleUpdatedAtMilliseconds == 100)
        #expect(edited.note == nil && edited.noteUpdatedAtMilliseconds == 100)
    }

    typealias Reply = HolyRemoteTmuxDiscoveryService.HostsTestReply

    private func row(_ name: String, runtime: String = "", cwd: String = "/Users/operator/Custom-Coding") -> String {
        [name, "0", "1", "", runtime, "", cwd, "", "", ""].joined(separator: "\u{1F}")
    }

    private var studioInventory: String {
        let workers = (1...6).map {
            row("holy-worker-vsi-\($0)", cwd: "/Users/operator/Custom-Coding/acme-supply-intelligence")
        }
        let placeholders = (1...5).map { row("holy-shell-\($0)") }
        let adopted = [row("adopted-research", runtime: "future-runtime")]
        let agents = (1...31).map { index in
            let runtime = index == 31 ? "shell" : (index.isMultiple(of: 2) ? "codex" : "claude")
            return row("holy-worker-agent-\(index)", runtime: runtime)
        }
        return (workers + placeholders + adopted + agents).joined(separator: "\n")
    }

    @MainActor @Test func workspaceRefreshPublishesHealthyScopesAndRetainsUnavailableRowsAcrossRefreshes() async throws {
        let configuration = try TemporaryConfig("shell-integration = none\nwindow-vsync = false\n")
        let ghostty = Ghostty.App(configPath: configuration.temporaryFile.path)
        let supervisor = HolySessionSupervisor(ghostty: ghostty, seedDefaultSession: false, saveWorkspace: { _, _, _, _ in })
        let replies = LocalRefreshReplies()
        let store = HolyWorkspaceStore(sessionSupervisor: supervisor, localDiscovery: { host, progress in
            try await replies.discover(host: host, progress: progress)
        })
        for expected in [["old-default", "old-holy"], ["new-holy", "old-default"], ["new-holy", "old-default"]] {
            store.refreshLocalTmuxSessions()
            for _ in 0..<500 where store.localTmuxDiscoveryBusy { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!store.localTmuxDiscoveryBusy)
            #expect(Set(store.discoveredLocalTmuxSessions.map(\.sessionName)) == Set(expected))
        }
        #expect(store.localTmuxDiscoveryError != nil)
        #expect(store.localHostsDiscoveryProgress?.observedSocketNames.isEmpty == true)
    }

    @Test func onlySessionNamingOrRawHolyOptionsProvesAutomaticAdoptionEligibility() async throws {
        let ordinary = row("ordinary", runtime: "codex", cwd: "/work/inferred")
        let named = row("holy-worker", runtime: "codex")
        let marked = (row("custom-name").components(separatedBy: "\u{1F}")
            + Array(repeating: "", count: 13) + ["1"]).joined(separator: "\u{1F}")
        let output = [ordinary, named, marked].joined(separator: "\n")
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(sshDestination: "studio", tmuxSocketName: "fixture"),
            inventory: ["fixture": .output(output)], details: ["fixture": .output(output)],
            onProgress: { _, _ in }
        )
        #expect(sessions.count == 3)
        #expect(sessions.first(where: { $0.sessionName == "ordinary" })?.hasHolyProvenance == false)
        #expect(sessions.first(where: { $0.sessionName == "holy-worker" })?.hasHolyProvenance == true)
        #expect(sessions.first(where: { $0.sessionName == "custom-name" })?.hasHolyProvenance == true)
    }

    @Test func all43SessionsRenderIncludingSixUnclassifiedVSIWorkers() async throws {
        let fixture: [String: Reply] = ["holy": .output(studioInventory)]
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(label: "Studio", sshDestination: "studio", tmuxSocketName: "holy"),
            inventory: fixture,
            details: fixture,
            onProgress: { _, _ in }
        )
        let list = HolyHostsSessionList(sessions)
        #expect(sessions.count == 43)
        #expect(list.count == 43)
        #expect(list.groups.first(where: { $0.runtime == .shell })?.sessions.count == 1)
        #expect(Set(list.sessions.map(\.id)) == Set(sessions.map(\.id)))
        let unknown = try #require(list.groups.first(where: { $0.runtime == nil }))
        #expect(unknown.sessions.count == 12)
        let vsi = unknown.sessions.filter { $0.sessionName.hasPrefix("holy-worker-vsi-") }
        #expect(vsi.count == 6)
        #expect(vsi.allSatisfy { $0.hostsDisplayTitle == $0.sessionName })
        #expect(vsi.allSatisfy { $0.unclassifiedHostsDetail == "/Users/operator/Custom-Coding/acme-supply-intelligence" })
        #expect(unknown.sessions.contains { $0.sessionName == "adopted-research" })
        #expect(sessions.contains { $0.shouldHideFromDiscovery })
    }

    @Test func censusPublishesAllRowsBeforeEnrichmentAndCountsEverySocket() async throws {
        let snapshots = HostsDiscoverySnapshots()
        let output = row("holy-worker-same-name")
        let inventory: [String: Reply] = ["default": .output(output), "holy": .output(output)]
        let details: [String: Reply] = [
            "default": .output(row("holy-worker-same-name", runtime: "claude")),
            "holy": .output(row("holy-worker-same-name", runtime: "codex")),
        ]
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(sshDestination: "studio"),
            inventory: inventory,
            details: details,
            detailPublicationInterval: .zero,
            onProgress: { await snapshots.append($0, $1) }
        )
        let entries = await snapshots.entries
        #expect(entries.map { $0.sessions.count } == [0, 1, 2, 2, 2, 2])
        #expect(!entries[1].progress.inventoryComplete)
        #expect(entries[2].progress.inventoryComplete)
        #expect(entries[2].sessions.allSatisfy { $0.runtime == nil })
        #expect(entries[2].sessions.allSatisfy { $0.isMetadataComplete == false }, "A census row still waits for its inspection")
        #expect(sessions.allSatisfy { $0.isMetadataComplete })
        #expect(entries.map(\.progress.inspectedDetailCount) == [0, 0, 0, 1, 2, 2])
        #expect(entries.last?.progress.detailCount == 2)
        #expect(Set(sessions.map(\.id)).count == 2)
        #expect(Set(sessions.compactMap(\.runtime)) == [.claude, .codex])
        for entry in entries {
            let list = HolyHostsSessionList(entry.sessions)
            #expect(list.count == entry.sessions.count)
            #expect(list.sessions.count == entry.sessions.count)
        }
        let partial = HolyHostsActivity(isBusy: true, progress: entries[1].progress).statusLine(sessionCount: 1)
        #expect(partial.isBusy)
        #expect(entries.last?.progress.isFinished == true)
        #expect(entries.last?.progress.checkedSocketCount == 2)

    }

    @Test func detailTimeoutPreservesThe43RowInventoryAndReportsIncomplete() async throws {
        let snapshots = HostsDiscoverySnapshots()
        var failure: String?
        do {
            _ = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
                host: .init(label: "Studio", sshDestination: "studio", tmuxSocketName: "holy"),
                inventory: ["holy": .output(studioInventory)],
                details: ["holy": .timeout],
                onProgress: { await snapshots.append($0, $1) }
            )
            Issue.record("A timed-out sweep must not succeed")
        } catch { failure = error.localizedDescription }
        let latest = try #require(await snapshots.entries.last)
        #expect(latest.sessions.count == 43)
        let activity = HolyHostsActivity(progress: latest.progress, error: failure)
        #expect(activity.statusLine(sessionCount: 43).tone == .danger)
        #expect(!activity.statusLine(sessionCount: 43).isBusy)
        #expect(activity.technicalDetails().contains { $0.value.contains("timed out after 30 seconds") })

    }

    @Test func secondLocalSocketFailureRetainsPartialInventoryAndItsCause() async throws {
        let snapshots = HostsDiscoverySnapshots()
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(sshDestination: "studio"),
            inventory: [
                "default": .output(row("adopted")),
                "holy": .failure(1, "no server running on fixture holy socket"),
            ],
            details: ["default": .output(row("adopted", runtime: "codex"))],
            onProgress: { await snapshots.append($0, $1) }
        )
        let latest = try #require(await snapshots.entries.last)
        #expect(sessions.count == 1)
        #expect(latest.sessions.map(\.sessionName) == ["adopted"])
        #expect(!latest.progress.inventoryComplete)
        #expect(latest.progress.scopeIssues["holy"] == "no server running on fixture holy socket")
        #expect(latest.progress.observedSocketNames == ["default"])
    }

    @Test(arguments: [Reply.failure(1, "no server running on /private/tmp/tmux-501/default"), .timeout, .output("malformed")])
    func unavailableFirstSocketCannotHideTheHealthyFleet(failure: Reply) async throws {
        let snapshots = HostsDiscoverySnapshots()
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(sshDestination: "localhost"),
            inventory: ["default": failure, "holy": .output(studioInventory)],
            details: ["holy": .output(studioInventory)],
            onProgress: { await snapshots.append($0, $1) }
        )
        let latest = try #require(await snapshots.entries.last)
        #expect(sessions.count == 43)
        #expect(latest.progress.observedSocketNames == ["holy"])
        #expect(latest.progress.scopeIssues["default"] != nil)
        #expect(!latest.progress.inventoryComplete)
    }

    @Test(arguments: [Reply.failure(1, "error connecting to fixture (Connection refused)"),
                      .failure(1, "no server running on fixture"), .failure(1, "Permission denied"),
                      .timeout, .output("malformed")])
    func unavailableScopesRetainTheirRowsAndCannotBecomeAuthoritativeEmpty(failure: Reply) async throws {
        let snapshots = HostsDiscoverySnapshots()
        let host = HolyRemoteHostRecord(sshDestination: "localhost")
        let prior = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: host, inventory: ["default": .output(row("retained")), "holy": .output(row("removed"))],
            details: ["default": .output(row("retained")), "holy": .output(row("removed"))], onProgress: { _, _ in }
        )
        #expect(HolyHostsDiscoveryProgress(socketCount: 2).merging([], retaining: prior).count == 2)
        let fresh = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: host, inventory: ["default": failure, "holy": .output("")],
            details: [:], onProgress: { await snapshots.append($0, $1) }
        )
        let partial = try #require(await snapshots.entries.last)
        #expect(fresh.isEmpty)
        #expect(partial.progress.merging(fresh, retaining: prior).map(\.sessionName) == ["retained"])
        let retainedID = UUID(), removedID = UUID()
        let roster = [
            HolyConvergeRosterEntry(sessionID: retainedID, matchKey: "local|default|retained",
                                   hostKey: "local|default", localProcessExited: true),
            HolyConvergeRosterEntry(sessionID: removedID, matchKey: "local|holy|removed",
                                   hostKey: "local|holy", localProcessExited: true),
        ]
        #expect(HolyConvergePlanner.plan(roster: roster, discovered: [],
            reachableHostKeys: Set(partial.progress.observedSocketNames.map { "local|\($0)" }))
            == [.archive(sessionID: removedID)])
        do {
            _ = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
                host: host, inventory: ["default": .failure(1, "unavailable"), "holy": .timeout],
                details: [:], onProgress: { await snapshots.append($0, $1) }
            )
            Issue.record("An all-failed observation cannot return an empty success")
        } catch {
            let failed = try #require(await snapshots.entries.last)
            #expect(failed.progress.observedSocketNames.isEmpty)
            #expect(failed.progress.merging(failed.sessions, retaining: prior).count == 2)
            #expect(HolyConvergePlanner.plan(roster: roster, discovered: [],
                reachableHostKeys: Set(failed.progress.observedSocketNames.map { "local|\($0)" })).isEmpty)
        }
    }

    @Test(arguments: ["malformed row", ""])
    func malformedOrMissingDetailsCannotSilentlyDropInventoriedSessions(details: String) async throws {
        let snapshots = HostsDiscoverySnapshots()
        var failure: String?
        do {
            _ = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
                host: .init(sshDestination: "studio", tmuxSocketName: "holy"),
                inventory: ["holy": .output(row("holy-shell-unclassified"))],
                details: ["holy": .output(details)],
                onProgress: { await snapshots.append($0, $1) }
            )
            Issue.record("Incomplete details must not succeed")
        } catch { failure = error.localizedDescription }
        #expect(failure?.contains("incomplete") == true)
        #expect(await snapshots.entries.last?.sessions.count == 1)
    }

    @Test func emptyInventoryCompletesWithoutAClassifierProbe() async throws {
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(sshDestination: "studio"),
            inventory: ["default": .output(""), "holy": .output("")],
            details: [:],
            onProgress: { _, _ in }
        )
        #expect(sessions.isEmpty)
    }

    /// The detail pass is one bounded process per inventoried session: 96
    /// Studio sessions took 57 s under one process (2026-10-13), which no
    /// single deadline may be asked to cover. With no cadence between
    /// repaints, each result is published as it lands.
    @Test func detailsAreOneBoundedProcessPerInventoriedSession() async throws {
        let snapshots = HostsDiscoverySnapshots()
        let inspected = HostsDiscoveryInspections()
        let rows = studioInventory.split(whereSeparator: \.isNewline).map(String.init)
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(label: "Studio", sshDestination: "studio", tmuxSocketName: "holy"),
            inventory: ["holy": .output(studioInventory)],
            detailPublicationInterval: .zero,
            onProgress: { await snapshots.append($0, $1) },
            detail: { _, sessionName in
                await inspected.record(sessionName)
                return .output(rows.first { $0.hasPrefix(sessionName + "\u{1F}") } ?? "")
            }
        )
        let names = await inspected.names
        #expect(sessions.count == 43)
        #expect(names.count == 43)
        #expect(Set(names).count == 43)
        #expect(Set(names) == Set(rows.map { $0.components(separatedBy: "\u{1F}")[0] }))
        let entries = await snapshots.entries
        #expect(entries.count == 46)
        #expect(entries.last?.sessions.count == 43)
    }

    /// One whole-list publication per inspected session was the measured
    /// cause: with a cadence between repaints, 43 results that land together
    /// repaint the rows once, and that one repaint carries all of them.
    @Test func detailResultsRepaintOnACadenceAndTheLastOfEveryServerIsDelivered() async throws {
        let snapshots = HostsDiscoverySnapshots()
        let fixture: [String: Reply] = ["holy": .output(studioInventory)]
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(label: "Studio", sshDestination: "studio", tmuxSocketName: "holy"),
            inventory: fixture,
            details: fixture,
            detailPublicationInterval: .seconds(3_600),
            onProgress: { await snapshots.append($0, $1) }
        )
        let entries = await snapshots.entries
        #expect(entries.map { $0.sessions.count } == [0, 43, 43, 43], "Start, census, one detail repaint, and completion")
        #expect(entries[1].sessions.allSatisfy { $0.isMetadataComplete == false })
        let final = try #require(entries.last)
        #expect(final.sessions.allSatisfy { $0.isMetadataComplete }, "The final update carries every inspection")
        #expect(final.progress.inspectedDetailCount == 43)
        #expect(final.progress.detailCount == 43)
        #expect(Set(final.sessions.map(\.id)) == Set(sessions.map(\.id)))
        #expect(HolyRemoteTmuxDiscoveryService.hostsDetailPublicationInterval == .milliseconds(250))
    }

    @Test func aFailedServerStillDeliversItsLastStateUnderTheCadence() async throws {
        let snapshots = HostsDiscoverySnapshots()
        do {
            _ = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
                host: .init(label: "Studio", sshDestination: "studio", tmuxSocketName: "holy"),
                inventory: ["holy": .output(studioInventory)],
                details: ["holy": .timeout],
                detailPublicationInterval: .seconds(3_600),
                onProgress: { await snapshots.append($0, $1) }
            )
            Issue.record("A timed-out sweep must not succeed")
        } catch {}
        let latest = try #require(await snapshots.entries.last)
        #expect(latest.sessions.count == 43)
        #expect(latest.progress.scopeIssues["holy"] != nil, "The failure is published, not swallowed by the cadence")
        #expect(latest.sessions.allSatisfy { $0.isMetadataComplete == false })
    }

    // MARK: Refresh cost

    private func session(
        _ name: String,
        socket: String? = "holy",
        title: String? = nil,
        runtime: String? = nil,
        objective: String? = nil,
        command: String? = nil,
        attached: Int = 0,
        git: Bool = false,
        identity: HolyHostLinkSessionIdentity? = nil,
        complete: Bool = true,
        at date: Date = .init(timeIntervalSince1970: 1_000)
    ) -> HolyDiscoveredTmuxSession {
        var session = HolyDiscoveredTmuxSession(
            hostID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            hostLabel: "This Mac", hostDestination: "localhost", tmuxSocketName: socket,
            sessionName: name, title: title, runtimeRawValue: runtime, objective: objective,
            workingDirectory: "/Users/fixture/Projects/\(name)", bootstrapCommand: command,
            taskTitle: nil, taskSource: nil,
            gitSummary: git ? HolyRemoteGitSummary(
                repositoryRoot: "/Users/fixture/Projects/\(name)", branch: "main", isDetachedHead: false,
                aheadCount: 0, behindCount: 0, stagedCount: 0, unstagedCount: 1, untrackedCount: 0, conflictedCount: 0
            ) : nil,
            attachedClientCount: attached, windowCount: 1, discoveredAt: date
        )
        session.liveIdentity = identity
        session.isMetadataComplete = complete
        return session
    }

    /// A publication is ordered by identity, which costs nothing to compare
    /// and does not change when a title does. Where a row stands on screen is
    /// the list's business; grouping by agent still reads in title order.
    @Test func aPublicationIsOrderedByIdentityWhateverItsTitlesSay() {
        let fleet = (0..<500).map { session("holy-worker-\($0)", title: "Project \(499 - $0)", runtime: "claude") }
        var progress = HolyHostsDiscoveryProgress(socketCount: 1)
        progress.observedSocketNames = ["holy"]
        let byIdentity = fleet.map(\.id).sorted()
        for _ in 0..<5 {
            let merged = progress.merging(fleet.shuffled(), retaining: fleet)
            #expect(merged.map(\.id) == byIdentity)
        }
        let grouped = HolyHostsSessionList(fleet.shuffled()).sessions.map(\.hostsDisplayTitle)
        let byTitle = grouped.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        #expect(grouped == byTitle)
    }

    @Test func aMomentOfObservationIsNotAChangeToTheList() {
        let first = session("holy-worker", title: "Ledger", runtime: "claude", at: .init(timeIntervalSince1970: 1_000))
        let later = session("holy-worker", title: "Ledger", runtime: "claude", at: .init(timeIntervalSince1970: 9_000))
        #expect(first != later)
        #expect(first.hasSameDisplay(as: later))
        let pending = session("holy-worker", title: "Ledger", runtime: "claude", complete: false)
        #expect(first.hasSameDisplay(as: pending), "Whether an inspection is pending is not drawn")
        #expect(!first.hasSameDisplay(as: session("holy-worker", title: "Ledger", runtime: "claude", attached: 1)))
        #expect(!first.hasSameDisplay(as: session("holy-worker", title: "Ledger", runtime: "codex")))
    }

    /// A census replaces who is there. It must not take back what the last
    /// inspection found about the same session while the next one is pending.
    @Test func aNewCensusKeepsKnownDetailsForTheSameSession() throws {
        let known = session("holy-worker", title: "Ledger", runtime: "claude", attached: 1, git: true)
        let census = session("holy-worker", attached: 2, complete: false, at: .init(timeIntervalSince1970: 2_000))
        var progress = HolyHostsDiscoveryProgress(socketCount: 1)
        progress.observedSocketNames = ["holy"]

        let merged = progress.merging([census], retaining: [known])

        let row = try #require(merged.first)
        #expect(merged.count == 1)
        #expect(row.runtime == .claude, "Known runtime survives the census")
        #expect(row.title == "Ledger")
        #expect(row.gitSummary != nil)
        #expect(row.attachedClientCount == 2, "The census's own facts are current")
        #expect(row.discoveredAt == census.discoveredAt)
        #expect(!row.isMetadataComplete, "Remembered details are not a fresh inspection")

        // A second census before any new inspection still remembers.
        let secondCensus = session("holy-worker", attached: 3, complete: false)
        let again = progress.merging([secondCensus], retaining: merged).first
        #expect(again?.runtime == .claude)
        #expect(again?.attachedClientCount == 3)

        // A row that was only ever a census row has nothing to hand on. The
        // newer census speaks for itself.
        let onlyCensus = session("holy-new", title: "Old Title", complete: false)
        let newerCensus = session("holy-new", title: "New Title", complete: false)
        #expect(progress.merging([newerCensus], retaining: [onlyCensus]) == [newerCensus])

        // The inspection lands and replaces what was remembered.
        let inspected = session("holy-worker", title: "Ledger Two", runtime: "codex", attached: 2)
        let final = progress.merging([inspected], retaining: merged)
        #expect(final == [inspected])
    }

    /// Details belong to one session. A different session behind the same
    /// name never inherits them.
    @Test func aDifferentIncarnationNeverInheritsDetails() {
        var progress = HolyHostsDiscoveryProgress(socketCount: 1)
        progress.observedSocketNames = ["holy"]

        // Local: the registers Holy writes at creation disagree.
        let knownLocal = session("holy-worker", title: "Ledger", runtime: "claude", objective: "ship the ledger",
                                 command: "claude", git: true)
        let otherObjective = session("holy-worker", objective: "something else", command: "claude", complete: false)
        #expect(progress.merging([otherObjective], retaining: [knownLocal]) == [otherObjective])
        let otherCommand = session("holy-worker", objective: "ship the ledger", command: "codex", complete: false)
        #expect(progress.merging([otherCommand], retaining: [knownLocal]) == [otherCommand])
        // Local: Holy recorded a different runtime for the session now there.
        let otherRuntime = session("holy-worker", runtime: "codex", objective: "ship the ledger", command: "claude",
                                   complete: false)
        #expect(progress.merging([otherRuntime], retaining: [knownLocal]) == [otherRuntime])
        // Local: a recorded bare shell may still have been refined by inspection.
        let shellCensus = session("holy-worker", runtime: "shell", objective: "ship the ledger", command: "claude",
                                  complete: false)
        #expect(progress.merging([shellCensus], retaining: [knownLocal]).first?.runtime == .claude)

        // Remote: the exact incarnation decides, whatever the name says.
        let first = HolyHostLinkSessionIdentity(socket: "holy", serverEpoch: String(repeating: "a", count: 64),
                                               sessionID: "$3", created: "1600000000")
        let second = HolyHostLinkSessionIdentity(socket: "holy", serverEpoch: String(repeating: "a", count: 64),
                                                sessionID: "$9", created: "1700000000")
        let knownRemote = session("worker", title: "Ledger", runtime: "claude", git: true, identity: first)
        let replacement = session("worker", identity: second, complete: false)
        let merged = progress.merging([replacement], retaining: [knownRemote])
        #expect(merged == [replacement], "The old incarnation is gone and lends nothing")
        let sameIncarnation = session("worker", identity: first, complete: false)
        #expect(progress.merging([sameIncarnation], retaining: [knownRemote]).first?.runtime == .claude)

        // A census reads a register as written; the inspector prints it on one
        // line. The same text with its line breaks is still the same session.
        let inspectedTask = session("worker", title: "Ledger", runtime: "claude", objective: "ship the ledger today",
                                    command: "claude --resume", git: true, identity: first)
        let rawCensus = session("worker", objective: "ship the ledger\ntoday\n", command: " claude --resume",
                                identity: first, complete: false)
        let kept = progress.merging([rawCensus], retaining: [inspectedTask]).first
        #expect(kept?.runtime == .claude)
        #expect(kept?.gitSummary != nil)
        #expect(kept?.objective == "ship the ledger today", "The row keeps the text it already shows")
        let otherText = session("worker", objective: "ship the ledger\ntomorrow", command: "claude --resume",
                                identity: first, complete: false)
        #expect(progress.merging([otherText], retaining: [inspectedTask]) == [otherText])
        // A complete row is this refresh's own inspection and inherits nothing.
        let fresh = session("holy-worker", objective: "ship the ledger", command: "claude")
        #expect(fresh.inheritingKnownDetails(from: knownLocal) == fresh)
    }

    @Test func aFailedServerKeepsItsRowsWithTheirDetails() {
        let retained = session("adopted", socket: nil, title: "Research", runtime: "codex", git: true)
        let gone = session("holy-old", title: "Old", runtime: "claude")
        let current = session("holy-new", title: "New", runtime: "claude")
        var progress = HolyHostsDiscoveryProgress(socketCount: 2)
        progress.observedSocketNames = ["holy"]
        progress.scopeIssues["default"] = "no server running on the fixture default socket"

        let merged = progress.merging([current], retaining: [retained, gone])

        #expect(Set(merged.map(\.sessionName)) == ["adopted", "holy-new"])
        var staleRetained = retained
        staleRetained.isStale = true
        #expect(merged.first { $0.sessionName == "adopted" } == staleRetained, "An unobserved server keeps its details and is labeled stale")
        let line = HolyHostsActivity(isBusy: false, progress: progress, error: nil,
                                     lastCompletedAt: .init(timeIntervalSince1970: 0))
            .statusLine(sessionCount: merged.count)
        #expect(line.tone == .warning)
        #expect(line.text.contains("partial results"), "A retained observation stays labeled")
    }

    @Test func invalidHostLinkRouteIsRejectedBeforeLaunch() async throws {
        let destination = "invalid host \(UUID().uuidString.lowercased())"
        let start = ContinuousClock.now
        var failure: String?
        do {
            _ = try await HolyRemoteTmuxDiscoveryService.shared.discoverHostsSessions(
                for: .init(sshDestination: destination),
                usesSSH: true,
                timeout: 0.05,
                onProgress: { _, _ in Issue.record("An invalid route must not reach a process") }
            )
            Issue.record("An invalid route must fail closed")
        } catch { failure = error.localizedDescription }
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(failure?.contains("invalid_destination") == true)
    }
}

private actor LocalRefreshReplies {
    private var refresh = 0

    func discover(host: HolyRemoteHostRecord, progress: @escaping HolyRemoteTmuxDiscoveryService.HostsProgress) async throws -> [HolyDiscoveredTmuxSession] {
        refresh += 1
        func row(_ name: String) -> HolyRemoteTmuxDiscoveryService.HostsTestReply {
            .output([name, "0", "1", "", "shell", "", "/fixture", "", "", ""].joined(separator: "\u{1F}"))
        }
        let inventory: [String: HolyRemoteTmuxDiscoveryService.HostsTestReply]
        switch refresh {
        case 1: inventory = ["default": row("old-default"), "holy": row("old-holy")]
        case 2: inventory = ["default": .failure(1, "unavailable default"), "holy": row("new-holy")]
        default: inventory = ["default": .failure(1, "unavailable default"), "holy": .failure(1, "unavailable holy")]
        }
        return try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: host, inventory: inventory, details: inventory, onProgress: progress
        )
    }
}
