"""Hosts and monitoring share one route owner with no legacy SSH fallback."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3]
REMOTE = ROOT / "macos/Sources/HolyGhostty/Remote"


class SourceOwnershipTests(unittest.TestCase):
    def test_remote_hosts_uses_one_owned_adapter_without_legacy_fallback(self):
        source = (REMOTE / "HolyRemoteTmuxDiscoveryService.swift").read_text()
        entry = source.split("    func discoverHostsSessions(", 1)[1].split("    private func discoverHostsInventory(", 1)[0]
        self.assertEqual(entry.count("HolyHostLinkHostsAdapter.shared.refresh("), 1)
        self.assertIn("return try await HolyHostLinkHostsAdapter.shared.refresh(", entry)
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


if __name__ == "__main__":
    unittest.main()
