"""Executed by HolyAntigravityLaunchTests through the quiet Xcode host.

Native admission boundary tests with owned stand-in executables. No provider
conversation, real auth, shared configuration or operator tmux socket is used.
These do not constitute native signed-in launch/resume acceptance.
"""

import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[2] / "Sources/HolyGhostty/Remote/HostLink"
spec = importlib.util.spec_from_file_location(
    "holy_agy", SOURCE / "holy_host_antigravity.py"
)
agy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agy)
CLEAR = [
    "MANNA_SESSION_ID",
    "MANNA_SESSION_TOKEN",
    "CODEX_THREAD_ID",
    "CLAUDE_THREAD_ID",
    "CLAUDE_SESSION_ID",
    "CLAUDE_AGENT_ID",
    "AGENT_DO_COORD_SESSION",
    "AGENT_DO_COORD_PID",
    "AGENT_DO_COORD_PID_START",
    "AGENT_DO_COORD_RUNTIME",
    "AGENT_DO_COORD_MODEL",
    "AGENT_DO_COORD_ANCHOR_NAMES",
    "CLAUDECODE",
    "ANTIGRAVITY_CONVERSATION_ID",
]
CONVERSATION = "67cd735b-91cb-4931-ad5b-f58e28774933"


class AntigravityAdmissionTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix="holy-agy-")
        self.root = Path(self.folder.name)
        self.project = self.root / "project"
        self.project.mkdir()
        self.install = self.root / "agent-do"
        self.state = self.root / ".agent-do"
        self.state.mkdir()
        (self.state / "install-path").write_text(str(self.install))
        self.write(
            self.install / "lib/launch-identity.json",
            json.dumps(
                {
                    "contract": "launch-identity/2",
                    "clear": [{"name": key} for key in CLEAR],
                }
            ),
        )
        self.binary = self.root / ".local/bin/agy"
        self.executable(
            self.binary,
            """import json, os, pathlib, sys
root = pathlib.Path(os.environ['HOME'])
if sys.argv[1:] == ['--help']:
    print('--conversation --settings --prompt-interactive --model --effort')
elif sys.argv[1:] == ['models']:
    sys.exit(1 if (root / 'auth-missing').exists() else 0)
else:
    (root / 'executed.json').write_text(json.dumps({'argv': sys.argv, 'environment': dict(os.environ)}))
""",
        )
        self.executable(
            self.install / "agent-do",
            """import hashlib, json, os, pathlib
path = pathlib.Path(__file__).parent / 'lib/launch-identity.json'
clear = [entry['name'] for entry in json.loads(path.read_text())['clear']]
digest = 'sha256:' + hashlib.sha256(path.read_bytes()).hexdigest()
if pathlib.Path(os.environ['HOME'], 'stale-binary').exists(): digest = 'sha256:stale'
ready = not any(key in os.environ for key in clear)
print(json.dumps({'contract': 'launch-preflight/1', 'ready': ready, 'launch_contract_digest': digest}))
""",
        )
        self.executable(
            self.install / "hooks/antigravity/agent-do-antigravity-register.py",
            """import json, os, pathlib
print(json.dumps({'contract': 'antigravity-hooks-status/1', 'ready': not pathlib.Path(os.environ['HOME'], 'hook-conflict').exists()}))
""",
        )
        self.env = {
            "HOME": str(self.root),
            "AGENT_DO_HOME": str(self.state),
            "PATH": os.path.dirname(sys.executable)
            + ":/opt/homebrew/bin:/usr/bin:/bin",
        }
        # Private configuration ancestry, not merely a substituted HOME.
        self.assertNotIn("Custom-Coding", str(self.root))
        self.environ = patch.dict(os.environ, self.env, clear=True)
        self.environ.start()

    def tearDown(self):
        self.environ.stop()
        self.folder.cleanup()

    def write(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def executable(self, path, body):
        self.write(path, "#!" + sys.executable + "\n" + body)
        path.chmod(0o700)

    def prepare(self, command="agy", env=None):
        return agy.agy_prepare(command, str(self.project), env or self.env)

    def refuses(self, code, command="agy"):
        with self.assertRaises(agy.AntigravityLaunchError) as caught:
            self.prepare(command)
        self.assertEqual(caught.exception.code, code)
        self.assertFalse((self.root / "executed.json").exists())

    def test_final_environment_clears_every_contract_variable_and_retains_native_permissions(
        self,
    ):
        self.write(
            self.root / ".gemini/antigravity-cli/settings.json",
            '{"permissions":{"deny":["command(rm)"]},"toolPermission":"request-review"}',
        )
        before = (self.root / ".gemini/antigravity-cli/settings.json").read_bytes()
        argv, env, clear = self.prepare(
            "agy --model claude-model --effort max",
            dict(self.env, **dict.fromkeys(CLEAR, "inherited")),
        )
        self.assertEqual(clear, CLEAR)
        self.assertFalse(set(CLEAR) & set(env))
        self.assertEqual(argv[0], str(self.binary))
        self.assertEqual(
            json.loads(argv[2]), {"agentMode": "", "enableTerminalSandbox": False, "altScreenMode": "always", "copyOnSelect": True}
        )
        self.assertEqual(argv[3:], ["--model", "claude-model", "--effort", "max"])
        self.assertEqual(
            (self.root / ".gemini/antigravity-cli/settings.json").read_bytes(), before
        )

    def test_different_execution_host_path_is_resolved_locally(self):
        remote = self.root / "remote/bin/agy"
        self.executable(remote, self.binary.read_text().split("\n", 1)[1])
        argv, clean, _ = self.prepare(
            shlex.quote(str(remote)), dict(self.env, PATH="/usr/bin:/bin:/usr/bin")
        )
        self.assertEqual(argv[0], str(remote))
        paths = clean["PATH"].split(os.pathsep)
        self.assertEqual(paths[:2], ["/usr/bin", "/bin"])
        self.assertIn(str(remote.parent), paths)
        self.assertIn(str(self.root / ".local/bin"), paths)
        self.assertEqual(len(paths), len(set(paths)))

    def test_exact_conversation_resume_requires_existing_native_database(self):
        command = "agy --conversation " + CONVERSATION
        self.refuses("conversation_missing", command)
        self.write(
            self.root
            / ".gemini/antigravity-cli/conversations"
            / (CONVERSATION + ".db"),
            "fixture",
        )
        argv, _, _ = self.prepare(command)
        self.assertEqual(argv[-2:], ["--conversation", CONVERSATION])
        self.refuses("conversation_ambiguous", command + " --resume " + CONVERSATION)
        self.refuses("conversation_ambiguous", "agy --conversation latest")

    def test_unknown_or_shell_flags_cannot_bypass_gate(self):
        for command in (
            "agy --continue",
            "agy --no-daemon",
            "agy --settings '{}'",
            "agy ; touch injected",
            "agy --sandbox",
            "agy --effort impossible",
            "agy --remote-agent server",
        ):
            self.refuses("invalid_arguments", command)
        self.refuses("sandbox_identity_unavailable", "agy --mode auto")
        self.refuses("invalid_executable", "gemini")

    def test_missing_binary_is_not_replaced_by_another_harness(self):
        self.refuses("runtime_missing", str(self.root / "absent/agy"))

    def test_missing_authentication_does_not_open_login(self):
        (self.root / "auth-missing").touch()
        self.refuses("authentication_required")

    def test_api_billing_route_is_refused_without_rewriting_settings(self):
        self.write(
            self.root / ".gemini/antigravity-cli/settings.json",
            '{"modelProvider":"gemini"}',
        )
        self.refuses("authentication_setup")

    def test_compiled_contract_must_match_current_host_contract(self):
        (self.root / "stale-binary").touch()
        self.refuses("identity_preflight_failed")

    def test_project_hook_conflict_blocks_before_runtime(self):
        (self.root / "hook-conflict").touch()
        self.refuses("hooks_not_ready")

    def test_enabled_inherited_and_plugin_mcp_is_refused(self):
        path = self.root / ".agents/plugins/example/mcp_config.json"
        self.write(path, '{"mcpServers":{"server":{"command":"never-run"}}}')
        self.refuses("mcp_enabled")
        self.write(
            path, '{"mcpServers":{"server":{"disabled":true,"command":"never-run"}}}'
        )
        self.prepare()
        self.write(path, '{"mcpServers":null}')
        self.refuses("mcp_enabled")
        self.write(path, "invalid")
        self.refuses("configuration_unreadable")

    def test_empty_native_configuration_is_admitted_without_rewriting_it(self):
        paths = [
            self.root / ".gemini/config/mcp_config.json",
            self.root / ".gemini/antigravity-cli/settings.json",
        ]
        for text in ("", " \n\t", "\ufeff \n"):
            with self.subTest(text=repr(text)):
                for path in paths:
                    self.write(path, text)
                self.prepare()
                for path in paths:
                    self.assertEqual(path.read_text(), text)
        for text in ("invalid", "[]", "null"):
            self.write(paths[1], text)
            self.refuses("configuration_unreadable")

    def test_empty_required_identity_contract_is_still_refused(self):
        for text in ("", " \n\t"):
            self.write(self.install / "lib/launch-identity.json", text)
            self.refuses("configuration_unreadable")

    def test_inherited_antigravity_daemon_vars_are_stripped_from_launch_and_server_clear_list(
        self,
    ):
        contaminated = dict(
            self.env,
            ANTIGRAVITY_LS_ADDRESS="localhost:51773",
            ANTIGRAVITY_CSRF_TOKEN="stale-csrf",
            ANTIGRAVITY_AGENT="1",
            ANTIGRAVITY_TRAJECTORY_ID="stale-traj",
            ANTIGRAVITY_FUTURE_VAR="stale-future",
        )
        _, clean, _ = agy.agy_prepare("agy", str(self.project), contaminated)
        for key in clean:
            self.assertFalse(key.startswith("ANTIGRAVITY_"), key)
        for name in (
            "ANTIGRAVITY_LS_ADDRESS",
            "ANTIGRAVITY_CSRF_TOKEN",
            "ANTIGRAVITY_AGENT",
        ):
            self.assertIn(name, agy.ANTIGRAVITY_DAEMON_VARS)

    def test_check_mode_falls_back_to_target_tmux_server_when_sshd_keychain_is_unavailable(
        self,
    ):
        fake_tmux = self.root / "bin/tmux"
        self.executable(
            fake_tmux,
            """import json, pathlib, sys
(pathlib.Path(%r) / 'tmux_probe.json').write_text(json.dumps(sys.argv[1:]))
if len(sys.argv) == 6 and sys.argv[1:5] == ['-N', '-L', 'holy', 'run-shell'] and '/usr/bin/env -i' in sys.argv[5]:
    print('HOLY_AGY_MODELS_EXIT=0')
    sys.exit(0)
sys.exit(1)
"""
            % str(self.root),
        )
        # Stand-in agy fails direct models outside tmux (simulating sshd security exit 36).
        self.write(self.root / "auth-missing", "1")
        env = dict(self.env, SSH_CONNECTION="1 2 3 4", CLAUDE_SESSION_ID="inherited")
        with patch.object(agy.sys, "platform", "darwin"):
            argv, _, _ = agy.agy_prepare(
                "agy",
                str(self.project),
                env,
                mode="check",
                tmux_path=str(fake_tmux),
                tmux_socket="holy",
            )
            self.assertEqual(argv[0], str(self.binary))
            recorded = json.loads((self.root / "tmux_probe.json").read_text())
            self.assertEqual(recorded[:4], ["-N", "-L", "holy", "run-shell"])
            self.assertNotIn("CLAUDE_SESSION_ID", recorded[4])
            self.assertNotIn("SSH_CONNECTION", recorded[4])
            self.assertIn("HOLY_AGY_MODELS_EXIT=%s", recorded[4])
            # Launch mode is already inside the pane and never masks a direct auth failure.
            with self.assertRaises(agy.AntigravityLaunchError) as launch_err:
                agy.agy_prepare(
                    "agy",
                    str(self.project),
                    env,
                    mode="launch",
                    tmux_path=str(fake_tmux),
                    tmux_socket="holy",
                )
            self.assertEqual(launch_err.exception.code, "authentication_required")
            # An absent selected socket can reach the existing Holy GUI server.
            argv, _, _ = agy.agy_prepare(
                "agy",
                str(self.project),
                env,
                mode="check",
                tmux_path=str(fake_tmux),
                tmux_socket="absent",
            )
            self.assertEqual(argv[0], str(self.binary))
            recorded = json.loads((self.root / "tmux_probe.json").read_text())
            self.assertEqual(recorded[:4], ["-N", "-L", "holy", "run-shell"])

    def test_tmux_resolution_prefers_explicit_then_path_then_standard_locations(self):
        for explicit, found, available, expected in (
            (
                "/selected/tmux",
                "/path/tmux",
                {"/selected/tmux", "/path/tmux"},
                "/selected/tmux",
            ),
            (
                None,
                "/path/tmux",
                {"/path/tmux", "/opt/homebrew/bin/tmux"},
                "/path/tmux",
            ),
            (
                None,
                None,
                {"/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"},
                "/opt/homebrew/bin/tmux",
            ),
            (None, None, {"/usr/local/bin/tmux"}, "/usr/local/bin/tmux"),
        ):
            with (
                self.subTest(expected=expected),
                patch.object(agy.shutil, "which", return_value=found),
                patch.object(
                    agy.os.path, "isfile", side_effect=lambda p: p in available
                ),
                patch.object(
                    agy.os, "access", side_effect=lambda p, mode: p in available
                ),
                patch.object(agy.os, "ttyname", return_value="/fixture/tty"),
                patch.object(
                    agy,
                    "agy_run",
                    return_value=types.SimpleNamespace(
                        returncode=0, stdout="42|/fixture/tty|" + str(os.getpid())
                    ),
                ) as run,
            ):
                agy.agy_clear_server(
                    dict(
                        self.env,
                        PATH="/usr/bin:/bin",
                        TMUX="/fixture/socket,42,0",
                        TMUX_PANE="%1",
                    ),
                    CLEAR,
                    explicit,
                )
                self.assertTrue(
                    all(
                        call.args[0][:3] == [expected, "-S", "/fixture/socket"]
                        for call in run.call_args_list
                    )
                )
                self.assertEqual(len(run.call_args_list), len(CLEAR) + 1)

    def test_native_executable_wins_over_stale_claude_metadata_and_prompt_words(self):
        text = (SOURCE / "holy_host_inspect.zsh").read_text()
        functions = text[
            text.index("runtime_from_executable() {") : text.index(
                "typeset -g process_table_loaded"
            )
        ]
        for configured, command, expected in [
            (
                "claude",
                "/host/bin/agy --prompt-interactive 'fix claude codex opencode'",
                "antigravity",
            ),
            ("shell", "python3 report.py claude", "shell"),
            ("shell", "/host/bin/codex --model claude", "codex"),
            ("shell", "gemini", "shell"),
            ("claude", "droid --model claude", "droid"),
            ("codex", "amp --model openai/codex", "amp"),
            ("shell", "exec '/host tools/cursor-agent' --resume abc", "cursor"),
            ("shell", "/Users/fixture/.local/share/cursor-agent/versions/build/agent", "cursor"),
            ("shell", "/usr/bin/agent --model anything", "shell"),
            ("shell", "agent", "shell"),
            ("shell", "echo droid cursor-agent amp", "shell"),
        ]:
            program = functions + '\ninferred_runtime "$@"\n'
            result = subprocess.run(
                ["/bin/zsh", "-c", program, "fixture", configured, "zsh", command],
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertEqual(result.stdout, expected)

    def test_host_link_admission_and_unknown_creation_reconcile_without_starting_another_worker(
        self,
    ):
        module = types.ModuleType("antigravity_host_fixture")
        exec(compile((SOURCE / "holy_host_identity.py").read_text(), "<host-identity>", "exec"), module.__dict__)
        exec(
            compile(
                (SOURCE / "holy_host_agent.py").read_text(), "<host-agent>", "exec"
            ),
            module.__dict__,
        )
        exec(
            compile(
                (SOURCE / "holy_host_create.py").read_text(), "<host-create>", "exec"
            ),
            module.__dict__,
        )
        for args in (
            {"executable": "agy"},
            {
                "runtime": "antigravity",
                "command": "agy",
                "directory": str(self.project),
            },
            {
                "runtime": "antigravity",
                "command": "agy",
                "directory": str(self.project),
                "socket": "holy",
            },
        ):
            module.Operation.validate(
                {"op": "worker.preflight", "args": args, "budget_ms": 60000},
                has_body="runtime" in args,
            )
        preflight_request = {
            "op": "worker.preflight",
            "args": {
                "runtime": "antigravity",
                "command": "agy",
                "directory": str(self.project),
            },
            "budget_ms": 60000,
            "body_bytes": "2",
            "body_sha256": hashlib.sha256(b"{}").hexdigest(),
        }
        upload = module.OperationUpload(preflight_request)
        upload.file.close()
        with self.assertRaises(module.LinkError) as unsupported:
            module.OperationUpload(
                {
                    "op": "worker.preflight",
                    "args": {"executable": "agy"},
                    "budget_ms": 60000,
                    "body_bytes": "2",
                    "body_sha256": hashlib.sha256(b"{}").hexdigest(),
                }
            )
        self.assertEqual(unsupported.exception.code, "unsupported_body")
        from test_agent import AgentProcess
        from test_operations import operation_result

        helper = AgentProcess(environment=dict(self.env))
        try:
            wire_preflight = operation_result(
                helper,
                2,
                "worker.preflight",
                {
                    "runtime": "antigravity",
                    "command": "agy",
                    "directory": str(self.project),
                    "socket": "holy",
                },
                budget=60000,
                body=b"{}",
            )
            self.assertTrue(
                json.loads(wire_preflight["readiness"])["ready"], wire_preflight
            )
        finally:
            helper.close()
        with self.assertRaises(module.LinkError):
            module.Operation.validate(
                {
                    "op": "worker.preflight",
                    "args": {"executable": "gemini"},
                    "budget_ms": 60000,
                }
            )
        payload = {
            key: ""
            for key in (
                "command",
                "initial_input",
                "directory",
                "title",
                "objective",
                "task_title",
                "task_source",
                "transport_target",
                "note",
                "note_stamp",
            )
        }
        payload.update(
            runtime="antigravity",
            command="agy",
            directory=str(self.project),
            journal_timeout_ms="5000",
            environment={},
        )
        body = json.dumps(payload).encode()
        self.assertEqual(module.creation_payload(body)["runtime"], "antigravity")
        creation = types.SimpleNamespace(
            request={"args": {"socket": "fixture", "name": "agy"}},
            collector=types.SimpleNamespace(tmux="/host tools/tmux", environment={}),
        )
        with (
            patch.object(
                module,
                "ANTIGRAVITY_PROGRAM",
                (SOURCE / "holy_host_antigravity.py").read_text(),
                create=True,
            ),
            patch.object(module, "JOURNAL_PROGRAM", "", create=True),
        ):
            script = shlex.split(
                module.creation_script(creation, payload, "operation", "digest")
            )[-1]
        self.assertIn(shlex.join(["--tmux", creation.collector.tmux]), script)
        operation = types.SimpleNamespace(
            request={
                "args": {
                    "uid": str(os.getuid()),
                    "host_boot_id": "fixture",
                    "original_operation_id": "original",
                },
                "body_sha256": hashlib.sha256(body).hexdigest(),
            },
            collector=types.SimpleNamespace(boot="fixture"),
            body=io.BytesIO(body),
        )
        with (
            patch.object(
                module,
                "creation_observation",
                side_effect=module.LinkError("creation_not_found", "reconciliation"),
            ),
            patch.object(module, "creation_dispatch") as dispatch,
        ):
            with self.assertRaises(module.LinkError) as unknown:
                module.host_session_create(operation, reconcile=True)
            self.assertEqual(unknown.exception.code, "outcome_unknown")
            dispatch.assert_not_called()

    def test_private_pane_clears_only_its_own_tmux_server_and_attach_does_not_relaunch(
        self,
    ):
        self.assert_private_pane_launch()

    def test_minimal_path_launch_keeps_tmux_and_child_tools_available(self):
        self.assert_private_pane_launch(minimal_path=True)

    def assert_private_pane_launch(self, minimal_path=False):
        tmux = shutil.which("tmux")
        self.assertIsNotNone(
            tmux, "tmux is required for the private socket acceptance fixture"
        )
        socket = self.root / "s"
        prefix = [tmux, "-S", str(socket)]

        def run(*args):
            return subprocess.run(
                prefix + list(args),
                env=self.env,
                check=True,
                capture_output=True,
                text=True,
            ).stdout

        try:
            run("-f", "/dev/null", "new-session", "-d", "-s", "owner", "sleep 60")
            for key in CLEAR:
                run("set-environment", "-g", key, "fixture-inherited")
            command = shlex.join(
                [
                    sys.executable,
                    str(SOURCE / "holy_host_antigravity.py"),
                    "launch",
                    "--command",
                    "agy",
                    "--directory",
                    str(self.project),
                ]
            )
            if minimal_path:
                command = (
                    "/usr/bin/env PATH=/usr/bin:/bin "
                    + command
                    + " --tmux "
                    + shlex.quote(tmux)
                )
            run("new-session", "-d", "-s", "agy", command + "; sleep 60")
            receipt = self.root / "executed.json"
            deadline = time.monotonic() + 15
            while not receipt.exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(receipt.exists(), run("capture-pane", "-p", "-t", "agy"))
            result = json.loads(receipt.read_text())
            self.assertFalse(set(CLEAR) & set(result["environment"]))
            paths = result["environment"]["PATH"].split(os.pathsep)
            self.assertIn(str(self.root / ".local/bin"), paths)
            self.assertIn(str(Path(tmux).parent), paths)
            self.assertEqual(len(paths), len(set(paths)))
            if minimal_path:
                self.assertEqual(paths[:2], ["/usr/bin", "/bin"])
            global_env = run("show-environment", "-g")
            self.assertFalse(
                any(line.split("=", 1)[0] in CLEAR for line in global_env.splitlines())
            )
            before = receipt.stat().st_mtime_ns
            # A control-mode viewer attaches to the fixture and detaches. No
            # launch command is replayed when the view comes back after Clear.
            viewer = subprocess.run(
                prefix + ["-C", "attach-session", "-t", "agy"],
                input="detach-client\n",
                env=self.env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            self.assertEqual(viewer.returncode, 0)
            self.assertEqual(receipt.stat().st_mtime_ns, before)
        finally:
            subprocess.run(
                prefix + ["kill-server"], env=self.env, capture_output=True, check=False
            )


if __name__ == "__main__":
    unittest.main()
