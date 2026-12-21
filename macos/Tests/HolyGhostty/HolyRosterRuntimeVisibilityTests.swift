import Foundation
import Testing
@testable import Ghostty

@MainActor
@Suite(.serialized)
struct HolyRosterRuntimeVisibilityTests {
    @Test func rosterOrderCoversEverySessionRuntimeCaseWithoutDuplicates() {
        let order = HolySessionRuntime.rosterOrder
        #expect(order == [.antigravity, .claude, .codex, .droid, .cursor, .amp, .shoggoth, .opencode, .shell])
        #expect(order.count == HolySessionRuntime.allCases.count)
        #expect(Set(order) == Set(HolySessionRuntime.allCases))
        #expect(order.last == .shell)
        #expect(order.dropLast().allSatisfy { HolyRuntimeRegistry.spec(for: $0).isAgent })
        #expect(HolySessionRuntime.optionalRosterOrder == [.antigravity, .claude, .codex, .droid, .cursor, .amp, .shoggoth, .opencode, .shell, nil])
    }

    @Test func antigravitySessionsAppearInClassicTriageAndFocusRosterLayouts() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        let app = try #require(fixture.host.ghostty.app)
        let makeSession: (String, HolySessionRuntime, Bool) -> HolySession = { title, runtime, focused in
            var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
            spec.runtime = runtime
            spec.workingDirectory = "/Users/fixture/Projects/\(title)"
            spec.isFocused = focused
            let record = HolySessionRecord(launchSpec: spec)
            return HolySession(record: record, app: app, environment: fixture.viewers.environment)
        }

        let claude = makeSession("ClaudeProj", .claude, true)
        let codex = makeSession("CodexProj", .codex, false)
        let agyOne = makeSession("AcmePlatform", .antigravity, false)
        let agyPinned = makeSession("HolyGhosttyAgy", .antigravity, true)
        let opencode = makeSession("OpenCodeProj", .opencode, false)
        let shell = makeSession("PlainShell", .shell, false)
        let all = [shell, agyOne, opencode, codex, agyPinned, claude]

        fixture.store.applySessionStoreStateForTesting(.init(
            sessions: all,
            savedTemplates: [],
            archivedSessions: [],
            selectedSessionID: agyOne.id,
            selectedArchivedSessionID: nil
        ))

        let ordered = HolySessionRosterOrdering.orderedSessions(fixture.store.sessions)
        #expect(ordered.map(\.id) == [agyOne.id, agyPinned.id, claude.id, codex.id, opencode.id, shell.id])

        // Classic layout shows a dedicated Antigravity section with both agy sessions.
        let classic = HolyRosterSections(store: fixture.store, layout: .classic).sections
        #expect(classic.map(\.title) == ["Antigravity", "Claude", "Codex", "OpenCode", "Shell"])
        let classicAgy = try #require(classic.first(where: { $0.id == "runtime.antigravity" }))
        #expect(classicAgy.sessions.map(\.id) == [agyOne.id, agyPinned.id])

        // Triage layout agentGroups retains canonical rosterOrder inside multi-runtime lanes.
        let triage = HolyRosterSections(store: fixture.store, layout: .triage).sections
        for section in triage {
            let runtimes = HolyRosterSections.agentGroups(in: section.sessions).map(\.runtime)
            #expect(runtimes == HolySessionRuntime.rosterOrder.filter(runtimes.contains))
        }
        let triageRenderedIDs = triage.flatMap { section in
            HolyRosterSections.agentGroups(in: section.sessions).flatMap { $0.sessions.map(\.id) }
        }
        #expect(Set(triageRenderedIDs) == Set(all.map(\.id)))

        // Focus layout keeps pinned Antigravity in Today and unpinned Antigravity in its dimmed group.
        let focus = HolyRosterSections(store: fixture.store, layout: .focus).sections
        #expect(focus.map(\.id) == ["focus.today", "focus.antigravity", "focus.codex", "focus.opencode", "focus.shell"])
        let today = try #require(focus.first(where: { $0.id == "focus.today" }))
        let todayGroups = HolyRosterSections.agentGroups(in: today.sessions)
        #expect(todayGroups.map(\.runtime) == [.antigravity, .claude])
        #expect(todayGroups.flatMap { $0.sessions.map(\.id) } == [agyPinned.id, claude.id])
        let dimmedAgy = try #require(focus.first(where: { $0.id == "focus.antigravity" }))
        #expect(dimmedAgy.dimmed)
        #expect(dimmedAgy.sessions.map(\.id) == [agyOne.id])

        // Lead layout groups standalone sessions by canonical harness order with Shell last.
        let lead = HolyRosterSections(store: fixture.store, layout: .lead).sections
        #expect(lead.map(\.id) == [
            "lead.standalone.antigravity",
            "lead.standalone.claude",
            "lead.standalone.codex",
            "lead.standalone.opencode",
            "lead.standalone.shell",
        ])
        #expect(lead.map(\.title) == ["Antigravity", "Claude", "Codex", "OpenCode", "Shell"])
        #expect(lead.allSatisfy { !$0.dimmed })
    }

    @Test func hostsSessionListPresentationAndTallyIncludeAntigravity() {
        let makeDiscovered: (String, String?) -> HolyDiscoveredTmuxSession = { name, runtime in
            var row = HolyDiscoveredTmuxSession(
                hostID: HolyHostsStoreFixture.localHostID,
                hostLabel: "Fixture Studio",
                hostDestination: "localhost",
                tmuxSocketName: "holy-fixture",
                sessionName: name,
                title: name,
                runtimeRawValue: runtime,
                objective: nil,
                workingDirectory: "/Users/fixture/Projects/\(name)",
                bootstrapCommand: nil,
                taskTitle: nil,
                taskSource: nil,
                gitSummary: nil,
                attachedClientCount: 0,
                windowCount: 1,
                discoveredAt: .init(timeIntervalSince1970: 1_000)
            )
            row.isMetadataComplete = runtime != nil
            return row
        }

        let discovered = [
            makeDiscovered("shell-1", "shell"),
            makeDiscovered("agy-b", "antigravity"),
            makeDiscovered("unknown-1", nil),
            makeDiscovered("codex-1", "codex"),
            makeDiscovered("agy-a", "antigravity"),
            makeDiscovered("opencode-1", "opencode"),
            makeDiscovered("claude-1", "claude"),
            makeDiscovered("droid-1", "droid"),
            makeDiscovered("cursor-1", "cursor"),
            makeDiscovered("amp-1", "amp"),
        ]

        let groupedList = HolyHostsSessionList(discovered)
        #expect(groupedList.count == 10)
        #expect(groupedList.groups.map(\.runtime) == [.antigravity, .claude, .codex, .droid, .cursor, .amp, .opencode, .shell, nil])
        #expect(groupedList.sessions.map(\.sessionName) == [
            "agy-a", "agy-b", "claude-1", "codex-1", "droid-1", "cursor-1", "amp-1", "opencode-1", "shell-1", "unknown-1",
        ])

        let hosts = HolyHostsPresentation()
        hosts.setSessions(discovered, for: .local)
        let rows = hosts.rows(for: .local)
        #expect(HolyRemoteHostsSheet.runtimeTally(of: rows) ==
            "Antigravity 2 · Claude 1 · Codex 1 · Droid 1 · Cursor 1 · Amp 1 · OpenCode 1 · Shell 1 · Unclassified 1")

        hosts.sortRows(for: .local)
        #expect(hosts.rows(for: .local).map(\.session.sessionName) == [
            "agy-a", "agy-b", "claude-1", "codex-1", "droid-1", "cursor-1", "amp-1", "opencode-1", "shell-1", "unknown-1",
        ])
    }
}
