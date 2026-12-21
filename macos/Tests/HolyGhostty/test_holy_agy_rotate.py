import contextlib
import importlib.util
import io
import json
import shlex
from pathlib import Path
import sqlite3
import stat
import subprocess
import tempfile
import textwrap
import types
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[3] / "scripts/holy-agy-rotate.py"
SPEC = importlib.util.spec_from_file_location("agy_rotate", SCRIPT)
rotate = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(rotate)

IDLE_COMPOSER = "─" * 40 + "\n> \n" + "─" * 40 + "\n? for shortcuts\n"


class AgyRotateTests(unittest.TestCase):
    def setUp(self):
        environment = patch.dict(rotate.os.environ, {
            "PATH": "/usr/bin:/bin", "HOLY_HOST_ANTIGRAVITY_HELPER": "",
            "HOLY_GEMINI_KEYCHAIN_STATE": "unavailable",
        }, clear=True)
        environment.start()
        self.addCleanup(environment.stop)
        signals = patch.object(rotate.os, "kill")
        signals.start()
        self.addCleanup(signals.stop)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.agy = self.home / ".gemini/antigravity-cli"
        self.usage = self.home / "Library/Application Support/Holy Ghostty/usage"
        self.agy.mkdir(parents=True)
        self.usage.mkdir(parents=True)
        self.settings = self.agy / "settings.json"
        self.home_patch = patch.object(rotate.Path, "home", return_value=self.home)
        self.home_patch.start()
        self.addCleanup(self.home_patch.stop)

    def invoke(self, *args):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = rotate.main([*args, "--json"])
        return code, json.loads(output.getvalue())

    def seed_caches(self):
        for name in (
            "antigravity-cli.json",
            "antigravity-credits.json",
            "antigravity-status.json",
        ):
            (self.usage / name).write_text("{}")

    @contextlib.contextmanager
    def reload_fixture(self, panes, screens=None):
        sessions = [{"pid": pid + 100, "conversation_id": "conv-" + str(pid)} for pid in panes]
        procs = {pid + 100: (pid, "/fixture/agy --settings '{}' --conversation conv-" + str(pid), "ttys001") for pid in panes}
        calls = []

        def run(cmd, **kwargs):
            calls.append(cmd)
            if "capture-pane" in cmd:
                pane = cmd[cmd.index("-t") + 1]
                return subprocess.CompletedProcess(cmd, 0, (screens or {}).get(pane, IDLE_COMPOSER), "")
            if "respawn-pane" in cmd or "copy-mode" in cmd:
                return subprocess.CompletedProcess(cmd, 0, "", "")
            raise AssertionError(cmd)

        with (
            patch.object(rotate, "agy_binary", return_value="/fixture/agy"),
            patch.object(rotate, "verify_signed_in"),
            patch.object(rotate, "live_sessions", return_value=sessions),
            patch.object(rotate, "process_table", return_value=procs),
            patch.object(rotate, "discover_all_tmux_panes", return_value=panes),
            patch.object(rotate, "process_cwd", return_value=str(self.home)),
            patch.object(rotate.subprocess, "run", side_effect=run),
        ):
            yield calls

    def pane(self, number, **extra):
        return dict(pane_id="%" + str(number), pane_pid=number, pane_dead="0", pane_in_mode="0",
                    pane_cwd=str(self.home), lifecycle="finished", visible=False, **extra)


    def test_warm_holy_pane_reloads_exact_conversation_but_raw_visible_pane_holds(self):
        rows = []
        for pid, owner in ((1, "holy"), (2, "")):
            rows.append("\x1f".join(["%" + str(pid), str(pid), "0", "0", str(self.home),
                                   "v1|gemini|finished", "1", "1", "1", "1", owner, "", "2", "1"]))
        with patch.object(rotate.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "\n".join(rows), "")):
            panes = rotate.discover_tmux_panes(["tmux"], {})
        self.assertFalse(panes[1]["visible"])
        self.assertTrue(panes[2]["visible"])
        self.assertEqual((panes[1]["cursor_x"], panes[1]["cursor_y"]), (2, 1))
        conversation = "12345678-1234-4234-8234-123456789abc"
        sessions = [{"pid": 101, "conversation_id": conversation}, {"pid": 102, "conversation_id": "conv-2"}]
        with (
            self.reload_fixture(panes) as calls,
            patch.object(rotate, "live_sessions", return_value=sessions),
            patch.object(rotate, "resolve_holy_antigravity_helper", return_value="/fixture/holy_host_antigravity.py"),
            patch.dict(rotate.os.environ, {"HOLY_GEMINI_KEYCHAIN_STATE": "cdat:created:modified@1000"}),
            patch.object(rotate, "gemini_process_start_epoch", return_value=900),
        ):
            _, report = self.invoke("reload", "--no-notify")
        self.assertEqual([r["pane"] for r in report["reloaded"]], ["%1"])
        self.assertEqual(report["reloaded"][0]["argv"][-2:], ["--conversation", conversation])
        self.assertEqual(report["skipped"][0]["reason"], "visible_pane")
        self.assertEqual(sum("respawn-pane" in c for c in calls), 1)

    def test_kernel_birth_fence_drains_current_panes_without_disk_generation_map(self):
        state_path = self.usage / "antigravity-last-account.json"
        for only in ([], ["--only-pane", "%1"]):
            for birth in (998, 1000, 1200):
                with self.subTest(only=only, birth=birth):
                    state_path.write_text(json.dumps({"active_email": "new@example.com", "pending_panes": ["%1", "%2"], "last_straggler_attempt_at": {"%1": 10}}))
                    with self.reload_fixture({1: self.pane(1)}) as calls, patch.dict(rotate.os.environ, {"HOLY_GEMINI_KEYCHAIN_STATE": "cdat:created:modified@1000"}), patch.object(rotate, "gemini_process_start_epoch", return_value=birth):
                        _, report = self.invoke("reload", *only, "--no-notify")
                    self.assertEqual(report["reloaded"], [])
                    self.assertEqual(report["stragglers"], [])
                    self.assertEqual(report["skipped"][0]["reason"], "already_current_generation")
                    self.assertFalse(calls)
                    self.assertEqual(json.loads(state_path.read_text()), {"active_email": "new@example.com", "pending_panes": ["%2"], "last_straggler_attempt_at": {}})

    def test_unknown_birth_holds_and_old_birth_reloads(self):
        for birth, reason in ((None, "process_start_unavailable"), (997, None)):
            with self.subTest(birth=birth), self.reload_fixture({1: self.pane(1)}), patch.dict(rotate.os.environ, {"HOLY_GEMINI_KEYCHAIN_STATE": "cdat:created:modified@1000"}), patch.object(rotate, "gemini_process_start_epoch", return_value=birth):
                _, report = self.invoke("reload", "--no-notify")
            self.assertEqual(report["skipped"][0]["reason"] if report["skipped"] else None, reason)
            self.assertEqual(len(report["reloaded"]), int(reason is None))

    def test_completed_tray_reloads_while_active_tray_draft_focus_and_copy_mode_hold(self):
        border = "─" * 40
        passive = f"{border}\n> \n{border}\n✓ Swarm completed\n● Review · done\n{border}\n? for shortcuts\n"
        for screen, x, y, mode, reason in (
            (passive, 2, 1, "0", None),
            (passive.replace("✓ Swarm completed", "● Agent(build)"), 2, 1, "0", "background_tasks"),
            (passive.replace("· done", "· running"), 2, 1, "0", "background_tasks"),
            (passive.replace("> ", "> unsent draft"), 2, 1, "0", "draft_input"),
            (passive, 2, 4, "0", "draft_input"),
            (passive, 2, 1, "1", "copy_mode"),
            (passive + "2 subagents", 2, 1, "0", "background_tasks"),
            (passive + "esc to cancel", 2, 1, "0", "turn_running"),
            (passive + "Paste authorization code", 2, 1, "0", "sign_in_prompt"),
            (passive.replace("> ", "> Auto mode (shift+tab to cycle)"), 2, 1, "0", None),
            (passive.replace("> ", "> Auto mode (shift+tab to cycle)"), 10, 1, "0", "draft_input"),
        ):
            pane = self.pane(1, cursor_x=x, cursor_y=y)
            pane["pane_in_mode"] = mode
            with self.subTest(reason=reason, screen=screen), self.reload_fixture({1: pane}, {"%1": screen}) as calls:
                _, report = self.invoke("reload", "--only-pane", "%1", "--no-notify")
            self.assertEqual(report["skipped"][0]["reason"] if report["skipped"] else None, reason)
            self.assertEqual(any("respawn-pane" in c for c in calls), reason is None)

    def test_only_pane_reloads_one_and_preserves_credits_and_other_pending(self):
        self.settings.write_text('{"useG1Credits":true,"keep":42}')
        original = self.settings.read_bytes()
        state = {"active_email": "new@example.com", "logout_armed": False, "switched_at": 123,
                 "pending_panes": ["%1", "%2", "%99"], "last_straggler_attempt_at": {"%1": 1, "%2": 2}}
        path = self.usage / "antigravity-last-account.json"
        path.write_text(json.dumps(state))
        with self.reload_fixture({1: self.pane(1), 2: self.pane(2)}) as calls:
            code, report = self.invoke("reload", "--only-pane", "%1", "--only-pane", "%99", "--no-notify")
        self.assertEqual(code, 0)
        self.assertEqual([r["pane"] for r in report["reloaded"]], ["%1"])
        self.assertEqual(self.settings.read_bytes(), original)
        self.assertNotIn("useG1Credits", report)
        self.assertFalse(report["notified"])
        self.assertEqual([c[c.index("-t") + 1] for c in calls if "capture-pane" in c], ["%1"])
        saved = json.loads(path.read_text())
        self.assertEqual(saved, dict(state, pending_panes=["%2"], last_straggler_attempt_at={"%2": 2}))

    def test_pending_panes_track_full_reload_and_drain_when_idle(self):
        path = self.usage / "antigravity-last-account.json"
        path.write_text(json.dumps({"active_email": "new@example.com", "logout_armed": False, "switched_at": 123}))
        panes = {1: self.pane(1), 2: self.pane(2)}
        panes[1]["visible"] = True
        panes[2]["lifecycle"] = "working"
        with self.reload_fixture(panes):
            self.invoke("reload", "--no-notify")
            self.assertEqual(json.loads(path.read_text())["pending_panes"], ["%1", "%2"])
            panes[2]["lifecycle"] = "finished"
            _, report = self.invoke("reload", "--only-pane", "%1", "--only-pane", "%2", "--no-notify")
        self.assertEqual([r["pane"] for r in report["reloaded"]], ["%2"])
        self.assertEqual(json.loads(path.read_text())["pending_panes"], ["%1"])
        self.assertEqual(json.loads(path.read_text())["switched_at"], 123)

    def test_targeted_reload_preserves_every_safety_hold(self):
        for key, value, screen, reason in (
            ("visible", True, "", "visible_pane"),
            ("lifecycle", "working", "", "agent_working"),
            ("lifecycle", "needs-user", "", "agent_needs-user"),
            ("pane_in_mode", "1", "", "copy_mode"),
            ("visible", False, "esc to cancel", "turn_running"),
            ("visible", False, "2 tasks /tasks", "background_tasks"),
            ("visible", False, "-" * 30 + "\n> unsent draft\n" + "-" * 30, "draft_input"),
        ):
            with self.subTest(reason=reason):
                pane = self.pane(1)
                pane[key] = value
                with self.reload_fixture({1: pane}, {"%1": screen}) as calls:
                    _, report = self.invoke("reload", "--only-pane", "%1", "--keep-copy-mode", "--no-notify")
                self.assertEqual(report["reloaded"], [])
                self.assertEqual(report["skipped"][0]["reason"], reason)
                self.assertFalse(any("respawn-pane" in c for c in calls))
        with self.reload_fixture({1: self.pane(1)}):
            _, report = self.invoke("reload", "--only-pane", "%1", "--exclude-pane", "%1", "--no-notify")
        self.assertEqual(report["skipped"][0]["reason"], "excluded_pane")

    def test_visible_pane_does_not_expire_after_45_seconds_and_owner_is_discovered(self):
        line = "%1\x1f1\x1f0\x1f0\x1f/repo\x1fv1|gemini|finished\x1f1\x1f1\x1f1\x1f1\x1fholy\x1f/private/state.db\n"
        for pane_active in ("1", "0"):
            fields = line.rstrip("\n").split("\x1f")
            fields[8] = pane_active
            output = "\x1f".join(fields) + "\n"
            with patch.object(rotate.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, output, "")):
                pane = rotate.discover_tmux_panes(["tmux"], {})[1]
            self.assertFalse(pane["visible"])
        self.assertEqual(pane["holy_owner"], "holy")
        self.assertEqual(pane["holy_host_state_db"], "/private/state.db")

    def test_standalone_reload_injects_session_settings_without_changing_arguments(self):
        argv = ["/fixture/agy", "--conversation", "conv-1", "--prompt-interactive", "literal $HOME ; 'prompt'"]
        original = list(argv)
        command = rotate.reload_shell_command(argv, holy_helper=None)
        lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
        lexer.whitespace_split = True
        tokens = list(lexer)
        start = tokens.index(argv[0])
        self.assertEqual(tokens[start + 1], "--settings")
        self.assertEqual(json.loads(tokens[start + 2]), {
            "agentMode": "", "enableTerminalSandbox": False, "altScreenMode": "always", "copyOnSelect": True,
        })
        self.assertEqual(tokens[start + 3:start + 7], argv[1:])
        self.assertEqual(argv, original)

    def test_holy_owned_reload_uses_native_launcher_and_never_duplicate_settings(self):
        helper = self.home / "holy_host_antigravity.py"
        helper.write_text("# owned fixture")
        with patch.dict(rotate.os.environ, {"HOLY_HOST_ANTIGRAVITY_HELPER": str(helper)}):
            with self.reload_fixture({1: self.pane(1, holy_owner="holy", holy_host_state_db="/db with spaces")}) as calls:
                self.invoke("reload", "--only-pane", "%1", "--no-notify")
        command = next(c[-1] for c in calls if "respawn-pane" in c)
        tokens = shlex.split(command)
        launch = tokens[tokens.index("python3"):]
        self.assertEqual(launch[1:4], [str(helper), "launch", "--command"])
        self.assertEqual(shlex.split(launch[4]), ["/fixture/agy", "--conversation", "conv-1"])
        self.assertNotIn("--settings", launch[4])
        self.assertIn('@holy_agent_state_owner_v1 holy &&', command)
        self.assertIn('@holy_runtime antigravity &&', command)
        self.assertIn("@holy_host_state_db_v1 '/db with spaces' &&", command)

    def test_missing_holy_helper_holds_pane_instead_of_bare_launch(self):
        with self.reload_fixture({1: self.pane(1, holy_owner="holy")}) as calls:
            _, report = self.invoke("reload", "--only-pane", "%1", "--no-notify")
        self.assertEqual(report["reloaded"], [])
        self.assertEqual(report["skipped"][0]["reason"], "holy_launch_unavailable")
        self.assertFalse(any("respawn-pane" in c for c in calls))

    def test_wrapper_and_direct_command_have_same_native_resume_arguments(self):
        direct = "/path/agy --settings '{}' --model gemini --effort high --conversation conv-1"
        wrapper = shlex.join(["python3", "/path/holy_host_antigravity.py", "launch", "--command", direct, "--directory", "/repo"])
        for raw in (direct, wrapper):
            self.assertEqual(rotate.extract_conversation_arg(raw), "conv-1")
            self.assertEqual(rotate.build_reload_argv(raw, "/default/agy", "conv-1"),
                             ["/path/agy", "--model", "gemini", "--effort", "high", "--conversation", "conv-1"])

    def test_targeted_duplicate_live_pane_ids_are_held_without_caller_socket(self):
        one = self.pane(1, tmux_cmd=["tmux", "-L", "one"])
        two = self.pane(2, tmux_cmd=["tmux", "-L", "two"])
        two["pane_id"] = "%1"
        with self.reload_fixture({1: one, 2: two}) as calls:
            _, report = self.invoke("reload", "--only-pane", "%1", "--no-notify")
        self.assertEqual(report["reloaded"], [])
        self.assertEqual({s["reason"] for s in report["skipped"]}, {"ambiguous_pane"})
        self.assertFalse(calls)
        state = json.loads((self.usage / "antigravity-last-account.json").read_text())
        self.assertEqual(state["pending_panes"], ["%1"])

    def test_targeted_reload_discovers_only_callers_socket(self):
        socket = self.home / "owned-socket"
        socket.touch()
        command = ["tmux", "-S", str(socket)]
        pane = self.pane(1, tmux_cmd=command)
        with patch.dict(rotate.os.environ, {"TMUX": str(socket) + ",1,0"}):
            with self.reload_fixture({1: pane}) as calls:
                with patch.object(rotate, "discover_all_tmux_panes", return_value={1: pane}) as discover:
                    _, report = self.invoke("reload", "--only-pane", "%1", "--no-notify")
        self.assertEqual(discover.call_args.args[0], [command])
        self.assertEqual([r["pane"] for r in report["reloaded"]], ["%1"])
        self.assertTrue(all(c[:3] == command for c in calls))
        with patch.dict(rotate.os.environ, {"TMUX": str(socket) + "-missing,1,0"}):
            with self.reload_fixture({1: pane}) as calls:
                with self.assertRaises(RuntimeError):
                    rotate.reload_panes(self.agy, self.usage, only_panes=["%1"], no_notify=True)
        self.assertFalse(calls)

    def test_non_agy_duplicate_pane_id_does_not_block_targeted_reload(self):
        one = self.pane(1, tmux_cmd=["tmux", "-L", "one"])
        shell = self.pane(2, tmux_cmd=["tmux", "-L", "two"])
        shell["pane_id"] = "%1"
        with self.reload_fixture({1: one}):
            with patch.object(rotate, "discover_all_tmux_panes", return_value={1: one, 2: shell}):
                _, report = self.invoke("reload", "--only-pane", "%1", "--no-notify")
        self.assertEqual([r["pane"] for r in report["reloaded"]], ["%1"])

    def test_targeted_census_failure_never_proves_pending_panes_absent(self):
        with patch.object(rotate, "discover_tmux_panes", side_effect=[{}, RuntimeError("unreadable")]):
            with self.assertRaises(RuntimeError):
                rotate.discover_all_tmux_panes([["tmux", "-L", "one"], ["tmux", "-L", "two"]], {}, require_complete=True)

    def test_only_pane_validation_and_explicit_credit_override(self):
        for args in (("reload", "--only-pane", "bad"), ("status", "--only-pane", "%1")):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                rotate.main(list(args))
        with self.reload_fixture({1: self.pane(1)}):
            self.invoke("reload", "--only-pane", "%1", "--credits", "on", "--no-notify")
        self.assertTrue(json.loads(self.settings.read_text())["useG1Credits"])

    def test_status_json_joins_only_live_descriptors_and_read_only_metadata(self):
        presence = self.agy / "presence"
        presence.mkdir()
        (presence / "stale.lock").touch()
        (presence / "live-id.lock").touch()
        database = self.agy / "conversation_summaries.db"
        with sqlite3.connect(database) as connection:
            connection.execute(
                "CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT)"
            )
            connection.execute(
                "INSERT INTO conversation_summaries VALUES (?, ?, ?)",
                (
                    "live-id",
                    "Keep this conversation",
                    '["file:///projects/two%20words"]',
                ),
            )
        before = database.read_bytes()
        self.settings.write_text('{"useG1Credits": false}')
        (self.usage / "antigravity-status.json").write_text(
            json.dumps(
                {
                    "source": "antigravity-statusline",
                    "status": "current",
                    "observed_at": 1000,
                    "account_email": "b@gmail.com",
                    "buckets": [
                        {"key": "gemini:gemini-5h", "status": "current", "percent": 0},
                        {
                            "key": "gemini:gemini-weekly",
                            "status": "current",
                            "percent": 10,
                        },
                    ],
                }
            )
        )
        result = subprocess.CompletedProcess(
            [],
            0,
            "p42\nn%s\nn%s\n" % (presence / "live-id.lock", presence / "live-id.lock"),
            "",
        )
        with (
            patch.object(rotate.subprocess, "run", return_value=result) as run,
            patch.object(rotate.time, "time", return_value=1001),
        ):
            code, report = self.invoke("status")
        self.assertEqual(code, 0)
        self.assertEqual(report["account_email"], "b@gmail.com")
        self.assertEqual(report["percent_used"], {"5h": 0, "weekly": 10})
        self.assertFalse(report["useG1Credits"])
        self.assertFalse(report["rotation_ready"])
        self.assertEqual(
            report["sessions"],
            [
                {
                    "pid": 42,
                    "conversation_id": "live-id",
                    "resume": "agy -r live-id",
                    "title": "Keep this conversation",
                    "workspaces": ["/projects/two words"],
                }
            ],
        )
        self.assertEqual(
            run.call_args.args[0],
            ["/usr/sbin/lsof", "-nP", "-Fpn", "+D", str(presence)],
        )
        self.assertEqual(database.read_bytes(), before)

    def test_unobservable_presence_fails_closed(self):
        (self.agy / "presence").mkdir()
        with patch.object(
            rotate.subprocess,
            "run",
            return_value=subprocess.CompletedProcess([], 1, "", "permission denied"),
        ):
            with contextlib.redirect_stderr(io.StringIO()) as errors:
                self.assertEqual(rotate.main(["status", "--json"]), 1)
            self.assertEqual(json.loads(errors.getvalue())["error"], "RuntimeError")

    def test_no_live_locks_and_default_command(self):
        (self.agy / "presence").mkdir()
        with patch.object(
            rotate.subprocess,
            "run",
            return_value=subprocess.CompletedProcess([], 1, "", ""),
        ):
            code, report = self.invoke()
        self.assertEqual(code, 0)
        self.assertTrue(report["rotation_ready"])
        self.assertIsNone(report["useG1Credits"])

    def test_stale_or_signed_out_status_never_claims_active_quota(self):
        for status, observed in (("current", 0), ("signed_out", 1000)):
            with self.subTest(status=status):
                (self.usage / "antigravity-status.json").write_text(
                    json.dumps(
                        {
                            "source": "antigravity-statusline",
                            "status": status,
                            "observed_at": observed,
                            "account_email": "old@gmail.com",
                            "buckets": [],
                        }
                    )
                )
                report = rotate.status_report(self.agy, self.usage, now=1001)
                self.assertIsNone(report["account_email"])
                self.assertEqual(report["percent_used"], {})

    def test_status_uses_authoritative_account_without_stale_quota_or_secrets(self):
        path = self.agy / "antigravity-oauth-token-unified"
        path.write_text(json.dumps({"id_token_email": "new@example.com", "token": "fixture-private"}))
        (self.usage / "antigravity-status.json").write_text(json.dumps({
            "source": "antigravity-statusline", "status": "current", "observed_at": 1000,
            "account_email": "old@example.com", "buckets": [
                {"key": "gemini:gemini-weekly", "status": "current", "percent": 100}],
        }))
        report = rotate.status_report(self.agy, self.usage, now=1001)
        self.assertEqual(report["account_email"], "new@example.com")
        self.assertEqual(report["percent_used"], {})
        self.assertEqual(report["account_status"], "unavailable")
        self.assertNotIn("fixture-private", json.dumps(report))
        for value in ('[]', '{broken', '{"id_token_email": "bad"}', 'x' * 16384):
            path.write_text(value)
            self.assertEqual(rotate.read_authoritative_gemini_email(self.agy), (None, "unavailable"))
            self.assertEqual(rotate.status_report(self.agy, self.usage, now=1001)["percent_used"], {})
        path.unlink()
        self.assertEqual(rotate.read_authoritative_gemini_email(self.agy), (None, "missing"))

    def test_credit_toggle_preserves_other_bytes_and_mode_and_refreshes(self):
        original = '{\r\n\t"nested": {"useG1Credits": true},\r\n\t"useG1Credits" : true,\r\n\t"other": [1, "x"]\r\n}\r\n'
        self.settings.write_bytes(original.encode())
        self.settings.chmod(0o600)
        self.seed_caches()
        old_inode = self.settings.stat().st_ino
        code, report = self.invoke("--credits", "off")
        expected = original.replace('"useG1Credits" : true', '"useG1Credits" : false')
        self.assertEqual(self.settings.read_bytes(), expected.encode())
        self.assertNotEqual(self.settings.stat().st_ino, old_inode)
        self.assertEqual(stat.S_IMODE(self.settings.stat().st_mode), 0o600)
        self.assertEqual(code, 0)
        self.assertFalse(report["useG1Credits"])
        self.assertEqual(
            report["evicted"], ["antigravity-cli.json", "antigravity-credits.json"]
        )
        self.assertTrue((self.usage / "antigravity-status.json").exists())
        code, report = self.invoke("--credits", "on")
        self.assertEqual(code, 0)
        self.assertTrue(report["useG1Credits"])
        self.assertEqual(self.settings.read_bytes(), original.encode())

    def test_missing_credit_key_preserves_indentation_and_other_values(self):
        for original in ('{\n    "other": 1\n}\n', "{}", '{ "other": 1 }', "{\n}\n"):
            with self.subTest(original=original):
                updated = rotate.replace_credit_setting(original, False)
                self.assertEqual(
                    json.loads(updated), dict(json.loads(original), useG1Credits=False)
                )
                if '    "other"' in original:
                    self.assertIn('\n    "useG1Credits": false', updated)

    def test_invalid_settings_or_atomic_replace_failure_preserves_original(self):
        self.settings.write_text('{"useG1Credits": true, "useG1Credits": false}')
        before = self.settings.read_bytes()
        with self.assertRaises(ValueError):
            rotate.set_credits(self.settings, True)
        self.assertEqual(self.settings.read_bytes(), before)
        self.settings.write_text('{"useG1Credits": true}')
        before = self.settings.read_bytes()
        with patch.object(rotate.os, "replace", side_effect=OSError("fixture")):
            with self.assertRaises(OSError):
                rotate.set_credits(self.settings, False)
        self.assertEqual(self.settings.read_bytes(), before)
        self.assertEqual(list(self.agy.glob(".settings-*")), [])

    def test_refresh_invokes_installed_probe_after_eviction(self):
        self.seed_caches()
        marker = self.home / "probe-arguments.json"
        probe = self.usage.parent / "claude-usage-probe.py"
        probe.write_text(
            "#!/usr/bin/env python3\nimport json,sys\nfrom pathlib import Path\n"
            + "Path(%r).write_text(json.dumps(sys.argv[1:]))\n" % str(marker)
            + "assert not any(Path(%r).glob('antigravity-*.json'))\n" % str(self.usage)
        )
        probe.chmod(0o700)
        code, report = self.invoke("refresh", "--clear-status")
        self.assertEqual(code, 0)
        self.assertEqual(report["probe"], "refreshed")
        self.assertEqual(report["probe_exit_code"], 0)
        self.assertEqual(json.loads(marker.read_text()), ["--force"])
        self.assertEqual(len(report["evicted"]), 3)

    def test_probe_failure_is_reported_without_output(self):
        probe = self.usage.parent / "claude-usage-probe.py"
        probe.write_text("#!/bin/sh\necho private-output >&2\nexit 7\n")
        probe.chmod(0o700)
        code, report = self.invoke("refresh")
        self.assertEqual(code, 1)
        self.assertEqual(report["probe_exit_code"], 7)
        self.assertNotIn("private-output", json.dumps(report))

    def test_reload_refuses_when_signed_out_without_touching_panes_or_settings(self):
        fake_agy = self.home / ".local/bin/agy"
        fake_agy.parent.mkdir(parents=True)
        fake_agy.write_text("#!/bin/sh\nexit 1\n")
        fake_agy.chmod(0o755)
        self.settings.write_text('{"useG1Credits": true}')
        with patch.dict("os.environ", {"HOLY_AGY_BIN": str(fake_agy)}, clear=False):
            with contextlib.redirect_stderr(io.StringIO()) as errors:
                code = rotate.main(["reload", "--json"])
        self.assertEqual(code, 1)
        self.assertEqual(json.loads(errors.getvalue())["error"], "RuntimeError")
        self.assertEqual(json.loads(self.settings.read_text())["useG1Credits"], True)

    def test_reload_respawns_only_idle_panes_preserves_flags_and_disables_credits(self):
        fake_agy = self.home / ".local/bin/agy"
        fake_agy.parent.mkdir(parents=True)
        fake_agy.write_text("#!/bin/sh\nexit 0\n")
        fake_agy.chmod(0o755)
        presence = self.agy / "presence"
        presence.mkdir()
        for cid in (
            "idle-conv",
            "working-conv",
            "copy-conv",
            "caller-conv",
            "turn-conv",
        ):
            (presence / (cid + ".lock")).touch()
        self.settings.write_text('{"useG1Credits": true}')
        self.seed_caches()
        project_dir = self.home / "repo"
        project_dir.mkdir()

        respawn_calls = []
        copy_mode_exits = []

        def fake_run(cmd, **kwargs):
            prog = Path(cmd[0]).name
            if cmd[:2] == [str(fake_agy), "models"]:
                return subprocess.CompletedProcess(cmd, 0, "ok\n", "")
            if prog == "lsof" and "+D" in cmd:
                out = (
                    f"p101\nn{presence / 'idle-conv.lock'}\n"
                    f"p102\nn{presence / 'working-conv.lock'}\n"
                    f"p103\nn{presence / 'copy-conv.lock'}\n"
                    f"p104\nn{presence / 'caller-conv.lock'}\n"
                    f"p105\nn{presence / 'turn-conv.lock'}\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "lsof" and "-d" in cmd:
                return subprocess.CompletedProcess(
                    cmd, 0, f"p101\nn{project_dir}\n", ""
                )
            if prog == "ps":
                out = (
                    f"  101   51 {fake_agy} --model gemini-4-carbon --effort high --settings '{{}}' -r old-id -i hello\n"
                    f"  102   52 agy\n"
                    f"  103   53 agy\n"
                    f"  104   54 agy\n"
                    f"  105   55 agy\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "tmux" and "list-panes" in cmd:
                out = (
                    f"%11\x1f51\x1f0\x1f0\x1f{project_dir}\x1fv1|gemini|finished|1|1|idle-conv|turn-finished\n"
                    f"%12\x1f52\x1f0\x1f0\x1f{project_dir}\x1fv1|gemini|working|1|1|working-conv|tool\n"
                    f"%13\x1f53\x1f0\x1f1\x1f{project_dir}\x1fv1|gemini|finished|1|1|copy-conv|turn-finished\n"
                    f"%14\x1f54\x1f0\x1f0\x1f{project_dir}\x1fv1|gemini|finished|1|1|caller-conv|turn-finished\n"
                    f"%15\x1f55\x1f0\x1f0\x1f{project_dir}\x1fv1|gemini|finished|1|1|turn-conv|turn-finished\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "tmux" and "copy-mode" in cmd:
                copy_mode_exits.append(cmd)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            if prog == "tmux" and "capture-pane" in cmd:
                target = cmd[cmd.index("-t") + 1]
                text = (
                    "Thinking... esc to cancel\n"
                    if target == "%15"
                    else IDLE_COMPOSER
                )
                return subprocess.CompletedProcess(cmd, 0, text, "")
            if prog == "tmux" and "respawn-pane" in cmd:
                respawn_calls.append(cmd)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            raise AssertionError(f"unexpected command: {cmd}")

        with patch.dict(
            "os.environ",
            {"HOLY_AGY_BIN": str(fake_agy), "TMUX_PANE": "%14"},
            clear=False,
        ):
            with patch.object(rotate.subprocess, "run", side_effect=fake_run):
                code, report = self.invoke("reload")
                keep_code, keep_report = self.invoke("reload", "--keep-copy-mode")

        self.assertEqual(code, 0)
        self.assertFalse(report["useG1Credits"])
        self.assertFalse(json.loads(self.settings.read_text())["useG1Credits"])
        self.assertEqual([r["pane"] for r in report["reloaded"]], ["%11"])
        self.assertEqual(len(copy_mode_exits), 0)
        self.assertEqual(
            report["reloaded"][0]["argv"],
            [
                str(fake_agy),
                "--model",
                "gemini-4-carbon",
                "--effort",
                "high",
                "--conversation",
                "idle-conv",
            ],
        )
        reasons = {s["pane"]: s["reason"] for s in report["skipped"]}
        self.assertEqual(
            reasons,
            {
                "%12": "agent_working",
                "%13": "copy_mode",
                "%14": "excluded_pane",
                "%15": "turn_running",
            },
        )
        self.assertEqual(keep_code, 0)
        self.assertEqual([r["pane"] for r in keep_report["reloaded"]], ["%11"])
        self.assertEqual(
            {s["pane"]: s["reason"] for s in keep_report["skipped"]}["%13"],
            "copy_mode",
        )
        self.assertEqual(len(respawn_calls), 2)
        self.assertIn("respawn-pane", respawn_calls[0])

    def test_visible_panes_and_unsent_draft_inputs_are_never_reloaded(self):
        border = "─" * 40
        empty_box = f"reply above\n{border}\n> \n{border}\n? for shortcuts\n"
        draft_box = f"reply above\n{border}\n> half-typed user message\n{border}\n? for shortcuts\n"
        self.assertIsNone(rotate.screen_hold_reason(empty_box))
        self.assertEqual(rotate.screen_hold_reason(draft_box), "draft_input")

        fake_agy = self.home / ".local/bin/agy"
        fake_agy.parent.mkdir(parents=True, exist_ok=True)
        fake_agy.write_text("#!/bin/sh\nexit 0\n")
        fake_agy.chmod(0o755)
        presence = self.agy / "presence"
        presence.mkdir(exist_ok=True)
        (presence / "vis-conv.lock").touch()
        (presence / "draft-conv.lock").touch()
        project_dir = self.home / "repo2"
        project_dir.mkdir()

        def fake_run(cmd, **kwargs):
            prog = Path(cmd[0]).name
            if cmd[:2] == [str(fake_agy), "models"]:
                return subprocess.CompletedProcess(cmd, 0, "ok\n", "")
            if prog == "lsof" and "+D" in cmd:
                out = f"p201\nn{presence / 'vis-conv.lock'}\np202\nn{presence / 'draft-conv.lock'}\n"
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "ps":
                return subprocess.CompletedProcess(
                    cmd, 0, "  201  61 agy\n  202  62 agy\n", ""
                )
            if prog == "tmux" and "list-panes" in cmd:
                out = (
                    f"%21\x1f61\x1f0\x1f0\x1f{project_dir}\x1fv1|gemini|finished|1|1|vis-conv|turn-finished\x1f1\x1f1\x1f1\n"
                    f"%22\x1f62\x1f0\x1f0\x1f{project_dir}\x1fv1|gemini|finished|1|1|draft-conv|turn-finished\x1f0\x1f0\x1f0\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "tmux" and "capture-pane" in cmd:
                return subprocess.CompletedProcess(cmd, 0, draft_box, "")
            raise AssertionError(f"unexpected command: {cmd}")

        with patch.dict(
            "os.environ", {"HOLY_AGY_BIN": str(fake_agy), "TMUX_PANE": ""}, clear=False
        ):
            with patch.object(rotate.subprocess, "run", side_effect=fake_run):
                code, report = self.invoke("reload")

        self.assertEqual(code, 0)
        self.assertEqual(report["reloaded"], [])
        self.assertEqual(
            {s["pane"]: s["reason"] for s in report["skipped"]},
            {"%21": "visible_pane", "%22": "draft_input"},
        )

    def test_straggler_notification_names_skipped_tabs_and_ignores_caller_pane(self):
        fake_agy = self.home / ".local/bin/agy"
        fake_agy.parent.mkdir(parents=True, exist_ok=True)
        fake_agy.write_text("#!/bin/sh\nexit 0\n")
        fake_agy.chmod(0o755)
        presence = self.agy / "presence"
        presence.mkdir(exist_ok=True)
        (presence / "caller-conv.lock").touch()
        (presence / "watcher-conv.lock").touch()
        repo = self.home / "acme-run"
        repo.mkdir()
        osascript_calls = []

        def fake_run(cmd, **kwargs):
            prog = Path(cmd[0]).name
            if cmd[:2] == [str(fake_agy), "models"]:
                return subprocess.CompletedProcess(cmd, 0, "ok\n", "")
            if prog == "lsof" and "+D" in cmd:
                out = f"p301\nn{presence / 'caller-conv.lock'}\np302\nn{presence / 'watcher-conv.lock'}\n"
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "ps":
                return subprocess.CompletedProcess(
                    cmd, 0, "  301  71 agy\n  302  72 agy\n", ""
                )
            if prog == "tmux" and "list-panes" in cmd:
                out = (
                    f"%31\x1f71\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|caller-conv|turn-finished\x1f0\x1f0\x1f0\n"
                    f"%32\x1f72\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|watcher-conv|turn-finished\x1f0\x1f0\x1f0\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "tmux" and "capture-pane" in cmd:
                return subprocess.CompletedProcess(
                    cmd, 0, "? for shortcuts · 1 task(s) · /tasks\n", ""
                )
            if prog == "osascript":
                osascript_calls.append(cmd)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            raise AssertionError(f"unexpected command: {cmd}")

        with patch.dict(
            "os.environ",
            {
                "HOLY_AGY_BIN": str(fake_agy),
                "TMUX_PANE": "%31",
                "HOLY_AGY_ROTATE_NOTIFY": "1",
            },
            clear=False,
        ):
            with patch.object(rotate.subprocess, "run", side_effect=fake_run):
                code, report = self.invoke("reload")
                mute_code, mute_report = self.invoke("reload", "--no-notify")

        self.assertEqual(code, 0)
        self.assertTrue(report["notified"])
        self.assertEqual(len(report["stragglers"]), 1)
        self.assertEqual(report["stragglers"][0]["pane"], "%32")
        self.assertEqual(len(osascript_calls), 1)
        self.assertEqual(osascript_calls[0][3], "--")
        self.assertIn("1 straggler tab skipped", osascript_calls[0][4])
        self.assertIn("acme-run (background_tasks)", osascript_calls[0][5])
        self.assertEqual(mute_code, 0)
        self.assertFalse(mute_report["notified"])

    def test_enrich_sessions_tolerates_empty_and_malformed_workspace_uris(self):
        presence = self.agy / "presence"
        presence.mkdir()
        cases = [
            ("empty-str", "", ""),
            ("null-uris", "Null Workspace", None),
            ("spaces-uris", "Whitespace Workspace", "   "),
            ("bad-json", "Broken JSON", "{not-json"),
            ("wrong-shape", "Object JSON", '{"uri": "file:///tmp/x"}'),
            ("non-str-item", "Mixed List", '["file:///tmp/ok", 123]'),
            ("valid-uri", "Valid Workspace", '["file:///projects/clean"]'),
        ]
        for cid, _, _ in cases:
            (presence / f"{cid}.lock").touch()
        database = self.agy / "conversation_summaries.db"
        with contextlib.closing(sqlite3.connect(database)) as connection:
            with connection:
                connection.execute(
                    "CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT)"
                )
                for row in cases:
                    connection.execute(
                        "INSERT INTO conversation_summaries VALUES (?, ?, ?)", row
                    )
        lsof_out = "".join(
            f"p{500 + idx}\nn{presence / (cid + '.lock')}\n"
            for idx, (cid, _, _) in enumerate(cases)
        )
        with patch.object(
            rotate.subprocess,
            "run",
            return_value=subprocess.CompletedProcess([], 0, lsof_out, ""),
        ):
            code, report = self.invoke("status")
        self.assertEqual(code, 0)
        by_id = {s["conversation_id"]: s for s in report["sessions"]}
        self.assertEqual(by_id["empty-str"]["title"], "Untitled")
        for cid in (
            "empty-str",
            "null-uris",
            "spaces-uris",
            "bad-json",
            "wrong-shape",
            "non-str-item",
        ):
            self.assertEqual(by_id[cid]["workspaces"], [])
        self.assertEqual(by_id["valid-uri"]["workspaces"], ["/projects/clean"])

    def test_multi_socket_discovery_sweeps_holy_socket_with_minimal_gui_path_and_deduplicates_pane_ids(
        self,
    ):
        fake_agy = self.home / ".local/bin/agy"
        fake_agy.parent.mkdir(parents=True, exist_ok=True)
        fake_agy.write_text("#!/bin/sh\nexit 0\n")
        fake_agy.chmod(0o755)

        with patch.dict(
            "os.environ",
            {"PATH": "/usr/bin:/bin", "TMUX": "", "TMUX_PANE": ""},
            clear=False,
        ):
            cmds, tmux_env = rotate.tmux_invocations()
        path_parts = tmux_env["PATH"].split(":")
        self.assertIn("/opt/homebrew/bin", path_parts)
        self.assertIn("/usr/local/bin", path_parts)
        self.assertIn(str(self.home / ".local/bin"), path_parts)
        self.assertEqual(cmds, [["tmux", "-L", "holy"], ["tmux"]])

        presence = self.agy / "presence"
        presence.mkdir(exist_ok=True)
        (presence / "holy-caller.lock").touch()
        (presence / "holy-idle.lock").touch()
        (presence / "default-same-id.lock").touch()
        repo = self.home / "studio-repo"
        repo.mkdir()
        fake_holy_sock = self.home / "holy.sock"
        fake_holy_sock.touch()
        respawn_cmds = []

        def fake_run(cmd, **kwargs):
            prog = Path(cmd[0]).name
            if cmd[:2] == [str(fake_agy), "models"]:
                env_paths = kwargs["env"]["PATH"].split(":")
                self.assertIn("/opt/homebrew/bin", env_paths)
                return subprocess.CompletedProcess(cmd, 0, "ok\n", "")
            if prog == "lsof" and "+D" in cmd:
                out = (
                    f"p601\nn{presence / 'holy-caller.lock'}\n"
                    f"p602\nn{presence / 'holy-idle.lock'}\n"
                    f"p603\nn{presence / 'default-same-id.lock'}\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "lsof" and "-d" in cmd:
                return subprocess.CompletedProcess(cmd, 0, f"p602\nn{repo}\n", "")
            if prog == "ps":
                out = (
                    "  601   81 ttys001 agy\n"
                    "  602   82 ttys002 agy\n"
                    "  603   91 ttys003 agy\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "tmux" and "list-panes" in cmd:
                if "-S" in cmd and str(fake_holy_sock) in cmd:
                    out = (
                        f"%1\x1f81\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|holy-caller|turn-finished\n"
                        f"%2\x1f82\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|holy-idle|turn-finished\n"
                    )
                    return subprocess.CompletedProcess(cmd, 0, out, "")
                if "-L" in cmd and "holy" in cmd:
                    out = f"%2\x1f82\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|holy-idle|turn-finished\n"
                    return subprocess.CompletedProcess(cmd, 0, out, "")
                return subprocess.CompletedProcess(
                    cmd,
                    0,
                    f"%1\x1f91\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|default-same-id|turn-finished\n",
                    "",
                )
            if prog == "tmux" and "capture-pane" in cmd:
                return subprocess.CompletedProcess(cmd, 0, IDLE_COMPOSER, "")
            if prog == "tmux" and "respawn-pane" in cmd:
                respawn_cmds.append(cmd)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            raise AssertionError(f"unexpected command: {cmd}")

        # Caller is on %1 of fake_holy_sock, while default tmux server ALSO has a %1 pane:
        # holy's %1 is excluded, holy's %2 reloads on fake_holy_sock, and default's %1 reloads on default!
        with patch.dict(
            "os.environ",
            {
                "HOLY_AGY_BIN": str(fake_agy),
                "PATH": "/usr/bin:/bin",
                "TMUX": f"{fake_holy_sock},1234,0",
                "TMUX_PANE": "%1",
            },
            clear=False,
        ):
            with patch.object(rotate.subprocess, "run", side_effect=fake_run):
                with patch.object(rotate.os, "kill"):
                    code, report = self.invoke(
                        "reload", "--include-visible", "--exclude-pane", "%1"
                    )

        self.assertEqual(code, 0)
        self.assertEqual(
            [r["conversation_id"] for r in report["reloaded"]],
            ["holy-idle", "default-same-id"],
        )
        self.assertEqual(
            [(s["conversation_id"], s["reason"]) for s in report["skipped"]],
            [("holy-caller", "excluded_pane")],
        )
        self.assertEqual(
            respawn_cmds[0][:3], ["tmux", "-S", str(fake_holy_sock)]
        )
        self.assertEqual(respawn_cmds[1][:2], ["tmux", "respawn-pane"])

    def test_logout_login_method_and_active_oauth_code_paste_hold(self):
        logout_menu = "Signed out.\nSelect your login method:\n❯ Google OAuth\n"
        active_paste = "Google OAuth\nPaste authorization code here:\n"
        enter_code = "Enter authorization code:\n"
        self.assertEqual(rotate.screen_hold_reason(logout_menu), "screen_unreadable")
        self.assertEqual(rotate.screen_hold_reason(active_paste), "sign_in_prompt")
        self.assertEqual(rotate.screen_hold_reason(enter_code), "sign_in_prompt")

        fake_agy = self.home / ".local/bin/agy"
        fake_agy.parent.mkdir(parents=True, exist_ok=True)
        fake_agy.write_text("#!/bin/sh\nexit 0\n")
        fake_agy.chmod(0o755)
        presence = self.agy / "presence"
        presence.mkdir(exist_ok=True)
        (presence / "logged-out-tab.lock").touch()
        (presence / "mid-paste-tab.lock").touch()
        repo = self.home / "repo-oauth"
        repo.mkdir()

        def fake_run(cmd, **kwargs):
            prog = Path(cmd[0]).name
            if cmd[:2] == [str(fake_agy), "models"]:
                return subprocess.CompletedProcess(cmd, 0, "ok\n", "")
            if prog == "lsof" and "+D" in cmd:
                out = (
                    f"p701\nn{presence / 'logged-out-tab.lock'}\n"
                    f"p702\nn{presence / 'mid-paste-tab.lock'}\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "lsof" and "-d" in cmd:
                return subprocess.CompletedProcess(cmd, 0, f"p701\nn{repo}\n", "")
            if prog == "ps":
                return subprocess.CompletedProcess(
                    cmd,
                    0,
                    "  701  88 ttys008 agy\n  702  89 ttys009 agy\n",
                    "",
                )
            if prog == "tmux" and "list-panes" in cmd:
                if "-L" in cmd and "holy" in cmd:
                    out = (
                        f"%41\x1f88\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|logged-out-tab|turn-finished\x1f1\x1f1\x1f1\n"
                        f"%42\x1f89\x1f0\x1f0\x1f{repo}\x1fv1|gemini|finished|1|1|mid-paste-tab|turn-finished\x1f1\x1f1\x1f1\n"
                    )
                    return subprocess.CompletedProcess(cmd, 0, out, "")
                return subprocess.CompletedProcess(
                    cmd, 1, "", "no server running on /tmp/tmux-501/default\n"
                )
            if prog == "tmux" and "capture-pane" in cmd:
                target = cmd[cmd.index("-t") + 1]
                return subprocess.CompletedProcess(
                    cmd, 0, logout_menu if target == "%41" else active_paste, ""
                )
            if prog == "tmux" and "respawn-pane" in cmd:
                return subprocess.CompletedProcess(cmd, 0, "", "")
            raise AssertionError(f"unexpected command: {cmd}")

        with patch.dict(
            "os.environ",
            {"HOLY_AGY_BIN": str(fake_agy), "TMUX": "", "TMUX_PANE": ""},
            clear=False,
        ):
            with patch.object(rotate.subprocess, "run", side_effect=fake_run):
                with patch.object(rotate.os, "kill"):
                    code, report = self.invoke("reload", "--include-visible")

        self.assertEqual(code, 0)
        self.assertEqual(report["reloaded"], [])
        self.assertEqual(
            {s["pane"]: s["reason"] for s in report["skipped"]},
            {"%41": "screen_unreadable", "%42": "sign_in_prompt"},
        )

    def test_reaps_headless_ppid1_orphan_agy_without_touching_real_tty_or_daemon_invocations(
        self,
    ):
        self.assertTrue(
            rotate.is_headless_orphan_agy(
                1, "??", "/opt/homebrew/bin/agy --conversation orphan-1"
            )
        )
        self.assertTrue(rotate.is_headless_orphan_agy(1, "?", "agy"))
        self.assertFalse(rotate.is_headless_orphan_agy(1, "ttys004", "agy"))
        self.assertFalse(rotate.is_headless_orphan_agy(500, "??", "agy"))
        self.assertFalse(rotate.is_headless_orphan_agy(1, "", "agy"))
        for non_interactive in (
            "agy -p /usage",
            "agy --print status",
            "agy --prompt=hello",
            "agy acp",
            "agy mic-serve",
            "agy remote-control",
        ):
            self.assertFalse(rotate.is_headless_orphan_agy(1, "??", non_interactive))

        fake_agy = self.home / ".local/bin/agy"
        fake_agy.parent.mkdir(parents=True, exist_ok=True)
        fake_agy.write_text("#!/bin/sh\nexit 0\n")
        fake_agy.chmod(0o755)
        presence = self.agy / "presence"
        presence.mkdir(exist_ok=True)
        (presence / "orphan-fast.lock").touch()
        (presence / "orphan-stubborn.lock").touch()
        (presence / "terminal-app.lock").touch()

        def fake_run(cmd, **kwargs):
            prog = Path(cmd[0]).name
            if cmd[:2] == [str(fake_agy), "models"]:
                return subprocess.CompletedProcess(cmd, 0, "ok\n", "")
            if prog == "lsof" and "+D" in cmd:
                out = (
                    f"p49510\nn{presence / 'orphan-fast.lock'}\n"
                    f"p55906\nn{presence / 'orphan-stubborn.lock'}\n"
                    f"p60123\nn{presence / 'terminal-app.lock'}\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "ps":
                out = (
                    f"49510     1 ??       {fake_agy} --conversation orphan-fast\n"
                    f"55906     1 ??       {fake_agy}\n"
                    f"60123     1 ttys004  {fake_agy} --conversation terminal-app\n"
                    f"70111     1 ??       {fake_agy} acp\n"
                )
                return subprocess.CompletedProcess(cmd, 0, out, "")
            if prog == "tmux" and "list-panes" in cmd:
                return subprocess.CompletedProcess(
                    cmd, 1, "", "no server running on /tmp/tmux-501/holy\n"
                )
            raise AssertionError(f"unexpected command: {cmd}")

        import signal

        signals_sent = []
        alive = {49510, 55906, 60123}

        def fake_kill(pid, sig):
            signals_sent.append((pid, sig))
            if pid not in alive:
                raise ProcessLookupError()
            if pid == 49510 and sig == signal.SIGTERM:
                alive.discard(49510)
            elif pid == 55906 and sig == signal.SIGKILL:
                alive.discard(55906)

        with patch.dict(
            "os.environ",
            {"HOLY_AGY_BIN": str(fake_agy), "TMUX": "", "TMUX_PANE": ""},
            clear=False,
        ):
            with patch.object(rotate.subprocess, "run", side_effect=fake_run):
                with patch.object(rotate.os, "kill", side_effect=fake_kill):
                    with patch.object(rotate.time, "sleep"):
                        code, report = self.invoke("reload", "--no-notify")

        self.assertEqual(code, 0)
        self.assertEqual(
            [r["pid"] for r in report["reaped_orphans"]], [49510, 55906]
        )
        self.assertNotIn(49510, alive)
        self.assertNotIn(55906, alive)
        self.assertIn(60123, alive)
        self.assertFalse(any(pid == 60123 for pid, _ in signals_sent))
        self.assertIn((49510, signal.SIGTERM), signals_sent)
        self.assertNotIn((49510, signal.SIGKILL), signals_sent)
        self.assertIn((55906, signal.SIGTERM), signals_sent)
        self.assertIn((55906, signal.SIGKILL), signals_sent)
        # Reaped orphans are dead and excluded from skipped / stragglers; only real ttys004 remains.
        self.assertEqual([s["pid"] for s in report["skipped"]], [60123])
        self.assertEqual([s["pid"] for s in report["stragglers"]], [60123])

        human_buf = io.StringIO()
        with contextlib.redirect_stdout(human_buf):
            rotate.print_report(report)
        self.assertIn("[reaped-orphan] PID 49510", human_buf.getvalue())
        self.assertIn("[reaped-orphan] PID 55906", human_buf.getvalue())



class GeminiBirthAuthorityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        env = patch.dict(rotate.os.environ, {"HOME": str(self.root), "HOLY_ANTIGRAVITY_HOME": str(self.root / "agy"), "HOLY_GEMINI_KEYCHAIN_STATE": "cdat:created:modified@1000", "TMUX_PANE": "%1"}, clear=True)
        env.start()
        self.addCleanup(env.stop)
        source = SCRIPT.parents[1] / "macos/Sources/HolyGhostty/Claude/HolyClaudeUsageBridge.swift"
        script = textwrap.dedent(source.read_text().split('static let probeScript = #"""\n', 1)[1].split('    """#', 1)[0])
        self.m = {"__name__": "probe_fixture"}
        exec(compile(script, str(source), "exec"), self.m)
        self.reloads = []
        self.m["spawn_agy_rotate_reload"] = lambda panes=(): self.reloads.append(list(panes))

    def capture(self, email, birth, now=2000):
        self.m["calling_agy_start_epoch"] = lambda: birth
        payload = {"product": "antigravity", "email": email, "quota": {}}
        with patch.object(self.m["sys"], "stdin", types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))):
            self.assertEqual(self.m["capture_gemini_status"](str(self.root), now), 0)

    def test_fresh_process_corrects_generation_latched_to_stale_account_and_never_requeues(self):
        for birth in (998, 1000, 1100):
            with self.subTest(birth=birth):
                self.reloads.clear()
                self.m["write_gemini_account_state"](str(self.root), {"active_email": "old@example.com", "keychain_gen": "created:modified", "pending_panes": ["%1", "%2"], "last_straggler_attempt_at": {"%1": 1}, "logout_armed": False})
                for name in ("antigravity-cli.json", "antigravity-credits.json"):
                    (self.root / name).write_text("{}")
                for now in (2000, 2015, 2030):
                    self.capture("new@example.com", birth, now)
                state = json.loads((self.root / "antigravity-last-account.json").read_text())
                self.assertEqual(state["active_email"], "new@example.com")
                self.assertEqual(state["account_email"], "new@example.com")
                self.assertEqual(state["keychain_gen"], "created:modified")
                self.assertEqual(state["pending_panes"], ["%2"])
                self.assertNotIn("%1", state["last_straggler_attempt_at"])
                self.assertNotIn("reloaded_generations", state)
                self.assertEqual(self.reloads, [[]])
                self.assertFalse((self.root / "antigravity-cli.json").exists())
                self.assertFalse((self.root / "antigravity-credits.json").exists())

    def test_old_callback_cannot_latch_new_generation_before_fresh_process(self):
        self.m["write_gemini_account_state"](str(self.root), {"active_email": "old@example.com", "keychain_gen": "previous"})
        self.capture("old@example.com", 900)
        self.assertEqual(self.m["read_gemini_account_state"](str(self.root))["keychain_gen"], "previous")
        self.capture("new@example.com", 1000)
        self.capture("old@example.com", 900, 2015)
        self.assertEqual(self.m["read_gemini_account_state"](str(self.root))["active_email"], "new@example.com")
        self.assertEqual(self.reloads, [[], ["%1"]])

    def test_metadata_epoch_parsing_is_identical_at_both_owners_and_never_reads_password(self):
        timestamp = "20261221185425Z"
        epoch = rotate.gemini_metadata_timestamp(timestamp)
        self.assertEqual(epoch, 1797879265)
        for probe in (rotate.read_gemini_keychain_generation, self.m["read_gemini_keychain_generation"]):
            with patch.dict(rotate.os.environ, {}, clear=True):
                for encoded in ('"' + timestamp + r'\000"', '0x' + (timestamp + '\0').encode().hex(), '0x' + timestamp.encode().hex() + ' "' + timestamp + '"'):
                    output = '"cdat"<timedate>="20261220000000Z"\n"mdat"<timedate>=' + encoded
                    with patch.object(rotate.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, output, "")) as run:
                        self.assertEqual(probe()[2], epoch)
                        self.assertEqual(run.call_args.args[0], ["/usr/bin/security", "find-generic-password", "-s", "gemini", "-a", "antigravity-unified"])
            for value, expected in (("cdat:a:b@1000", 1000), ("cdat:a:" + timestamp, epoch), ("cdat:a:b@nan", None), ("cdat:a:b@-1", None)):
                with patch.dict(rotate.os.environ, {"HOLY_GEMINI_KEYCHAIN_STATE": value}):
                    self.assertEqual(probe()[2], expected)

    def test_kernel_birth_uses_utc_locale_and_fails_closed(self):
        for probe in (rotate.gemini_process_start_epoch, self.m["gemini_process_start_epoch"]):
            for output, expected in (("Mon Dec 21 18:54:25 2026\n", 1797879265), ("bad", None)):
                with patch.object(rotate.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, output, "")) as run:
                    self.assertEqual(probe(123), expected)
                    self.assertEqual(run.call_args.kwargs["env"]["TZ"], "UTC")
                    self.assertEqual(run.call_args.kwargs["env"]["LC_ALL"], "C")

    def test_callback_ancestry_and_unique_pane_descendant(self):
        table = "10 1 /bin/zsh\n20 10 /bin/agy\n30 20 /bin/sh\n40 30 /usr/bin/python3\n"
        def run(cmd, **kwargs):
            if "-axo" in cmd:
                return subprocess.CompletedProcess(cmd, 0, table, "")
            if "display-message" in cmd:
                self.assertEqual(cmd[:3], ["tmux", "-S", "/fixture/socket"])
                return subprocess.CompletedProcess(cmd, 0, "10\n", "")
            self.assertEqual(cmd, ["/bin/ps", "-p", "20", "-o", "lstart="])
            return subprocess.CompletedProcess(cmd, 0, "Mon Dec 21 18:54:25 2026", "")
        with patch.object(rotate.subprocess, "run", side_effect=run), patch.object(rotate.os, "getppid", return_value=30):
            self.assertEqual(self.m["calling_agy_start_epoch"](), 1797879265)
        with patch.dict(rotate.os.environ, {"TMUX": "/fixture/socket,1,0"}), patch.object(rotate.subprocess, "run", side_effect=run), patch.object(rotate.os, "getppid", return_value=999):
            self.assertEqual(self.m["calling_agy_start_epoch"](), 1797879265)
            table += "21 10 /bin/agy\n"
            self.assertIsNone(self.m["calling_agy_start_epoch"]())

if __name__ == "__main__":
    unittest.main()
