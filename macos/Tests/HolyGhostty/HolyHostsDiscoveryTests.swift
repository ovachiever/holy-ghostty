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
    typealias Reply = HolyRemoteTmuxDiscoveryService.HostsTestReply

    private func row(_ name: String, runtime: String = "", cwd: String = "/Users/erik/Custom-Coding") -> String {
        [name, "0", "1", "", runtime, "", cwd, "", "", ""].joined(separator: "\u{1F}")
    }

    private var studioInventory: String {
        let workers = (1...6).map {
            row("holy-worker-vsi-\($0)", cwd: "/Users/erik/Custom-Coding/versova-supply-intelligence")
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
        #expect(vsi.allSatisfy { $0.unclassifiedHostsDetail == "/Users/erik/Custom-Coding/versova-supply-intelligence" })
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
            onProgress: { await snapshots.append($0, $1) }
        )
        let entries = await snapshots.entries
        #expect(entries.map { $0.sessions.count } == [0, 1, 2, 2, 2])
        #expect(!entries[1].progress.inventoryComplete)
        #expect(entries[2].progress.inventoryComplete)
        #expect(entries[2].sessions.allSatisfy { $0.runtime == nil })
        #expect(Set(sessions.map(\.id)).count == 2)
        #expect(Set(sessions.compactMap(\.runtime)) == [.claude, .codex])
        for entry in entries {
            let list = HolyHostsSessionList(entry.sessions)
            #expect(list.count == entry.sessions.count)
            #expect(list.sessions.count == entry.sessions.count)
        }
        let partial = entries[1].progress.summary(sessionCount: 1, isBusy: true, error: nil)
        #expect(partial.contains("Showing 1 of 1 discovered so far"))
        #expect(partial.contains("Inventory incomplete: checked 1 of 2"))
        #expect(entries[2].progress.summary(sessionCount: 2, isBusy: true, error: nil).contains("Reading session details"))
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
        let message = latest.progress.summary(sessionCount: 43, isBusy: false, error: failure)
        #expect(message.contains("Discovery incomplete"))
        #expect(message.contains("timed out after 30 seconds"))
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

    /// The detail pass is one bounded process per inventoried session, each
    /// published as it lands: 96 Studio sessions took 57 s under one process
    /// (2026-10-13), which no single deadline may be asked to cover.
    @Test func detailsAreOneBoundedProcessPerInventoriedSession() async throws {
        let snapshots = HostsDiscoverySnapshots()
        let inspected = HostsDiscoveryInspections()
        let rows = studioInventory.split(whereSeparator: \.isNewline).map(String.init)
        let sessions = try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: .init(label: "Studio", sshDestination: "studio", tmuxSocketName: "holy"),
            inventory: ["holy": .output(studioInventory)],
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
        #expect(entries.count == 1 + 1 + 43)
        #expect(entries.last?.sessions.count == 43)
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
