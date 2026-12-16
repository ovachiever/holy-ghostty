import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from native_runtime_probe import OwnedRPC, ProbeError, isolated_environment, optional_binary


class NativeRuntimeProbeTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="holy-native-probe-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.environment = isolated_environment(self.root)

    def test_optional_binary_discovery_and_explicit_missing_override(self):
        executable = self.root / "agy"
        executable.write_text("#!/bin/sh\nexit 0\n")
        executable.chmod(0o755)
        self.assertEqual(optional_binary("agy", {"PATH": str(self.root)}, self.root), str(executable))
        self.assertIsNone(optional_binary("agy", {"PATH": str(self.root), "HOLY_TEST_AGY": str(self.root / "missing")}, self.root))
        self.assertIsNone(optional_binary("agy", {"PATH": ""}, self.root))
        local = self.root / ".local/bin"
        local.mkdir(parents=True)
        (local / "agy").symlink_to(executable)
        self.assertEqual(optional_binary("agy", {"PATH": ""}, self.root), str(executable))
        executable.chmod(0o644)
        self.assertIsNone(optional_binary("agy", {"PATH": ""}, self.root))

    def test_missing_agy_skips_before_signed_state_or_process_creation(self):
        import antigravity_signed_proof
        import terminal_binding_probe
        import native_worker_fixture
        import native_return_journey
        for module in (antigravity_signed_proof, terminal_binding_probe):
            with patch.object(module, "optional_binary", return_value=None), patch.object(module, "signed_fixture") as signed:
                result = (module.run(None, self.root) if module is antigravity_signed_proof
                          else module.run("antigravity", self.root))
                self.assertIn("skipped", result)
                self.assertEqual(result["model_turns_started"], 0)
                signed.assert_not_called()
        with patch.object(native_return_journey, "optional_binary", return_value=None), patch.object(native_return_journey, "signed_fixture") as signed:
            result = native_return_journey.run(self.root, self.root / "unused")
            self.assertIn("skipped", result)
            self.assertEqual(result["model_turns_started"], 0)
            signed.assert_not_called()
        with patch.object(native_worker_fixture, "optional_binary", return_value=None), patch.object(native_worker_fixture, "NativeBoard") as board:
            with self.assertRaises(unittest.SkipTest):
                native_worker_fixture.NativeWorker("antigravity", self.root, {})
            board.assert_not_called()

    def server(self, body, **options):
        # Synthetic protocol peers only. These cases validate the probe, not
        # a provider's native capabilities or the production delivery journal.
        script = "import json,sys,time\nrequest=json.loads(sys.stdin.readline())\n" + body
        rpc = OwnedRPC([sys.executable, "-c", script], self.root,
                       self.environment, **options)
        self.addCleanup(rpc.close)
        return rpc

    def test_environment_does_not_inherit_credentials_or_worker_identity(self):
        with patch.dict(os.environ, {"OPENAI_API_KEY": "fixture-only", "CODEX_THREAD_ID": "foreign",
                                     "TMUX": "foreign", "MANNA_SESSION_TOKEN": "foreign",
                                     "AGENT_DO_COORD_SESSION": "foreign"}):
            environment = isolated_environment(self.root)
        for name in ("OPENAI_API_KEY", "CODEX_THREAD_ID", "TMUX", "MANNA_SESSION_TOKEN", "AGENT_DO_COORD_SESSION"):
            self.assertNotIn(name, environment)
        self.assertTrue(Path(environment["HOME"]).is_relative_to(self.root))
        self.assertTrue(Path(environment["CODEX_HOME"]).is_relative_to(self.root))

    def test_fragmented_frames_and_notifications_preserve_request_identity(self):
        rpc = self.server('print(json.dumps({"method":"ready","params":{}}),flush=True)\n'
                          'result=json.dumps({"id":request["id"],"result":{"version":1}})+"\\n"\n'
                          'for char in result:\n sys.stdout.write(char); sys.stdout.flush()\n'
                          'time.sleep(3)\n')
        self.assertEqual(rpc.request("initialize", {})["result"], {"version": 1})
        self.assertEqual(len(rpc.notifications), 1)

    def test_wrong_request_cannot_be_accepted_as_a_receipt(self):
        rpc = self.server('print(json.dumps({"id":44,"result":{}}),flush=True)\ntime.sleep(3)\n')
        with self.assertRaisesRegex(ProbeError, "outstanding request"):
            rpc.request("initialize", {})

    def test_callback_is_not_answered_or_executed(self):
        rpc = self.server('print(json.dumps({"id":2,"method":"item/tool/call","params":{}}),flush=True)\ntime.sleep(3)\n')
        with self.assertRaisesRegex(ProbeError, "no effect executed"):
            rpc.request("initialize", {})

    def test_no_session_or_turn_can_start_in_discovery(self):
        rpc = self.server('time.sleep(3)\n')
        for method in ("thread/start", "turn/start", "session/new", "session/load", "authenticate"):
            with self.assertRaisesRegex(ProbeError, "discovery forbids"):
                rpc.request(method, {})

    def test_failure_response_is_retained_not_success(self):
        rpc = self.server('print(json.dumps({"id":request["id"],"error":{"code":-32000,"message":"Authentication required"}}),flush=True)\ntime.sleep(3)\n')
        self.assertEqual(rpc.request("initialize", {})["error"]["code"], -32000)

    def test_eof_before_acknowledgment_is_failure(self):
        rpc = self.server('pass\n')
        with self.assertRaisesRegex(ProbeError, "closed before response"):
            rpc.request("initialize", {})

    def test_monitor_timeout_is_not_a_completed_effect(self):
        rpc = self.server('time.sleep(3)\n', timeout=0.05)
        with self.assertRaisesRegex(ProbeError, "timed out"):
            rpc.request("initialize", {})
        rpc.close()
        self.assertIsNotNone(rpc.process.returncode)

    def test_non_json_and_conflicting_response_are_rejected(self):
        for body in ('print("not-json",flush=True)\n',
                     'print(json.dumps({"id":request["id"],"result":{},"error":{}}),flush=True)\n'):
            rpc = self.server(body + 'time.sleep(3)\n')
            with self.assertRaises(ProbeError):
                rpc.request("initialize", {})

    def test_output_is_bounded_even_without_newline(self):
        rpc = self.server('sys.stdout.write("x"*2048);sys.stdout.flush();time.sleep(3)\n', byte_limit=1024)
        with self.assertRaisesRegex(ProbeError, "byte limit"):
            rpc.request("initialize", {})

    def test_stop_reaps_only_owned_child_and_preserves_sibling(self):
        sibling = subprocess.Popen([sys.executable, "-c", "import time;time.sleep(30)"],
                                   cwd=self.root, env=self.environment)
        self.addCleanup(lambda: (sibling.terminate(), sibling.wait(timeout=3)))
        rpc = self.server('time.sleep(30)\n')
        rpc.close()
        self.assertIsNotNone(rpc.process.returncode)
        self.assertIsNone(sibling.poll())


if __name__ == "__main__":
    unittest.main()
