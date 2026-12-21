import AppKit
import Combine
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

/// mn-a1628d: the Lead roster layout sorts rows into Leads, Manna-assigned
/// Workers, and Standalone, and the footer keeps its controls on one row at
/// the default roster width. Store fixtures never touch tmux or a database.
@MainActor
@Suite(.serialized)
struct HolyRosterLeadLayoutTests {
    @Test func leadLayoutIsTheFourthPersistedSortOption() throws {
        #expect(HolyRosterLayout.allCases == [.classic, .triage, .focus, .lead])
        let lead = try #require(HolyRosterLayout(rawValue: "lead"))
        #expect(lead.rawValue == "lead")
        #expect(lead.displayName == "Lead")
        #expect(lead.symbol == "crown")
        #expect(lead.helpText == "Workers nested under their own Lead, then unassigned and standalone sessions")
        #expect(HolyRosterLayout.defaultsKey == "holy.workspace.rosterLayout.v1")
    }

    @Test func mannaItemIDsAreReadFromDispatchStampsAndNothingElse() {
        #expect(HolySession.mannaItemID(in: "mn-6db5a4") == "mn-6db5a4")
        #expect(HolySession.mannaItemID(in: "Claim and build mn-48df72") == "mn-48df72")
        #expect(HolySession.mannaItemID(in: "agent-do:mn-77b683") == "mn-77b683")
        #expect(HolySession.mannaItemID(in: "MN-ABCDEF review") == "mn-abcdef")
        #expect(HolySession.mannaItemID(in: "holy-worker-mn-0415e6-claude") == "mn-0415e6")
        #expect(HolySession.mannaItemID(in: "first mn-111111 then mn-222222") == "mn-111111")
        for text in ["415", "big rework", "pattern lane", "mn-12345", "mn-zzzzzz", "xmn-123456", "mn-123456x", "", nil] as [String?] {
            #expect(HolySession.mannaItemID(in: text) == nil, "\(text ?? "nil") is not a Manna item")
        }
    }

    @Test func assignedItemFollowsNoteObjectiveTitleThenTmuxName() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)

        #expect(make.session("w", note: "mn-6db5a4", objective: "Claim and build mn-48df72").assignedMannaItemID == "mn-6db5a4")
        #expect(make.session("w", note: "415", objective: "Claim and build mn-48df72").assignedMannaItemID == "mn-48df72")
        #expect(make.session("mn-aaa111 lane").assignedMannaItemID == "mn-aaa111")
        #expect(make.session("w", tmuxName: "holy-mn-bbb222").assignedMannaItemID == "mn-bbb222")
        #expect(make.session("pattern lane", note: "big rework", tmuxName: "holy-pr-415").assignedMannaItemID == nil)
    }

    @Test func leadSectionsOrderTiersAndOmitEmptyOnes() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)

        let explicitLead = make.session("Orchestrator", runtime: .claude, isLead: true)
        let ticketedLead = make.session("Wave lead", runtime: .codex, note: "Lead · mn-7e0baf")
        let noteWorker = make.session("Board worker", runtime: .claude, note: "mn-6db5a4")
        let objectiveWorker = make.session("Claim lane", runtime: .codex, objective: "Claim and build mn-48df72")
        let federatedWorker = make.session("Federated", runtime: .antigravity, note: "agent-do:mn-77b683")
        let agySolo = make.session("Atlas", runtime: .antigravity)
        let pr = make.session("PR", runtime: .claude, note: "415")
        let rework = make.session("Rework", runtime: .claude, note: "big rework")
        let pattern = make.session("Pattern", runtime: .codex, note: "pattern lane")
        let bare = make.session("Shell", runtime: .shell)
        let all = [bare, pattern, rework, pr, agySolo, federatedWorker, objectiveWorker, noteWorker, ticketedLead, explicitLead]
        fixture.apply(all, selected: bare.id)

        let sections = HolyRosterSections(store: fixture.store, layout: .lead).sections
        #expect(sections.map(\.id) == [
            "lead.leads",
            "lead.workers",
            "lead.standalone.antigravity",
            "lead.standalone.claude",
            "lead.standalone.codex",
            "lead.standalone.shell",
        ])
        #expect(sections.map(\.title) == ["Leads & Workers", "Unassigned Workers", "Antigravity", "Claude", "Codex", "Shell"])
        #expect(sections[0].accent == HolyGhosttyTheme.leadAccent)
        #expect(sections[1].accent == HolyGhosttyTheme.noteAccent)
        #expect(sections.dropFirst(2).allSatisfy { $0.accent == nil })
        #expect(sections.allSatisfy { !$0.dimmed })
        #expect(sections[0].zoneBanner == nil)
        #expect(sections[1].zoneBanner == nil)
        #expect(sections[2].zoneBanner == HolyRosterZoneBanner(title: "Standalone", count: 5))
        #expect(sections.dropFirst(3).allSatisfy { $0.zoneBanner == nil })

        #expect(Set(sections[0].sessions.map(\.id)) == [explicitLead.id, ticketedLead.id], "Lead wins over a ticket in its note")
        #expect(Set(sections[1].sessions.map(\.id)) == [noteWorker.id, objectiveWorker.id, federatedWorker.id])
        #expect(sections[2].sessions.map(\.id) == [agySolo.id])
        #expect(Set(sections[3].sessions.map(\.id)) == [pr.id, rework.id])
        #expect(sections[4].sessions.map(\.id) == [pattern.id])
        #expect(sections[5].sessions.map(\.id) == [bare.id], "Shell always lands in its own bottom section")

        // Every tier keeps the canonical roster order within itself.
        let ordered = HolySessionRosterOrdering.orderedSessions(fixture.store.sessions).map(\.id)
        for section in sections {
            let ids = section.sessions.map(\.id)
            #expect(ids == ordered.filter(ids.contains))
        }

        // Multi-runtime tiers carry runtime subheaders; per-harness standalone sections never double-header.
        #expect(HolyRosterSections.agentGroups(in: sections[0].sessions).map(\.runtime) == [.claude, .codex])
        #expect(HolyRosterSections.agentGroups(in: sections[1].sessions).map(\.runtime) == [.antigravity, .claude, .codex])
        #expect(sections.dropFirst(2).allSatisfy { HolyRosterSections.agentGroups(in: $0.sessions).count == 1 })

        // Empty tiers and unused harnesses vanish, while a single standalone harness keeps its header.
        fixture.apply([pr, rework], selected: pr.id)
        let claudeOnly = HolyRosterSections(store: fixture.store, layout: .lead).sections
        #expect(claudeOnly.map(\.id) == ["lead.standalone.claude"])
        #expect(claudeOnly.map(\.title) == ["Claude"])
        #expect(claudeOnly[0].zoneBanner == HolyRosterZoneBanner(title: "Standalone", count: 2))
        fixture.apply([noteWorker, explicitLead], selected: noteWorker.id)
        let withoutStandalone = HolyRosterSections(store: fixture.store, layout: .lead).sections
        #expect(withoutStandalone.map(\.id) == ["lead.leads", "lead.workers"])
        #expect(withoutStandalone.allSatisfy { $0.zoneBanner == nil })
        let singleRuntime = withoutStandalone
        #expect(singleRuntime.allSatisfy { HolyRosterSections.agentGroups(in: $0.sessions).count == 1 })
    }

    @Test func markingAndUnmarkingLeadMovesTheRowBetweenTiers() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let worker = make.session("Board worker", note: "mn-6db5a4")
        let solo = make.session("Solo", note: "big rework")
        fixture.apply([worker, solo], selected: worker.id)

        func tier(of session: HolySession) -> String? {
            HolyRosterSections(store: fixture.store, layout: .lead).sections
                .first { $0.sessions.contains { $0.id == session.id } }?.id
        }

        #expect(tier(of: worker) == "lead.workers")
        fixture.store.setLead(worker, true)
        #expect(tier(of: worker) == "lead.leads")
        fixture.store.setLead(worker, false)
        #expect(tier(of: worker) == "lead.workers")
        fixture.store.setLead(solo, true)
        #expect(tier(of: solo) == "lead.leads")
        fixture.store.setLead(solo, false)
        #expect(tier(of: solo) == "lead.standalone.claude")
    }

    @Test func closingTheSelectedRowWalksLeadsThenWorkersThenStandalone() throws {
        let previousLayout = UserDefaults.standard.object(forKey: HolyRosterLayout.defaultsKey)
        UserDefaults.standard.set(HolyRosterLayout.lead.rawValue, forKey: HolyRosterLayout.defaultsKey)
        defer { UserDefaults.standard.set(previousLayout, forKey: HolyRosterLayout.defaultsKey) }
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        // Creation and alphabetical order both disagree with the tier order.
        let standalone = make.session("Alpha", note: "415")
        let worker = make.session("Bravo", note: "mn-6db5a4")
        let lead = make.session("Charlie", isLead: true)
        fixture.apply([standalone, worker, lead], selected: lead.id)
        let rendered = HolyRosterSections(store: fixture.store, layout: .lead).sections.flatMap(\.sessions).map(\.id)
        #expect(rendered == [lead.id, worker.id, standalone.id])

        fixture.store.close(lead)
        #expect(fixture.store.selectedSessionID == worker.id)
        fixture.store.close(worker)
        #expect(fixture.store.selectedSessionID == standalone.id)
    }

    @Test func launchPeekIsPerWorkerExpiresAt213AndManualCollapseHasACutoff() {
        var state = HolyLeadWorkerDrawerState()
        let lead = UUID(), old = UUID(), fresh = UUID(), later = UUID()
        let start = Date(timeIntervalSince1970: 1000)
        state.observe([lead, old], at: start)
        #expect(HolyLeadWorkerDrawerState.workerLaunchPeekDuration == 213)
        #expect(state.launchPeeks(old, under: lead, at: start.addingTimeInterval(212.999)))
        #expect(!state.launchPeeks(old, under: lead, at: start.addingTimeInterval(213)))
        state.observe([lead, old, fresh], at: start.addingTimeInterval(214))
        #expect(!state.launchPeeks(old, under: lead, at: start.addingTimeInterval(214)))
        #expect(state.launchPeeks(fresh, under: lead, at: start.addingTimeInterval(214)))
        state.toggle(lead, isOpen: true, at: start.addingTimeInterval(215))
        #expect(!state.launchPeeks(fresh, under: lead, at: start.addingTimeInterval(215)))
        state.observe([lead, old, fresh, later], at: start.addingTimeInterval(216))
        #expect(state.launchPeeks(later, under: lead, at: start.addingTimeInterval(216)))
        state.toggle(lead, isOpen: false, at: start.addingTimeInterval(217))
        #expect(state.expanded.contains(lead))
        state.toggle(lead, isOpen: true, at: start.addingTimeInterval(218))
        #expect(!state.expanded.contains(lead))
        #expect(!state.launchPeeks(later, under: lead, at: start.addingTimeInterval(218)))
        for active in [false, true] {
            for needsUser in [false, true] {
                for nonIdle in [false, true] {
                    #expect(state.isVisible(old, under: lead, at: start.addingTimeInterval(500),
                        active: active, needsUser: needsUser, nonIdle: nonIdle) == (active || needsUser || nonIdle))
                }
            }
        }
        #expect(state.firstObservedAt[old] == start, "roster refresh never restarts a peek")
        #expect(state.nextExpiry(after: start.addingTimeInterval(214)) == start.addingTimeInterval(427))
    }

    @Test func nonIdleWorkersStayVisibleWhileIdleWorkersAutoHide() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let lead = make.session("Lead") { $0.isLead = true; $0.workingDirectory = "/repo" }
        let workingWorker = make.session("Working") {
            $0.note = "mn-111111"; $0.workingDirectory = "/repo/.dev/worktrees/manna-mn-111111"
        }
        let questionWorker = make.session("Question") {
            $0.note = "mn-222222"; $0.workingDirectory = "/repo/.dev/worktrees/manna-mn-222222"
        }
        let issueWorker = make.session("Issue") {
            $0.note = "mn-333333"; $0.workingDirectory = "/repo/.dev/worktrees/manna-mn-333333"
        }
        let finishedUnreadWorker = make.session("FinishedUnread") {
            $0.note = "mn-444444"; $0.workingDirectory = "/repo/.dev/worktrees/manna-mn-444444"
        }
        let quietIdleWorker = make.session("QuietIdle") {
            $0.note = "mn-555555"; $0.workingDirectory = "/repo/.dev/worktrees/manna-mn-555555"
        }
        let staleUnverifiedWorker = make.session("StaleUnverified") {
            $0.note = "mn-666666"; $0.workingDirectory = "/repo/.dev/worktrees/manna-mn-666666"
        }

        let standalone = make.session("Solo")
        fixture.apply(
            [lead, workingWorker, questionWorker, issueWorker, finishedUnreadWorker, quietIdleWorker, staleUnverifiedWorker, standalone],
            selected: standalone.id
        )

        try workingWorker.report(.working, hoursAgo: 0)
        try questionWorker.report(.needsUser, hoursAgo: 0)
        issueWorker.remoteAttachmentIssue = "Host Link precondition: identity_changed"
        try finishedUnreadWorker.report(.finished, hoursAgo: 0.2)
        try quietIdleWorker.report(.idle, hoursAgo: 5)
        try staleUnverifiedWorker.report(.working, hoursAgo: 72)

        #expect(await holyHostsWait(until: {
            fixture.store.attentionPresentation(for: workingWorker).kind == .working
                && fixture.store.attentionPresentation(for: questionWorker).kind == .needsUser
                && fixture.store.attentionPresentation(for: staleUnverifiedWorker).kind == .unverifiedWork
        }))

        // Advance past the 213s launch peek window without expanding the Lead's drawer.
        let afterPeek = Date.now.addingTimeInterval(500)
        let crown = try #require(HolyRosterSections(store: fixture.store, layout: .lead, now: afterPeek).sections.first)
        #expect(crown.headerCount == 7, "1 Lead + 6 total workers stably counted")
        #expect(Set(crown.childIDs) == [workingWorker.id, questionWorker.id, issueWorker.id],
                "Actively working, waiting-on-user, and issue workers stay visible; expired unverifiedWork and finished/idle workers auto-hide")
        #expect(!crown.childIDs.contains(finishedUnreadWorker.id))
        #expect(!crown.childIDs.contains(quietIdleWorker.id))
        #expect(!crown.childIDs.contains(staleUnverifiedWorker.id))

        // Explicitly clicking the open chevron collapses even currently non-idle workers until a newer event arrives.
        let openDrawer = try #require(crown.drawers[lead.id])
        #expect(openDrawer.isOpen)
        fixture.store.toggleWorkerDrawer(openDrawer)
        let manuallyCollapsed = try #require(HolyRosterSections(store: fixture.store, layout: .lead, now: afterPeek).sections.first)
        #expect(manuallyCollapsed.childIDs.isEmpty, "Manual chevron collapse always tucks current rows away")
        #expect(manuallyCollapsed.drawers[lead.id]?.isOpen == false)

        // A newer event after manual collapse re-surfaces only the worker with new activity.
        try await Task.sleep(for: .milliseconds(20))
        let revBeforeWake = fixture.store.rosterGroupingRevision
        try quietIdleWorker.report(.working, hoursAgo: 0)
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > revBeforeWake }))
        let afterWake = try #require(HolyRosterSections(store: fixture.store, layout: .lead, now: afterPeek).sections.first)
        #expect(afterWake.childIDs == [quietIdleWorker.id])

        // Transitioning that working worker to finished/idle tucks it back into the drawer automatically.
        let revBeforeFinish = fixture.store.rosterGroupingRevision
        try quietIdleWorker.report(.finished, hoursAgo: 0)
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > revBeforeFinish }))
        let afterFinish = try #require(HolyRosterSections(store: fixture.store, layout: .lead, now: afterPeek).sections.first)
        #expect(!afterFinish.childIDs.contains(quietIdleWorker.id))
    }

    @Test func rosterAutoFitWidthExpandsToLongestSessionRowWithinBounds() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)

        let shortShell = make.session("zsh", runtime: .shell)
        fixture.apply([shortShell], selected: shortShell.id)
        let shortWidth = HolyRosterWidthEstimator.idealWidth(store: fixture.store, layout: .lead)
        #expect(shortWidth >= HolyWorkspaceLayout.rosterAutoFitMinWidth)

        let longLead = make.session("Acme Supply Intelligence Hub") {
            $0.isLead = true
            $0.isFocused = true
            $0.workingDirectory = "/repo/acme-supply-intelligence-hub"
        }
        let workers = (0..<14).map { idx in
            make.session("Acme Supply Intelligence Hub") {
                $0.note = String(format: "mn-%06x", idx + 1)
                $0.workingDirectory = "/repo/acme-supply-intelligence-hub/.dev/worktrees/w-\(idx)"
            }
        }
        fixture.apply([longLead] + workers, selected: longLead.id)
        let fittedWidth = HolyRosterWidthEstimator.idealWidth(store: fixture.store, layout: .lead)
        #expect(fittedWidth > 360, "Fits full 'Acme Supply Intelligence Hub' Lead row + ★ + LEAD + ▾ 14 + age + menu without truncation")
        #expect(fittedWidth > shortWidth + 70)
        #expect(fittedWidth <= HolyWorkspaceLayout.rosterAutoFitMaxWidth)

        let huge = make.session(String(repeating: "VeryLongEnterpriseRepositoryName", count: 6))
        fixture.apply([huge], selected: huge.id)
        let cappedWidth = HolyRosterWidthEstimator.idealWidth(store: fixture.store, layout: .lead)
        #expect(cappedWidth == HolyWorkspaceLayout.rosterAutoFitMaxWidth)
    }

    @Test func crownNestsWorktreesUnderNewestLeadAndKeepsHostBoundaries() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let old = make.session("Old lead") { $0.isLead = true; $0.workingDirectory = "/repo" }
        let lead = make.session("New lead") { $0.isLead = true; $0.workingDirectory = "/repo" }
        let worker = make.session("worker") {
            $0.note = "mn-123456"
            $0.workingDirectory = "/repo/.dev/worktrees/manna-mn-123456/src"
        }
        let otherHost = make.session("remote") {
            $0.note = "mn-234567"
            $0.workingDirectory = "/repo"
            $0.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        }
        let solo = make.session("standalone")
        fixture.apply([old, lead, worker, otherHost, solo], selected: solo.id)
        let expired = Date.now.addingTimeInterval(214)
        let sections = HolyRosterSections(store: fixture.store, layout: .lead, now: expired).sections
        let crown = try #require(sections.first)
        #expect(crown.drawers[old.id] == nil)
        #expect(crown.drawers[lead.id]?.workers.map(\.id) == [worker.id])
        #expect(!crown.sessions.contains { $0.id == worker.id })
        #expect(crown.headerCount == 3, "Leads & Workers count includes collapsed drawer workers stably")
        #expect(sections[1].title == "Unassigned Workers")
        #expect(sections[1].sessions.map(\.id) == [otherHost.id])
        let drawer = try #require(crown.drawers[lead.id])
        fixture.store.toggleWorkerDrawer(drawer)
        let expanded = HolyRosterSections(store: fixture.store, layout: .lead, now: expired).sections[0]
        #expect(expanded.headerCount == 3, "Expanding a drawer never jumps the Leads & Workers count")
        let index = try #require(expanded.sessions.firstIndex { $0.id == lead.id })
        #expect(expanded.sessions[index + 1].id == worker.id)
        #expect(expanded.childIDs == [worker.id])
        fixture.store.toggleWorkerDrawer(try #require(expanded.drawers[lead.id]))
        fixture.apply([old, lead, worker, otherHost, solo], selected: worker.id)
        let selected = HolyRosterSections(store: fixture.store, layout: .lead, now: expired).sections[0]
        #expect(selected.childIDs == [worker.id], "selected workers stay visible after manual collapse")
        #expect(HolyRosterSections.canonicalRepoRoot("/repo/.dev/worktrees/another-lane/src/") == "/repo")
        #expect(HolyRosterSections.canonicalRepoRoot("/repo/.dev/worktrees/manna-mn-123456-suffix") == "/repo")
    }

    @Test func groupingFollowsDiscoveredDirectoryAndAssignmentWithoutALayoutToggle() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let root = fixture.directory.path
        let lead = make.session("Lead") { $0.isLead = true; $0.workingDirectory = root }
        let worker = make.session("Worker", note: "mn-123456")
        fixture.apply([lead, worker], selected: nil)
        #expect(HolyRosterSections(store: fixture.store, layout: .lead).sections[0].drawers.isEmpty)

        let beforeDirectory = fixture.store.rosterGroupingRevision
        var discovered = worker.record.launchSpec
        discovered.workingDirectory = root
        #expect(worker.applyDiscoveredLaunchMetadata(from: discovered, refreshGitSnapshot: false))
        #expect(worker.observedWorkingDirectory == root)
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > beforeDirectory }))
        #expect(HolyRosterSections(store: fixture.store, layout: .lead).sections[0]
            .drawers[lead.id]?.workers.map(\.id) == [worker.id])

        let beforeNote = fixture.store.rosterGroupingRevision
        worker.setNote("standalone work")
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > beforeNote }))
        let sections = HolyRosterSections(store: fixture.store, layout: .lead).sections
        #expect(sections[0].drawers.isEmpty)
        #expect(sections.last?.id == "lead.standalone.claude")
        #expect(sections.last?.sessions.map(\.id) == [worker.id])
    }

    @Test func asynchronousGitRootMovesAnInsertedWorkerUnderItsLead() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        // Exercise the actual asynchronous git completion, not a test-only setter.
        let root = fixture.directory.resolvingSymlinksInPath()
        let child = root.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "--quiet", root.path]
        try git.run()
        git.waitUntilExit()
        try #require(git.terminationStatus == 0)
        let make = try SessionMaker(fixture: fixture)
        let lead = make.session("Lead") { $0.isLead = true; $0.workingDirectory = root.path }
        let worker = make.session("Worker") { $0.note = "mn-123456"; $0.workingDirectory = child.path }
        fixture.apply([lead, worker], selected: nil)
        #expect(worker.gitSnapshot == nil)
        #expect(HolyRosterSections(store: fixture.store, layout: .lead).sections[0].drawers.isEmpty)
        let before = fixture.store.rosterGroupingRevision
        worker.refreshDerivedState(forceGitRefresh: true)
        // Git uses /private/var while Foundation resolves it to /var on macOS.
        // Compare both paths using the same filesystem normalization.
        let grouped = await holyHostsWait(for: .seconds(20), until: {
            worker.gitSnapshot.map { URL(fileURLWithPath: $0.repositoryRoot).resolvingSymlinksInPath().path } == root.path
                && fixture.store.rosterGroupingRevision > before
                && HolyRosterSections(store: fixture.store, layout: .lead).sections[0]
                    .drawers[lead.id]?.workers.map(\.id) == [worker.id]
        })
        #expect(grouped, "Git root: \(String(describing: worker.gitSnapshot?.repositoryRoot)); directory: \(String(describing: worker.workingDirectory)); revision: \(before) -> \(fixture.store.rosterGroupingRevision); owner: \(String(describing: fixture.owner(of: worker)))")
    }

    @Test func untaggedWorkersFollowTheNewestLeadAndNeverTheSelection() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let first = make.session("First") { $0.isLead = true; $0.workingDirectory = "/repo" }
        let second = make.session("Second") { $0.isLead = true; $0.workingDirectory = "/repo" }
        let worker = make.session("Worker") { $0.note = "mn-123456"; $0.workingDirectory = "/repo" }
        try first.report(.finished, hoursAgo: 2)
        try second.report(.finished, hoursAgo: 1)
        fixture.apply([first, second, worker], selected: worker.id)
        #expect(fixture.owner(of: worker) == second.id)
        let quiet = fixture.store.rosterGroupingRevision
        first.setNote("Any row update advances activityAt")
        try await Task.sleep(for: .milliseconds(150))
        #expect(first.activityAt > second.activityAt)
        #expect(fixture.owner(of: worker) == second.id)
        #expect(fixture.store.rosterGroupingRevision == quiet)
        let before = fixture.store.rosterGroupingRevision
        try first.report(.working, hoursAgo: 0)
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > before }))
        #expect(fixture.owner(of: worker) == first.id)
        fixture.store.selectedSessionID = second.id
        #expect(fixture.owner(of: worker) == first.id, "Selecting a quieter Lead moves nobody")
        fixture.store.paneLayout = .init(kind: .splitRight, sessionIDs: [second.id, worker.id])
        #expect(fixture.owner(of: worker) == first.id, "Showing a quieter Lead in a pane moves nobody")
    }

    // MARK: Parent Lead (mn-03fc34)

    @Test(arguments: ["claude", "codex", "gemini", "opencode", "droid", "cursor", "amp"])
    func stationParentageSurvivesNativeConversationRotation(source: String) throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let runtimes: [String: HolySessionRuntime] = [
            "claude": .claude, "codex": .codex, "gemini": .antigravity,
            "opencode": .opencode, "droid": .droid, "cursor": .cursor, "amp": .amp
        ]
        let lead = make.session("Lead", identity: UUID().uuidString.lowercased()) {
            $0.runtime = runtimes[source]!
            $0.isLead = true; $0.workingDirectory = "/lead-repo"
            $0.tmux = .init(socketName: " holy ", sessionName: "holy-lead-station", createIfMissing: false)
        }
        let token = HolyLeadParentage.token(for: lead)
        #expect(token == "tmux:holy:holy-lead-station")
        let worker = make.session("Worker") {
            $0.note = "mn-123456"; $0.workingDirectory = "/worker-repo"; $0.parentLead = token
        }
        fixture.apply([lead, worker], selected: worker.id)
        // Cross-repository ownership proves this is a station match, not the
        // retired-token repository handoff accidentally rescuing the worker.
        for _ in 0..<4 {
            let identity = UUID().uuidString.lowercased()
            #expect(lead.captureHarnessSessionIdentity(from: try HolyAgentStateEnvelope(
                source: source, lifecycle: .idle, occurredAt: .now,
                eventToken: UUID().uuidString.lowercased(), sessionID: identity
            )))
            #expect(lead.harnessSessionID == identity)
            #expect(HolyLeadParentage.token(for: lead) == token)
            #expect(fixture.owner(of: worker) == lead.id)
            #expect(fixture.unassigned.isEmpty)
        }
    }

    @Test func stationTokensValidateWireLimitsAndPreserveCase() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        func lead(socket: String?, name: String?, identity: String? = "claude-aaaaaaaaaaaa1111") -> HolySession {
            make.session("Lead", identity: identity) {
                $0.isLead = true
                $0.tmux = .init(socketName: socket, sessionName: name, createIfMissing: false)
            }
        }
        for socket in [nil, "", "  ", "holy"] as [String?] {
            #expect(HolyLeadParentage.stationToken(for: lead(socket: socket, name: "lead")) == "tmux:holy:lead")
        }
        let named = lead(socket: "holy", name: "Lead-aaaaaaaaaaaa1111")
        #expect(HolyLeadParentage.matches("tmux:holy:Lead-aaaaaaaaaaaa1111", lead: named))
        #expect(!HolyLeadParentage.matches("tmux:holy:lead-aaaaaaaaaaaa1111", lead: named))
        #expect(!HolyLeadParentage.matches("TMUX:holy:Lead-aaaaaaaaaaaa1111", lead: named))
        #expect(!HolyLeadParentage.matches("tmux:other:Lead-aaaaaaaaaaaa1111", lead: named))
        #expect(HolyLeadParentage.matches("claude-aaaaaaaaaaaa1111", lead: named))
        #expect(HolyLeadParentage.matches(named.id.uuidString.uppercased(), lead: named))
        let atLimit = lead(socket: "holy", name: String(repeating: "s", count: 118))
        #expect(HolyLeadParentage.stationToken(for: atLimit)?.utf8.count == 128)
        let invalidStations = [
            lead(socket: "/tmp/custom.sock", name: "lead"),
            lead(socket: "holy", name: String(repeating: "s", count: 119)),
            lead(socket: "holy", name: "invalid/name"),
            lead(socket: "holy", name: " ")
        ]
        for session in invalidStations {
            #expect(HolyLeadParentage.stationToken(for: session) == nil)
            #expect(HolyLeadParentage.token(for: session) == session.harnessSessionID)
            #expect(HolyTmuxSessionMetadataCodec.isValidParentLead(HolyLeadParentage.token(for: session)))
        }
        let noIdentity = lead(socket: "/tmp/custom.sock", name: "lead", identity: "invalid identity")
        #expect(HolyLeadParentage.token(for: noIdentity) == noIdentity.id.uuidString.lowercased())
        #expect(HolyTmuxSessionMetadataCodec.isValidParentLead(HolyLeadParentage.token(for: noIdentity)))
    }

    @Test func sharedConversationResolvesRepositoryBeforeHostAndRejectsAmbiguity() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let identity = "58fbbcdc-545b-4e53-a8ee-b44668ec94b7"
        func lead(_ root: String, socket: String) -> HolySession {
            make.session("Lead", identity: identity) {
                $0.isLead = true; $0.workingDirectory = root
                $0.tmux = .init(socketName: socket, sessionName: "lead", createIfMissing: false)
            }
        }
        let first = lead("/first", socket: "first")
        let second = lead("/second", socket: "second")
        let workers = ["/first", "/second"].map { root in
            make.session("Worker") {
                $0.note = "mn-123456"; $0.workingDirectory = root + "/.dev/worktrees/worker"
                $0.parentLead = identity
            }
        }
        let parentage = HolyLeadParentage([first, second] + workers)
        #expect(parentage.workersByLead[first.id]?.map(\.id) == [workers[0].id])
        #expect(parentage.workersByLead[second.id]?.map(\.id) == [workers[1].id])
        #expect(parentage.launchToken(appointedLead: identity, boardRoot: "/first", remoteHost: nil)
                == HolyLeadParentage.token(for: first))
        let twin = lead("/first", socket: "twin")
        try twin.report(.idle, hoursAgo: 5)
        let ambiguous = HolyLeadParentage([first, second, twin] + workers)
        #expect(ambiguous.unassignedWorkers.map(\.id) == [workers[0].id],
                "An exact but ambiguous live token cannot use retired-token inheritance")
        #expect(ambiguous.workersByLead[second.id]?.map(\.id) == [workers[1].id])
    }

    @Test func retiredTokensUseOnlyTheRepositorySoleActiveLead() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        func lead(_ title: String) -> HolySession {
            make.session(title) { $0.isLead = true; $0.workingDirectory = "/repo" }
        }
        func worker(_ token: String, root: String = "/repo") -> HolySession {
            make.session("Worker") {
                $0.note = "mn-123456"; $0.parentLead = token; $0.workingDirectory = root
            }
        }
        let active = lead("Active"), quiet = lead("Quiet"), sibling = lead("Sibling")
        try quiet.report(.idle, hoursAgo: 5)
        let retired = worker("retired-conversation"), retiredStation = worker("tmux:holy:retired-lead")
        let explicitNone = worker("NoNe"), elsewhere = worker("retired-conversation", root: "/elsewhere")
        let workers = [retired, explicitNone, retiredStation, elsewhere]
        for leads in [[active], [active, quiet], [quiet]] {
            let result = HolyLeadParentage(workers + leads)
            #expect(result.workersByLead[leads[0].id]?.map(\.id) == [retired.id, retiredStation.id])
            #expect(result.unassignedWorkers.map(\.id) == [explicitNone.id, elsewhere.id])
        }
        #expect(HolyLeadParentage([active, sibling] + workers).unassignedWorkers.map(\.id) == workers.map(\.id))
        try sibling.report(.idle, hoursAgo: 4)
        #expect(HolyLeadParentage([quiet, sibling, retired]).unassignedWorkers.map(\.id) == [retired.id])

        // Existing workers make a quiet sibling active. Resolve them before
        // retired workers, independent of session order, without stealing.
        let held = worker(HolyLeadParentage.token(for: quiet))
        for sessions in [[retired, active, quiet, held], [held, quiet, active, retired]] {
            let result = HolyLeadParentage(sessions)
            #expect(result.unassignedWorkers.map(\.id) == [retired.id])
            #expect(result.workersByLead[quiet.id]?.map(\.id) == [held.id])
        }
        try quiet.report(.needsUser, hoursAgo: 4)
        #expect(HolyLeadParentage([active, quiet, retired]).unassignedWorkers.map(\.id) == [retired.id])
    }

    @Test func liveAmbiguousParentsElsewhereNeverBecomeRetiredRepositoryHandoffs() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let local = make.session("Local") { $0.isLead = true; $0.workingDirectory = "/repo" }
        let remote = ["first", "second"].map { host in
            make.session("Remote", identity: "same-conversation") {
                $0.isLead = true; $0.workingDirectory = "/elsewhere"
                $0.transport = .init(kind: .ssh, hostLabel: host, sshDestination: host)
            }
        }
        let worker = make.session("Worker") {
            $0.note = "mn-123456"; $0.workingDirectory = "/repo"; $0.parentLead = "same-conversation"
        }
        #expect(HolyLeadParentage([local, worker] + remote).unassignedWorkers.map(\.id) == [worker.id])
        #expect(HolyLeadParentage([local, worker, remote[0]]).workersByLead[remote[0].id]?.map(\.id) == [worker.id])
        #expect(HolyLeadParentage([local, worker]).workersByLead[local.id]?.map(\.id) == [worker.id])
    }

    @Test func fourLeadsInOneRepositoryEachKeepTheirOwnWorkers() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let leads = (1...4).map { number in
            make.session("Lead \(number)", identity: "claude-00000000000\(number)aaaa") {
                $0.isLead = true; $0.workingDirectory = "/Custom-Coding/holy-ghostty"
            }
        }
        // Its shell sits in the folder above every repository.
        let umbrella = make.session("Umbrella", identity: "58fbbcdc-545b-4e53-a8ee-b44668ec94b7") {
            $0.isLead = true; $0.workingDirectory = "/Custom-Coding"
        }
        func worker(_ item: String, parent: String?) -> HolySession {
            make.session("Worker \(item)") {
                $0.note = item; $0.parentLead = parent
                $0.workingDirectory = "/Custom-Coding/holy-ghostty/.dev/worktrees/manna-\(item)"
            }
        }
        let ofFirst = worker("mn-aaaaa1", parent: leads[0].harnessSessionID)
        let ofSecond = worker("mn-aaaaa2", parent: leads[1].id.uuidString.lowercased())
        let ofUmbrella = worker("mn-123456", parent: "antigravity-58fbbcdc545b4e53")
        let chosenNone = worker("mn-aaaaa3", parent: "none")
        let workers = [ofFirst, ofSecond, ofUmbrella, chosenNone]
        func expectOwners(_ first: UUID?, _ comment: Comment) {
            #expect(fixture.owner(of: ofFirst) == first, comment)
            #expect(fixture.owner(of: ofSecond) == leads[1].id, comment)
            #expect(fixture.owner(of: ofUmbrella) == umbrella.id, comment)
            #expect(fixture.owner(of: chosenNone) == nil, comment)
            let drawers = fixture.drawers
            #expect(drawers[leads[2].id] == nil && drawers[leads[3].id] == nil, comment)
        }
        fixture.apply(leads + [umbrella] + workers, selected: nil)
        expectOwners(leads[0].id, "at rest")
        #expect(fixture.unassigned == [chosenNone.id])
        for lead in leads + [umbrella] {
            fixture.store.handleRosterSelect(lead.id)
            expectOwners(leads[0].id, "after clicking a Lead")
        }

        fixture.apply(Array(leads.dropFirst()) + [umbrella] + workers, selected: leads[1].id)
        expectOwners(nil, "after Lead 1 is gone")
        #expect(Set(fixture.unassigned) == [ofFirst.id, chosenNone.id], "No sibling Lead inherits its worker")
    }

    @Test func aLeadOwnsTheWorkerItSpawnedInAnotherRepository() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let holy = make.session("Holy Ghostty", identity: "antigravity-58fbbcdc545b4e53") {
            $0.isLead = true; $0.workingDirectory = "/Custom-Coding/holy-ghostty"
        }
        let agentDo = make.session("Agent Do", identity: "claude-aaaaaaaaaaaa1111") {
            $0.isLead = true; $0.workingDirectory = "/Custom-Coding/agent-do"
        }
        let worker = make.session("Agent Do") {
            $0.note = "mn-dace0f"; $0.parentLead = "antigravity-58fbbcdc545b4e53"
            $0.workingDirectory = "/Custom-Coding/agent-do/.dev/worktrees/manna-mn-dace0f"
        }
        // The worker's own repository has a Lead at work, and it is selected.
        try holy.report(.idle, hoursAgo: 3)
        try agentDo.report(.working, hoursAgo: 0)
        fixture.apply([agentDo, holy, worker], selected: agentDo.id)
        #expect(fixture.owner(of: worker) == holy.id)
        #expect(fixture.drawers[agentDo.id] == nil)
        #expect(HolySessionRosterOrdering.primaryTitle(for: worker) == "Agent Do")
        let choices = HolyRosterSections(store: fixture.store, layout: .lead).parentage.choices(for: worker)
        #expect(choices.map(\.title) == ["Agent Do", "Holy Ghostty"], "Its own repository first, then every other Lead")
        #expect(choices.map(\.isCurrent) == [false, true])
        fixture.store.setParentLead(choices[0].token, for: worker.id)
        #expect(fixture.owner(of: worker) == agentDo.id)
        fixture.store.setParentLead(choices[1].token, for: worker.id)
        #expect(fixture.owner(of: worker) == holy.id, "The operator can move a worker across repositories")
    }

    @Test func aParentLeadIsMatchedOnItsOwnHostFirstAndNeverGuessed() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let studio = HolySessionTransportSpec(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        func lead(_ title: String, _ identity: String, _ transport: HolySessionTransportSpec = .local) -> HolySession {
            make.session(title, identity: identity) { $0.isLead = true; $0.workingDirectory = "/repo"; $0.transport = transport }
        }
        func worker(_ parent: String, _ transport: HolySessionTransportSpec = .local) -> HolySession {
            make.session("Worker") {
                $0.note = "mn-123456"; $0.workingDirectory = "/repo"; $0.parentLead = parent; $0.transport = transport
            }
        }
        func owner(_ worker: HolySession, among leads: [HolySession]) -> UUID? {
            HolyLeadParentage(leads + [worker]).workersByLead.first { !$0.value.isEmpty }?.key
        }
        let here = lead("Here", "58fbbcdc-545b-4e53-a8ee-b44668ec94b7")
        let there = lead("There", "antigravity-58fbbcdc545b4e53", studio)
        for token in ["session-58fbbcdc545b", "antigravity-58fbbcdc545b4e53", "58FBBCDC-545B-4E53-A8EE-B44668EC94B7"] {
            #expect(owner(worker(token), among: [here, there]) == here.id)
            #expect(owner(worker(token, studio), among: [here, there]) == there.id)
            #expect(owner(worker(token, studio), among: [here]) == here.id, "A Lead may run its workers on another host")
        }
        let twin = lead("Twin", "58fbbcdc-545b-4e53-a8ee-b44668ec94b7")
        #expect(owner(worker("session-58fbbcdc545b"), among: [here, twin]) == nil, "Two matches name nobody")
        let open = lead("Open", "ses_d8613e73effe43hu5aPKhDjRe5")
        #expect(owner(worker("ses_d8613e73effe43hu5aPKhDjRe5"), among: [here, open]) == open.id)
        #expect(owner(worker(open.id.uuidString), among: [here, open]) == open.id)
        #expect(owner(worker("None"), among: [open]) == nil)
        #expect(HolyLeadParentage.token(for: open) == "ses_d8613e73effe43hu5aPKhDjRe5")
        let anonymous = make.session("Anonymous") { $0.isLead = true }
        #expect(HolyLeadParentage.token(for: anonymous) == anonymous.id.uuidString.lowercased())
    }

    @Test func boardLaunchesNameTheAppointedLeadThenTheOnlyLeadInUse() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        func lead(_ identity: String, _ directory: String = "/repo", idleHours: Double = 0) throws -> HolySession {
            let lead = make.session(identity, identity: identity) { $0.isLead = true; $0.workingDirectory = directory }
            try lead.report(.finished, hoursAgo: idleHours)
            return lead
        }
        func token(_ sessions: [HolySession], appointed: String? = nil, host: String? = nil) -> String? {
            HolyLeadParentage(sessions).launchToken(appointedLead: appointed, boardRoot: "/repo", remoteHost: host)
        }
        let one = try lead("claude-aaaaaaaaaaaa1111")
        let two = try lead("claude-bbbbbbbbbbbb2222")
        let quiet = try lead("claude-cccccccccccc3333", idleHours: 3)
        let umbrella = try lead("58fbbcdc-545b-4e53-a8ee-b44668ec94b7", "/")
        #expect(token([]) == nil, "No Lead leaves the worker untagged")
        #expect(token([umbrella]) == nil)
        #expect(token([one], host: "studio") == nil, "A Lead on another host does not own this board")
        #expect(token([one]) == "claude-aaaaaaaaaaaa1111")
        #expect(token([quiet]) == "claude-cccccccccccc3333", "The only Lead owns the launch however quiet")
        #expect(token([one, quiet]) == "claude-aaaaaaaaaaaa1111")
        #expect(token([one, two]) == "none", "Two Leads in use is the operator's choice")
        #expect(token([one, two, umbrella], appointed: "antigravity-58fbbcdc545b4e53") == "58fbbcdc-545b-4e53-a8ee-b44668ec94b7")
        #expect(token([one], appointed: "antigravity-58fbbcdc545b4e53") == "claude-aaaaaaaaaaaa1111",
                "An appointed Lead with no live row does not hold the launch")
        let busy = make.session("Busy") {
            $0.note = "mn-123456"; $0.workingDirectory = "/repo"; $0.parentLead = "claude-cccccccccccc3333"
        }
        #expect(token([one, quiet, busy]) == "none", "A quiet Lead that still has workers is in use")
        let sleeping = try lead("claude-dddddddddddd4444", idleHours: 4)
        #expect(token([quiet, sleeping]) == "none", "Two quiet Leads are still a guess")
        let longTurn = try lead("claude-eeeeeeeeeeee5555", idleHours: 5)
        try longTurn.report(.needsUser, hoursAgo: 4)
        #expect(token([one, longTurn]) == "none", "A Lead waiting on the operator is in use")
    }

    @Test func assignToLeadMovesTheWorkerShowsItAndOffersEveryLead() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        func lead(_ title: String, _ identity: String, _ directory: String, note: String? = nil) -> HolySession {
            make.session(title, identity: identity) { $0.isLead = true; $0.workingDirectory = directory; $0.note = note }
        }
        let far = lead("Agent Do", "claude-aaaaaaaaaaaa1111", "/other")
        let plain = lead("Holy Ghostty", "claude-bbbbbbbbbbbb2222", "/repo")
        let noted = lead("Holy Ghostty", "claude-cccccccccccc3333", "/repo", note: "newest\n lane")
        let worker = make.session("Worker") {
            $0.note = "mn-123456"; $0.workingDirectory = "/repo"; $0.parentLead = "claude-bbbbbbbbbbbb2222"
        }
        let solo = make.session("Solo")
        fixture.apply([far, plain, noted, worker, solo], selected: solo.id)
        func choices() -> [HolyLeadParentage.Choice] {
            HolyRosterSections(store: fixture.store, layout: .lead).parentage.choices(for: worker)
        }
        #expect(choices().last?.title == "Agent Do", "Leads of the worker's own repository come first")
        #expect(Set(choices().map(\.title)) == ["Holy Ghostty", "Holy Ghostty · newest lane", "Agent Do"])
        #expect(choices().filter(\.isCurrent).map(\.token) == ["claude-bbbbbbbbbbbb2222"])
        for row in [solo, plain] {
            #expect(HolyRosterSections(store: fixture.store, layout: .classic).parentage.choices(for: row).isEmpty)
        }

        // AppKit holds a menu item's target weakly, as it does the real row's.
        var coordinator = HolyRowActionMenuCoordinator(actions: [])
        func menu() throws -> NSMenu {
            let action = try #require(HolyRowMenuAction.assignToLead(choices()) { fixture.store.setParentLead($0, for: worker.id) })
            coordinator = HolyRowActionMenuCoordinator(actions: [action])
            return coordinator.makeMenu()
        }
        func choose(_ title: String) throws {
            let submenu = try #require(try menu().item(withTitle: "Assign to Lead")?.submenu)
            let item = try #require(submenu.item(withTitle: title))
            _ = try #require(item.target as? NSObject).perform(item.action, with: item)
        }
        func checked() throws -> [String] {
            try #require(try menu().item(withTitle: "Assign to Lead")?.submenu).items.filter { $0.state == .on }.map(\.title)
        }
        #expect(HolyRowMenuAction.assignToLead([]) { _ in } == nil)
        #expect(try checked() == ["Holy Ghostty"])
        // The launch peek is spent and the operator closed the target drawer.
        let drawer = HolyLeadWorkerDrawer(leadID: noted.id, workers: [], isOpen: true, needsUser: false)
        fixture.store.toggleWorkerDrawer(drawer)
        #expect(!fixture.store.workerDrawers.launchPeeks(worker.id, under: noted.id, at: .now))

        let before = fixture.store.rosterGroupingRevision
        try choose("Holy Ghostty · newest lane")
        #expect(worker.parentLead == "claude-cccccccccccc3333")
        #expect(worker.record.launchSpec.parentLeadUpdatedAtMilliseconds != nil)
        #expect(fixture.owner(of: worker) == noted.id)
        #expect(fixture.drawers[noted.id]?.isOpen == true, "The move is visible where it landed")
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > before }))
        #expect(try checked() == ["Holy Ghostty · newest lane"])

        let stamp = try #require(worker.record.launchSpec.parentLeadUpdatedAtMilliseconds)
        try choose("Unassigned")
        #expect(worker.parentLead == "none")
        #expect(try #require(worker.record.launchSpec.parentLeadUpdatedAtMilliseconds) > stamp)
        #expect(fixture.unassigned == [worker.id], "Unassigned never falls back to the repository")
        #expect(try checked() == ["Unassigned"])
        worker.setParentLead("not a token")
        #expect(worker.parentLead == "none")
    }

    @Test func arrivingParentageAndLeadIdentityRegroupWithoutALayoutToggle() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let lead = make.session("Lead") { $0.runtime = .claude; $0.isLead = true; $0.workingDirectory = "/elsewhere" }
        let worker = make.session("Worker") { $0.note = "mn-123456"; $0.workingDirectory = "/repo" }
        fixture.apply([lead, worker], selected: nil)
        #expect(fixture.unassigned == [worker.id])
        let identity = "58fbbcdc-545b-4e53-a8ee-b44668ec94b7"
        var before = fixture.store.rosterGroupingRevision
        #expect(worker.applyDiscoveredLaunchMetadata(
            from: worker.record.launchSpec,
            synchronizedMetadata: HolyTmuxSessionMetadataCodec.decodeSnapshot(
                encodedNote: "", noteUpdatedAt: "", todayPin: "", todayPinUpdatedAt: "",
                parentLead: identity, parentLeadUpdatedAt: "100"
            ), refreshGitSnapshot: false
        ))
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > before }))
        #expect(fixture.unassigned == [worker.id], "The Lead has not named itself yet")
        before = fixture.store.rosterGroupingRevision
        #expect(lead.captureHarnessSessionIdentity(from: try HolyAgentStateEnvelope(
            source: "claude", lifecycle: .idle, occurredAt: .now, eventToken: "identity", sessionID: identity
        )))
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > before }))
        #expect(fixture.owner(of: worker) == lead.id)
    }

    @Test func groupingTracksPinRuntimeRenameAndLeadRole() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let session = make.session("Original", runtime: .shell)
        fixture.apply([session], selected: nil)
        #expect(HolyRosterSections(store: fixture.store, layout: .lead).sections.map(\.id) == ["lead.standalone.shell"])
        var revision = fixture.store.rosterGroupingRevision
        session.setFocused(true)
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > revision }))
        #expect(HolyRosterSections(store: fixture.store, layout: .focus).sections[0].id == "focus.today")
        revision = fixture.store.rosterGroupingRevision
        var discovered = session.record.launchSpec
        discovered.runtime = .codex
        #expect(session.applyDiscoveredLaunchMetadata(from: discovered, refreshGitSnapshot: false))
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > revision }))
        #expect(HolyRosterSections(store: fixture.store, layout: .classic).sections[0].id == "runtime.codex")
        #expect(HolyRosterSections(store: fixture.store, layout: .lead).sections.map(\.id) == ["lead.standalone.codex"])
        revision = fixture.store.rosterGroupingRevision
        session.rename(to: "Renamed")
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > revision }))
        #expect(HolySessionRosterOrdering.primaryTitle(for: session) == "Renamed")
        revision = fixture.store.rosterGroupingRevision
        session.setLead(true)
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > revision }))
        #expect(HolyRosterSections(store: fixture.store, layout: .lead).sections[0].id == "lead.leads")
    }

    @Test func workerActivityAndTitleFramesDoNotInvalidateTheWorkspace() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let worker = make.session("Worker", note: "mn-123456")
        fixture.apply([worker], selected: nil)
        worker.surfaceView.setTitle("✢ Task summary")
        try await Task.sleep(for: .milliseconds(200))
        worker.refreshDerivedState(forceGitRefresh: false)
        try await Task.sleep(for: .milliseconds(150))
        let revision = fixture.store.rosterGroupingRevision
        let activity = worker.activityAt
        var changes = 0
        let observer = fixture.store.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        for frame in "✳✶✻✽" {
            worker.surfaceView.setTitle("\(frame) Task summary")
            // Non-structural metadata advances activity and emits session changes.
            worker.setNote("mn-123456 progress \(frame)")
            #expect(await holyHostsWait(until: { worker.surfaceView.title == "\(frame) Task summary" }))
            worker.refreshDerivedState(forceGitRefresh: false)
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(worker.activityAt > activity)
        #expect(fixture.store.rosterGroupingRevision == revision)
        #expect(changes == 0, "Worker activity must not publish even a single full-workspace invalidation")
    }

    @Test func removedAndReplacedSessionsCannotDriveGrouping() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let old = make.session("Old")
        fixture.apply([old], selected: nil)
        let replacement = HolySession(record: old.record, app: make.app, environment: fixture.viewers.environment)
        old.setNote("mn-123456") // Queue a mutation just before replacement.
        fixture.apply([replacement], selected: nil)
        try await Task.sleep(for: .milliseconds(150))
        let revision = fixture.store.rosterGroupingRevision
        old.setLead(true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(fixture.store.rosterGroupingRevision == revision)
        replacement.setNote("mn-234567")
        #expect(await holyHostsWait(until: { fixture.store.rosterGroupingRevision > revision }))
        fixture.apply([], selected: nil)
        let cleared = fixture.store.rosterGroupingRevision
        replacement.setLead(true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(fixture.store.rosterGroupingRevision == cleared)
    }

    // MARK: Footer

    @Test func paneLayoutMenuReflectsCurrentLayoutAndInvokesEveryOption() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let sessions = (0..<4).map { make.session("Pane \($0)") }
        fixture.apply(sessions, selected: sessions[0].id)
        let layouts: [HolyPaneLayoutKind] = [.single, .splitRight, .splitDown, .triple, .quad]
        let titles = ["Single Pane", "Split Right", "Split Down", "Triple Pane", "Quad Grid"]

        // The store derives layout from occupied slots, so restore four panes
        // before each choice after a smaller layout has removed trailing slots.
        for index in [0, 1, 2, 3, 4, 0] {
            for (slot, session) in sessions.enumerated() {
                fixture.store.assignSession(session.id, toSlot: slot + 1)
            }
            let menu = HolyRosterFooterControls.makePaneLayoutMenu(store: fixture.store)
            #expect(menu.items.map(\.title) == titles)
            #expect(menu.items.allSatisfy { $0.image == nil && $0.isEnabled })
            #expect(menu.items.map(\.state) == layouts.map {
                $0 == fixture.store.visiblePaneLayoutKind ? .on : .off
            })
            menu.performActionForItem(at: index)
            #expect(fixture.store.visiblePaneLayoutKind == layouts[index])
            #expect(fixture.store.sessions.map(\.id) == sessions.map(\.id))
            let refreshed = HolyRosterFooterControls.makePaneLayoutMenu(store: fixture.store)
            #expect(refreshed.items.map(\.state) == layouts.map { $0 == layouts[index] ? .on : .off })
        }
    }

    @Test func rosterLayoutMenuPersistsEveryChoiceAndReflectsCurrentLayout() throws {
        let suite = "HolyRosterLeadLayoutTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let options = HolyRosterLayout.allCases
        let titles = ["By Agent", "Triage", "Pinned Today", "Leads & Workers"]
        for raw in [nil, "invalid"] + options.map(\.rawValue) as [String?] {
            defaults.set(raw, forKey: HolyRosterLayout.defaultsKey)
            let current = HolyRosterLayout(rawValue: raw ?? "") ?? .classic
            let menu = HolyRosterLayoutSwitcher.makeRosterLayoutMenu(defaults: defaults)
            #expect(menu.items.map(\.title) == titles)
            #expect(menu.items.map(\.toolTip) == options.map { Optional($0.helpText) })
            #expect(menu.items.allSatisfy { $0.image == nil && $0.isEnabled })
            #expect(menu.items.map(\.state) == options.map { $0 == current ? .on : .off })
            for (index, option) in options.enumerated() {
                menu.performActionForItem(at: index)
                #expect(defaults.string(forKey: HolyRosterLayout.defaultsKey) == option.rawValue)
                let refreshed = HolyRosterLayoutSwitcher.makeRosterLayoutMenu(defaults: defaults)
                #expect(refreshed.items.map(\.state) == options.map { $0 == option ? .on : .off })
            }
        }
    }

    @Test func sessionCountsUseEnglishWordsAndNumericHundreds() {
        let examples = [
            0: "zero sessions", 1: "one session", 12: "twelve sessions", 20: "twenty sessions",
            21: "twenty-one sessions", 66: "sixty-six sessions", 77: "seventy-seven sessions",
            99: "ninety-nine sessions", 100: "100 sessions", 101: "101 sessions"
        ]
        for (count, expected) in examples {
            #expect(HolyRosterFooterControls.formattedSessionCount(count) == expected)
        }
    }

    @Test(arguments: [77, 100])
    func footerCentersCountAtDefaultWidthAndStacksWithoutClipping(count: Int) throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let make = try SessionMaker(fixture: fixture)
        let sessions = (0..<count).map { make.session("S\($0)") }
        fixture.apply(sessions, selected: sessions[0].id)

        let inner = HolyWorkspaceLayout.rosterDefaultWidth - 2 * HolyRosterFooterControls.horizontalInset
        #expect(inner == 252)
        let row = fittingSize(HolyRosterFooterControls(store: fixture.store, arrangement: .row))
        let stacked = fittingSize(HolyRosterFooterControls(store: fixture.store, arrangement: .stacked))
        #expect(row.width <= inner, "Bookend row is \(row.width)pt; the default rail offers \(inner)pt")
        #expect(row.height == 24)
        #expect(stacked.height > row.height)

        let atDefault = proposedSize(HolyRosterFooterControls(store: fixture.store), width: inner)
        #expect(atDefault.height == row.height, "Footer wrapped at \(inner)pt: \(atDefault)")
        #expect(atDefault.width == inner)

        let narrow = HolyWorkspaceLayout.rosterMinWidth - 2 * HolyRosterFooterControls.horizontalInset
        #expect(narrow == 160)
        #expect(stacked.width <= narrow, "Stacked footer is \(stacked.width)pt; the narrowest rail offers \(narrow)pt")
        let atMin = proposedSize(HolyRosterFooterControls(store: fixture.store), width: narrow)
        #expect(atMin.height == stacked.height)
        #expect(atMin.width == narrow)
    }

    private func fittingSize<V: View>(_ view: V) -> CGSize {
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    private func proposedSize<V: View>(_ view: V, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}

@MainActor
private struct SessionMaker {
    let fixture: HolyHostsStoreFixture
    let app: ghostty_app_t

    init(fixture: HolyHostsStoreFixture) throws {
        self.fixture = fixture
        app = try #require(fixture.host.ghostty.app)
    }

    func session(
        _ title: String, identity: String? = nil,
        configure: (inout HolySessionLaunchSpec) -> Void
    ) -> HolySession {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
        spec.runtime = .claude
        configure(&spec)
        return HolySession(record: HolySessionRecord(launchSpec: spec, harnessSessionID: identity),
                           app: app, environment: fixture.viewers.environment)
    }

    func session(
        _ title: String,
        runtime: HolySessionRuntime = .claude,
        note: String? = nil,
        objective: String? = nil,
        isLead: Bool? = nil,
        tmuxName: String? = nil
    ) -> HolySession {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
        spec.runtime = runtime
        spec.workingDirectory = "/Users/fixture/Projects/\(title)"
        spec.note = note
        spec.objective = objective
        spec.isLead = isLead
        if let tmuxName {
            spec.tmux = .init(socketName: fixture.socket, sessionName: tmuxName, createIfMissing: false)
        }
        return HolySession(record: HolySessionRecord(launchSpec: spec), app: app, environment: fixture.viewers.environment)
    }
}

private extension HolySession {
    /// What the agent's own hook would publish for this row.
    func report(_ lifecycle: HolyAgentLifecycleState, hoursAgo: Double) throws {
        #expect(applyAgentStateEnvelope(try HolyAgentStateEnvelope(
            source: "claude", lifecycle: lifecycle, occurredAt: .now.addingTimeInterval(-hoursAgo * 3_600),
            eventToken: UUID().uuidString.lowercased(), sessionID: harnessSessionID
        )))
    }
}

@MainActor
private extension HolyHostsStoreFixture {
    func apply(_ sessions: [HolySession], selected: UUID?) {
        store.applySessionStoreStateForTesting(.init(
            sessions: sessions,
            savedTemplates: [],
            archivedSessions: [],
            selectedSessionID: selected,
            selectedArchivedSessionID: nil
        ))
    }
    /// What the Crown draws, read from its own sections.
    var drawers: [UUID: HolyLeadWorkerDrawer] {
        HolyRosterSections(store: store, layout: .lead).sections.first { $0.id == "lead.leads" }?.drawers ?? [:]
    }

    var unassigned: [UUID] {
        HolyRosterSections(store: store, layout: .lead).sections.first { $0.id == "lead.workers" }?.sessions.map(\.id) ?? []
    }

    func owner(of worker: HolySession) -> UUID? {
        drawers.first { $0.value.workers.contains { $0.id == worker.id } }?.key
    }
}
