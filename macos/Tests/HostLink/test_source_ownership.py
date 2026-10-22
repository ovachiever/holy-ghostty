"""Migration gate: only remote Hosts has moved in P1; no hidden SSH fallback."""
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
        launches = [path.name for path in files if "HolyHostLinkLaunch.ssh(" in path.read_text()]
        self.assertEqual(launches, ["HolyHostLinkHostsAdapter.swift"])
        for path in files:
            source = path.read_text()
            for pane_api in ("HolySSHTransportManager", "HolySSHAdmissionController", '"-O"', "kill-server", "kill-session"):
                self.assertNotIn(pane_api, source, path.name)


if __name__ == "__main__":
    unittest.main()
