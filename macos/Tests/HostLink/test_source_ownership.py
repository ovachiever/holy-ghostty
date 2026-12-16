"""Hosts and monitoring share one route owner with no legacy SSH fallback."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3]
REMOTE = ROOT / "macos/Sources/HolyGhostty/Remote"


class SourceOwnershipTests(unittest.TestCase):
    def test_only_the_control_owner_and_pane_transport_can_construct_ssh(self):
        sources = ROOT / "macos/Sources/HolyGhostty"
        permitted = {"Remote/HostLink/HolyHostLinkProcess.swift", "Remote/PanePool/HolySSHPanePool.swift"}
        for path in sources.rglob("*.swift"):
            if str(path.relative_to(sources)) not in permitted:
                text = path.read_text()
                self.assertNotIn('"/usr/bin/ssh"', text, str(path))
            text = path.read_text()
            for obsolete in ("HolySSHTransportManager", "HolySSHAdmission", "HolySSHControlOperation",
                             "HolySSHFailureDiagnosis", "remoteDiscoveryForTesting", "friendlySSHErrorForTesting"):
                self.assertNotIn(obsolete, text, str(path))

    def test_pane_start_is_paced_before_pty_creation_and_has_no_fixed_lane_fallback(self):
        session = (ROOT / "macos/Sources/HolyGhostty/Session/HolySession.swift").read_text()
        self.assertIn("startImmediately: !shouldDefer && !queuePane", session)
        self.assertIn("launches.enqueue(", session)
        builder = (ROOT / "macos/Sources/HolyGhostty/Tmux/HolyTmuxCommandBuilder.swift").read_text()
        self.assertIn("panePool: HolySSHPanePool = .shared", builder)
        self.assertIn("panePool.command(", builder)
        for legacy in ("remoteLaunchWrapper", "HolySSHTransportManager", "surfaceChannelsPerHost"):
            self.assertNotIn(legacy, builder)

    def test_remote_create_is_durable_and_foreground_retry_has_no_bootstrap(self):
        adapter = (REMOTE / "HolyHostLinkOperationsAdapter.swift").read_text()
        create = adapter.split("    static func create(", 1)[1].split("    /// Workspace", 1)[0]
        self.assertIn("restoringArchive: Bool = false", create)
        self.assertLess(create.index("try requirePersisted(record, includingArchived: restoringArchive)"),
                        create.index("return try await mutate("))
        attach = (REMOTE / "HostLink/holy_host_attach.py").read_text()
        for forbidden in ("new-session", "set-option", "journal_main", "send-keys"):
            self.assertNotIn(forbidden, attach)
        supervisor = (ROOT / "macos/Sources/HolyGhostty/Supervisor/HolySessionSupervisor.swift").read_text()
        repair = supervisor.split("    func reattach(", 1)[1].split("    func archive(", 1)[0]
        self.assertIn("record.launchSpec.initialInput = nil", repair)

    def test_p4_migrated_consumers_cannot_construct_control_ssh(self):
        sources = ROOT / "macos/Sources/HolyGhostty"
        for name in ("Board/HolyMannaBoardClient.swift", "Board/HolyMannaBoardWorker.swift",
                     "Archive/HolyArchiveRemoteQuery.swift", "Tmux/HolyTmuxSessionMetadata.swift",
                     "Remote/HolyRemoteAgentStateBridgeService.swift", "Remote/HolyRemoteTmuxDiscoveryService.swift",
                     "Tmux/HolyTmuxLifecycleService.swift", "Workspace/HolyWorkspaceStore.swift",
                     "Git/HolyGitClient.swift", "Inbox/HolyGitHubInboxSource.swift"):
            path = sources / name
            text = path.read_text()
            for legacy in ("HolySSHTransportManager", '"/usr/bin/ssh"', "sshArguments"):
                self.assertNotIn(legacy, text, name)

    def test_remote_hosts_uses_one_owned_adapter_without_legacy_fallback(self):
        source = (REMOTE / "HolyRemoteTmuxDiscoveryService.swift").read_text()
        entry = source.split("    func discoverHostsSessions(", 1)[1].split("    private func discoverHostsInventory(", 1)[0]
        self.assertEqual(entry.count("HolyHostLinkHostsAdapter.shared.discover("), 1)
        self.assertIn("inspectedSessions(result, host: host", entry)
        self.assertIn("await onProgress(details, progress)", entry)
        for legacy in ("acquireControl", "runSSH", "runRemote", "controlCommand", "catch"):
            self.assertNotIn(legacy, entry)
        self.assertIn("runLocalDiscovery", entry)

    def test_transport_launch_is_central_and_cannot_manage_pane_masters(self):
        files = list((REMOTE / "HostLink").glob("*.swift")) + [REMOTE / "HolyHostLinkHostsAdapter.swift"]
        registry = (REMOTE / "HostLink/HolyHostLinkRegistry.swift").read_text()
        self.assertIn("try .ssh(destination: $0)", registry)
        self.assertIn("static let routes = HolyHostLinkRegistry()", (REMOTE / "HolyHostLinkHostsAdapter.swift").read_text())
        for path in files:
            source = path.read_text()
            for pane_api in ("HolySSHTransportManager", "HolySSHAdmissionController", '"-O"', "kill-server", "kill-session"):
                self.assertNotIn(pane_api, source, path.name)

    def test_monitor_uses_shared_link_and_producer_journal_remains(self):
        source = (ROOT / "macos/Sources/HolyGhostty/AgentState/HolyTmuxAgentStateMonitor.swift").read_text()
        self.assertIn("HolyHostLinkHostsAdapter.monitor(endpoint:", source)
        self.assertNotIn("HolySSHTransportManager", source)
        self.assertNotIn("/usr/bin/ssh", source)
        self.assertIn("case .local:", source)
        bridge = (ROOT / "macos/Sources/HolyGhostty/AgentState/HolyAgentStateBridge.swift").read_text()
        self.assertIn("HolyHostStateMirror.script", bridge)
        mirror = (ROOT / "macos/Sources/HolyGhostty/AgentState/HolyHostStateMirror.swift").read_text()
        self.assertIn("HolyHostLinkLaunch.journalSource()", mirror)
        helper = (REMOTE / "HostLink/holy_host_agent.py").read_text()
        self.assertIn("journal_sync(rows, self.restore", helper)

    def test_sync_and_remote_supervisor_have_no_independent_ssh_probe(self):
        source = (ROOT / "macos/Sources/HolyGhostty/Workspace/HolyWorkspaceStore.swift").read_text()
        sync = source.split("    func convergeRoster(reason:", 1)[1].split("    private func applyConvergeActions(", 1)[0]
        self.assertIn("HolyHostLinkHostsAdapter.shared.evidence(host:", sync)
        self.assertIn("HolySessionSupervisor.remotePresence(", sync)
        self.assertIn("routes.isCurrent(", sync)
        self.assertNotIn("discoverSessionsThrowing(", sync)
        self.assertNotIn("lastDiscoveredAt =", sync)
        supervisor = (ROOT / "macos/Sources/HolyGhostty/Supervisor/HolySessionSupervisor.swift").read_text()
        for legacy in ("HolySSHTransportManager", "/usr/bin/ssh", "remoteSessionListResult"):
            self.assertNotIn(legacy, supervisor)

    def test_remote_restore_waits_before_starting_io_or_writing_metadata(self):
        session = (ROOT / "macos/Sources/HolyGhostty/Session/HolySession.swift").read_text()
        # A deferred or queued session is built with no surface configuration,
        # so nothing starts I/O. The configuration now comes through the
        # session's environment; the conditional in front of it is the same.
        self.assertIn("shouldDefer || queuePane ? nil : environment.surfaceConfiguration(", session)
        # A queued pane renders its command only inside its opening permit.
        start = session.split("    private func enqueuePaneAttachment(", 1)[1].split("\n    }", 1)[0]
        self.assertIn("self.surfaceView.startTerminalIO(app,", start)
        self.assertIn("baseConfig: self.environment.surfaceConfiguration(", start)
        # Production still renders the tmux and Host Link commands: the
        # environment's production value is the only place the builder is
        # asked for a surface configuration, and it is every session's default.
        production = session.split("    static var production: HolySessionEnvironment {", 1)[1].split("\n    }", 1)[0]
        self.assertIn(
            "HolyTmuxCommandBuilder.surfaceConfiguration(for: launchSpec, viewerID: viewerID, panePool: panePool)",
            production)
        self.assertEqual(session.count("HolyTmuxCommandBuilder.surfaceConfiguration("), 1)
        self.assertIn("environment: HolySessionEnvironment = .production", session)
        supervisor = (ROOT / "macos/Sources/HolyGhostty/Supervisor/HolySessionSupervisor.swift").read_text()
        self.assertIn("sessionEnvironment: HolySessionEnvironment = .production", supervisor)
        for function in ("requestTmuxModelLabel(", "requestTmuxSessionMetadataSync("):
            body = session.split("    private func " + function, 1)[1]
            self.assertIn("guard !awaitsRemoteObservation else { return }", body.split("\n    }", 1)[0])
        surface = (ROOT / "macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift").read_text()
        self.assertLess(surface.index("guard startImmediately else { return }"), surface.index("ghostty_surface_new(app"))


if __name__ == "__main__":
    unittest.main()
