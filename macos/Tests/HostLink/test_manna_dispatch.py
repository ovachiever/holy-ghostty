"""Host Link executes only the canonical read-only dispatch planner."""
import json
import os
from pathlib import Path
import tempfile
import unittest

from test_agent import AgentProcess, agent
from test_operations import operation_result


class MannaDispatchTests(unittest.TestCase):
    def test_remote_plan_preserves_argv_cwd_and_reply_without_launching(self):
        with tempfile.TemporaryDirectory(prefix="holy-dispatch-plan-") as folder:
            root = Path(folder)
            binary = root / ".local/bin/agent-do"
            binary.parent.mkdir(parents=True)
            binary.write_text("#!/usr/bin/python3\nimport json,os,sys\nprint(json.dumps({'argv':sys.argv[1:], 'cwd':os.getcwd()}))\n")
            binary.chmod(0o700)
            helper = AgentProcess(environment=dict(os.environ, HOME=folder,
                                                  PATH=str(binary.parent) + ":" + os.environ.get("PATH", "/usr/bin:/bin")))
            try:
                args = dict(dispatch_item="mn-a1b2c3", directory=folder, runtime="codex",
                            model="model'$(touch forbidden)", level="high", isolation="worktree")
                result = operation_result(helper, 1, "worker.preflight", args)
                self.assertEqual(result["exit_code"], "0")
                payload = json.loads(result["stdout"])
                self.assertEqual(payload["argv"], ["manna", "dispatch", "mn-a1b2c3", "--plan-only", "--json",
                    "--runtime", "codex", "--model", args["model"], "--level", "high", "--isolation", "worktree"])
                self.assertEqual(Path(payload["cwd"]).resolve(), root.resolve())
                self.assertFalse((root / "forbidden").exists())
                self.assertFalse((root / ".dev").exists())
            finally:
                helper.close()

    def test_invalid_requests_cannot_turn_plan_into_dispatch(self):
        base = dict(dispatch_item="mn-a1b2c3", directory="/repo", runtime="codex", model="", level="high", isolation="worktree")
        for extra in ({"dispatch_item": "--ready"}, {"directory": "relative"}, {"level": "all"},
                      {"runtime": "shell"}, {"isolation": "other"}, {"execute": "true"}):
            with self.subTest(extra=extra), self.assertRaises(agent.LinkError):
                agent.Operation.worker_dispatch_command(dict(base, **extra))
