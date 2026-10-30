import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from test_agent import AgentProcess, TmuxFixture, agent


def operation_result(helper, number, op, args, budget=5000):
    helper.send("request", request_id=str(number), op=op, args=args, budget_ms=budget)
    raw, parts = bytearray(), 0
    while True:
        frame, _ = helper.frame()
        if frame.get("request_id") != str(number):
            continue
        if frame["kind"] == "error":
            raise agent.LinkError(frame["code"], frame["stage"])
        if frame["kind"] == "result_part":
            assert frame["index"] == str(parts)
            raw.extend(base64.b64decode(frame["data"], validate=True))
            parts += 1
        if frame["kind"] == "result_end":
            assert frame["parts"] == str(parts) and frame["bytes"] == str(len(raw))
            assert frame["sha256"] == hashlib.sha256(raw).hexdigest()
            return json.loads(raw)


class OperationTests(unittest.TestCase):
    def test_real_git_round_trips_paths_and_origin_as_data(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-'$()-") as folder:
            root = Path(folder)
            subprocess.run(["/usr/bin/git", "init", "-q", str(root)], check=True)
            origin = "git@github.com:team/a;$(touch forbidden).git"
            subprocess.run(["/usr/bin/git", "-C", str(root), "remote", "add", "origin", origin], check=True)
            (root / "file\nwith\ttabs").write_text("untracked")
            helper = AgentProcess()
            try:
                reply = operation_result(helper, 1, "git.snapshot", {"directory": str(root)})
                self.assertEqual(os.path.realpath(reply["worktree"]), os.path.realpath(folder))
                self.assertIn("??", reply["status"])
                self.assertEqual(operation_result(helper, 2, "repo.origin", {"directory": str(root)})["origin"], origin)
                self.assertFalse((root / "forbidden").exists())
                self.assertEqual(operation_result(helper, 3, "worker.preflight", {"directory": str(root)})["exists"], "true")
                self.assertEqual(operation_result(helper, 4, "worker.preflight", {"directory": str(root / "missing")})["exists"], "false")
            finally:
                helper.close()

    def test_worker_search_preserves_all_version_manager_locations(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-home-") as folder:
            home = Path(folder)
            tool = home / ".nvm/versions/node/v22.16.0/bin/codex"
            tool.parent.mkdir(parents=True)
            (home / ".nvm/versions/node/v24.19.0/bin").mkdir(parents=True)
            tool.write_text("#!/bin/sh\nexit 0\n")
            tool.chmod(0o700)
            # tmux remains on PATH; a unique local name is tested directly below.
            previous = os.environ.copy()
            try:
                os.environ["HOME"] = folder
                os.environ["PATH"] = "/usr/bin:/bin"
                self.assertEqual(agent.Operation.executable("codex"), str(tool))
                self.assertEqual(agent.Operation.executable("holy-p4-no-such-executable"), "")
                for location in (".volta/bin", ".bun/bin", ".opencode/bin", ".pyenv/shims", ".local/bin", ".npm-global/bin", ".npm/bin"):
                    with self.subTest(location=location):
                        path = home / location / "holy-test-executable"
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_text("#!/bin/sh\nexit 0\n")
                        path.chmod(0o700)
                        self.assertEqual(agent.Operation.executable("holy-test-executable"), str(path))
                        path.unlink()
            finally:
                os.environ.clear()
                os.environ.update(previous)

    def test_rejects_untyped_commands_and_option_injection(self):
        helper = AgentProcess()
        try:
            for number, op, args in [(1, "shell", {"command": "touch forbidden"}),
                                     (2, "git.snapshot", {"directory": "-C/tmp"}),
                                     (3, "worker.preflight", {"executable": "$(touch forbidden)"}),
                                     (4, "repo.origin", {"directory": "/", "command": "status"})]:
                with self.subTest(op=op, args=args), self.assertRaises(agent.LinkError):
                    operation_result(helper, number, op, args)
        finally:
            helper.close()

    def test_hung_read_cancels_without_starving_inventory_or_leaving_children(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-tools-") as folder:
            git = Path(folder) / "git"
            git.write_text("#!/bin/sh\ntrap '' TERM\nsleep 600 &\nwait\n")
            git.chmod(0o700)
            helper = AgentProcess(environment=dict(os.environ, PATH=folder + ":" + os.environ["PATH"]))
            try:
                helper.send("request", request_id="1", op="git.snapshot", args={"directory": folder}, budget_ms=30000)
                helper.until("accepted")
                frames = helper.inventory([fixture.name], number="2")
                self.assertEqual(frames[-1]["coverage"][0]["status"], "complete")
                helper.send("cancel", request_id="1")
                error = helper.until("error")
                self.assertEqual(error["code"], "canceled")
                counts = helper.until("heartbeat")["children"]
                self.assertEqual(counts["started"], counts["reaped"])
                self.assertEqual(counts["live"], "0")
                self.assertEqual(operation_result(helper, 3, "worker.preflight", {"directory": folder})["exists"], "true")
            finally:
                helper.close()
                fixture.close()


if __name__ == "__main__":
    unittest.main()
