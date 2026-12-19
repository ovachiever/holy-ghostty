"""Readiness fixtures never execute operator CLIs, hooks, login or conversations."""
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import types
import unittest
from unittest.mock import patch

from test_agent import AgentProcess
from test_operations import operation_result

SOURCE = Path(__file__).resolve().parents[2] / "Sources/HolyGhostty/Remote/HostLink/holy_host_bridge.py"
bridge = types.ModuleType("bridge_readiness")
exec(compile(SOURCE.read_text().split("\ntry:\n    raw =", 1)[0], str(SOURCE), "exec"), bridge.__dict__)


class ReadinessTests(unittest.TestCase):
    def test_new_native_auth_commands_are_bounded_and_discard_account_details(self):
        cases = [
            ("droid", (0, b'{"results":[{"id":"auth.verify","status":"pass","email":"PRIVATE"}]}'), "healthy", ["doctor", "--checks", "auth", "--json"]),
            ("droid", (0, b'{"results":[{"id":"auth.verify","status":"warn"}]}'), "missing", ["doctor", "--checks", "auth", "--json"]),
            ("droid", (1, b'{"results":[{"id":"auth.verify","status":"fail"}]}'), "missing", ["doctor", "--checks", "auth", "--json"]),
            ("droid", (0, b'{}'), "unavailable", ["doctor", "--checks", "auth", "--json"]),
            ("cursor", (0, b'Logged in as PRIVATE@example.com'), "healthy", ["status"]),
            ("cursor", (1, b'Not logged in'), "missing", ["status"]),
            ("cursor", (0, b'PRIVATE unexpected response'), "unavailable", ["status"]),
            ("amp", (0, b'* PRIVATE@example.com (U-private)\n'), "healthy", ["account", "list"]),
            ("amp", (0, b'No accounts found'), "missing", ["account", "list"]),
            ("amp", (1, b'network failure PRIVATE'), "unavailable", ["account", "list"]),
        ]
        for runtime, response, expected, arguments in cases:
            with self.subTest(runtime=runtime, response=response):
                start = time.monotonic()
                with patch.object(bridge, "readiness_run", return_value=response) as run:
                    fact = bridge.readiness_native_auth(runtime, "/fixture/cli", str(self.home), start + 60)
                self.assertEqual(fact["state"], expected)
                self.assertEqual(run.call_args.args[0], ["/fixture/cli", *arguments])
                self.assertLessEqual(run.call_args.args[2] - start, 5.1)
                self.assertNotIn("PRIVATE", json.dumps(fact))
        with patch.object(bridge, "readiness_run", return_value=None):
            self.assertEqual(bridge.readiness_native_auth("amp", "/fixture/amp", str(self.home), time.monotonic() + 1)["state"], "unavailable")
        with patch.dict(os.environ, {"AMP_API_KEY": "fixture-private"}), patch.object(bridge, "readiness_run") as run:
            self.assertEqual(bridge.readiness_native_auth("amp", "/fixture/amp", str(self.home), time.monotonic() + 1)["state"], "healthy")
            run.assert_not_called()

    def test_cursor_merge_preserves_user_entries_and_version_and_is_reversible(self):
        helper = "/fixture/home with ' quote/helper"
        command = bridge.shell_quote(helper) + " cursor working user-prompt --native --observer"
        original = {"version": 1, "private": "preserve", "hooks": {"beforeSubmitPrompt": [
            {"command": "agent-do cursor hook", "timeout": 9}, {"command": "user-hook"}]}}
        desired = {"version": 1, "hooks": {"beforeSubmitPrompt": [{"command": command}]}}
        install = lambda root: bridge.merge_hook_document(root, desired, helper, "cursor", {"working"}, False)
        merged = install(original)
        self.assertEqual(merged["hooks"]["beforeSubmitPrompt"][:2], original["hooks"]["beforeSubmitPrompt"])
        self.assertEqual(install(merged), merged)
        self.assertEqual(bridge.merge_hook_document(merged, desired, helper, "cursor", {"working"}, True), original)
        for invalid in ({"version": 2}, {"version": True}, {"hooks": []}, {"hooks": {"stop": ["bad"]}}):
            with self.assertRaises(bridge.Blocked):
                install(invalid)
        self.assertFalse(bridge.owned_hook(command + " ; echo foreign", helper, "cursor", {"working"}))

    def test_droid_merge_preserves_settings_and_other_hooks(self):
        helper = "/fixture/helper"
        desired = {"hooks": {"SessionStart": [{"hooks": [{"type": "command",
            "command": bridge.shell_quote(helper) + " droid idle session-start --native --observer"}]}]}}
        original = {"model": "preserved", "hooks": {"SessionStart": [{"hooks": [
            {"type": "command", "command": "agent-do factory hook"}]}]}}
        merged = bridge.merge_hook_document(original, desired, helper, "droid", {"idle"}, False)
        self.assertEqual(merged["model"], "preserved")
        self.assertEqual(bridge.merge_hook_document(merged, desired, helper, "droid", {"idle"}, False), merged)
        self.assertEqual(bridge.merge_hook_document(merged, desired, helper, "droid", {"idle"}, True), original)

    def setUp(self):
        self.fixture = tempfile.TemporaryDirectory(prefix="holy-readiness-")
        self.addCleanup(self.fixture.cleanup)
        self.home = Path(self.fixture.name).resolve()
        environment = patch.dict(os.environ, {"HOME": str(self.home), "AGENT_DO_HOME": str(self.home / ".agent-do")}, clear=True)
        environment.start()
        self.addCleanup(environment.stop)
        self.command = "'/private/fixture/helper' codex working prompt --native"
        self.desired = {"hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": self.command}]}]}}

    def listing(self, **fields):
        hook = {"eventName": "userPromptSubmit", "command": self.command, "handlerType": "command",
                "matcher": None, "enabled": True, "trustStatus": "trusted", "timeoutSec": 600, "async": False}
        hook.update(fields)
        return {"data": [{"cwd": str(self.home), "hooks": [hook], "errors": []}]}

    def fact(self, listing):
        return bridge.readiness_codex_hooks(listing, self.desired, str(self.home))

    def test_unapproved_upgrade_later_approval_and_revocation(self):
        self.assertEqual(self.fact(self.listing(trustStatus="untrusted"))["code"], "hooks_unapproved")
        self.assertEqual(self.fact(self.listing(trustStatus="modified"))["state"], "stale")
        self.assertEqual(self.fact(self.listing())["state"], "healthy")
        self.assertEqual(self.fact(self.listing(enabled=False))["code"], "hooks_disabled")
        self.assertEqual(self.fact(self.listing(trustStatus="future-status"))["state"], "unavailable")

    def test_notify_success_does_not_prove_hooks_or_exact_identity(self):
        self.assertEqual(self.fact({"data": [{"cwd": str(self.home), "hooks": [], "errors": [], "notify": "success"}]})["code"], "hooks_missing")
        wrong = self.listing()
        wrong["data"][0]["cwd"] = "/another-host-project"
        self.assertEqual(self.fact(wrong)["state"], "unavailable")
        self.assertEqual(self.fact(None)["state"], "unavailable")

    def test_duplicate_or_different_handler_cannot_count_as_current(self):
        self.assertEqual(self.fact(self.listing(command=self.command + " --changed"))["state"], "missing")
        self.assertEqual(self.fact(self.listing(timeoutSec=0))["code"], "hooks_mismatch")
        self.assertEqual(self.fact(self.listing(**{"async": True}))["code"], "hooks_mismatch")
        duplicate = self.listing()
        duplicate["data"][0]["hooks"] *= 2
        self.assertEqual(self.fact(duplicate)["state"], "missing")
        malformed = self.listing()
        malformed["data"][0]["errors"] = [{"message": "fixture-private-secret"}]
        result = self.fact(malformed)
        self.assertEqual(result["state"], "unavailable")
        self.assertNotIn("fixture-private-secret", json.dumps(result))

    def request(self):
        helper = self.home / ".local/share/holy-ghostty/agent-state-hook.sh"
        helper.parent.mkdir(parents=True)
        helper.write_text("#!/bin/sh\n# fixture\n")
        helper.chmod(0o700)
        capabilities = [dict(runtime=runtime, executable=name, release=version, unavailable=["committed-question-or-permission-display"])
            for runtime, name, version in (("claude", "claude", "2.1.332"), ("codex", "codex", "0.157.1"), ("antigravity", "agy", "1.5.17"))]
        manifest = {"protocolVersion": 1, "generationVersion": 11, "lifecycleValues": ["working"],
            "helper": {"relativePath": str(helper.relative_to(self.home)), "content": helper.read_text()},
            "hookDocuments": [{"source": "codex", "relativePath": ".codex/hooks.json", "desiredRoot": self.desired},
                              {"source": "claude", "relativePath": ".claude/settings.json", "desiredRoot": self.desired}],
            "guardedTextDocuments": [], "exactFiles": [], "nativeCapabilities": capabilities}
        paths = {}
        for capability in capabilities:
            name = capability["executable"]
            binary = self.home / name
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o700)
            paths[name] = str(binary)
        return {"manifest": manifest, "directory": str(self.home), "budgetMs": 16000, "readinessExecutables": paths}

    def probe(self, argv, directory, deadline, environment=None, rpc=False):
        name = Path(argv[0]).name
        if "--version" in argv:
            return (0, {"claude": b"2.1.332", "codex": b"codex-cli 0.157.1", "agy": b"1.5.17"}[name])
        if rpc:
            return self.listing(trustStatus="untrusted")
        if name == "claude":
            return (1, b'{"loggedIn":false,"email":"fixture-private-secret"}')
        if name == "codex":
            return (1, b"Not logged in")
        return (1, b"fixture-private-secret")

    def test_three_runtime_snapshot_missing_auth_and_unsupported_events_are_explicit(self):
        request = self.request()
        with patch.object(bridge, "readiness_run", self.probe), patch.dict(os.environ, {"HOME": str(self.home), "AGENT_DO_HOME": str(self.home / ".agent-do")}, clear=True):
            result = bridge.readiness_snapshot(request, str(self.home))
        self.assertEqual([r["runtime"] for r in result["runtimes"]], ["claude", "codex", "antigravity"])
        for row in result["runtimes"]:
            self.assertEqual(row["helper"]["state"], "healthy")
            self.assertEqual(row["authentication"]["state"], "unavailable" if row["runtime"] == "antigravity" else "missing")
            self.assertEqual(row["capabilities"]["state"], "unsupported")
        self.assertEqual(result["runtimes"][1]["hooks"]["code"], "hooks_unapproved")
        self.assertEqual(result["runtimes"][2]["hooks"]["code"], "agy_hooks_missing")
        self.assertNotIn("fixture-private-secret", json.dumps(result))

    def agy_tmux_fixture(self, exit_code=0, request=None):
        request = request or self.request()
        request["readinessSocket"] = "fixture-gui"
        tmux = self.home / "tmux"
        # Model run-shell's client status independently of the job's status.
        tmux.write_text("#!" + sys.executable + "\nimport subprocess,sys\n"
                        "assert sys.argv[1:5] == ['-N', '-L', 'fixture-gui', 'run-shell']\n"
                        + ("sys.exit(1)\n" if exit_code else
                           "r = subprocess.run(sys.argv[5].replace('##', '#'), shell=True, capture_output=True)\n"
                           "assert r.returncode == 0 and not r.stdout and not r.stderr\nsys.exit(0)\n"))
        tmux.chmod(0o700)
        return request, tmux

    def test_antigravity_ssh_fallback_uses_selected_existing_server_and_clean_environment(self):
        request, tmux = self.agy_tmux_fixture()
        agy = self.home / "agy"
        agy.write_text("#!" + sys.executable + "\nimport os,sys\n"
                       "assert sys.argv[1:] == ['models']\n"
                       "assert os.getcwd() == os.environ['HOME']\n"
                       "assert os.environ['USER'] == os.environ['LOGNAME'] == 'fixture user'\n"
                       "assert all(k not in os.environ for k in ['SSH_CLIENT','SSH_CONNECTION','SSH_TTY','TMUX','PRIVATE_TOKEN'])\n"
                       "print('fixture-private-secret')\n")
        calls = []
        run = bridge.readiness_run
        def probe(argv, directory, deadline, environment=None, rpc=False):
            calls.append((argv, deadline))
            if argv[0] == str(tmux):
                return run(argv, directory, deadline, environment)
            return self.probe(argv, directory, deadline, environment, rpc)
        with patch.object(bridge.sys, "platform", "darwin"), patch.object(bridge.shutil, "which", return_value=str(tmux)), \
                patch.object(bridge, "readiness_run", probe), patch.dict(os.environ, {
                    "SSH_CLIENT": "fixture", "SSH_CONNECTION": "fixture", "SSH_TTY": "fixture",
                    "USER": "fixture user", "LOGNAME": "fixture user", "PRIVATE_TOKEN": "must-not-inherit"}):
            row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][2]
        self.assertEqual(row["authentication"], {"state": "healthy", "code": "auth_present"})
        direct = next(c for c in calls if c[0] == [str(agy), "models"])
        fallback = next(c for c in calls if c[0][0] == str(tmux))
        self.assertEqual(direct[1], fallback[1])
        self.assertNotIn("fixture-private-secret", json.dumps(row))
        self.assertFalse((self.home / ".holy-host-link").exists())

    def test_antigravity_missing_server_or_failed_job_never_reports_healthy(self):
        request = self.request()
        for missing in (True, False):
            with self.subTest(missing=missing):
                request, tmux = self.agy_tmux_fixture(exit_code=1 if missing else 0, request=request)
                (self.home / "agy").write_text("#!/bin/sh\necho fixture-private-secret\nexit 36\n")
                run = bridge.readiness_run
                def probe(argv, directory, deadline, environment=None, rpc=False):
                    if argv[0] == str(tmux):
                        return run(argv, directory, deadline, environment)
                    return self.probe(argv, directory, deadline, environment, rpc)
                with patch.object(bridge.sys, "platform", "darwin"), patch.object(bridge.shutil, "which", return_value=str(tmux)), \
                        patch.object(bridge, "readiness_run", probe):
                    row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][2]
                self.assertEqual(row["authentication"], {"state": "unavailable", "code": "auth_unverified"})
                self.assertNotIn("fixture-private-secret", json.dumps(row))
                self.assertFalse((self.home / ".holy-host-link").exists())

    def test_antigravity_fallback_is_only_for_failed_darwin_probe_outside_tmux(self):
        request = self.request()
        for platform, tmux, status in (("linux", "", 36), ("darwin", "/fixture,1,0", 36), ("darwin", "", 0)):
            with self.subTest(platform=platform, tmux=tmux, status=status):
                def probe(argv, *args, **kwargs):
                    return (status, b"") if "models" in argv else self.probe(argv, *args, **kwargs)
                with patch.object(bridge.sys, "platform", platform), patch.dict(os.environ, {"TMUX": tmux}), \
                        patch.object(bridge, "readiness_run", probe), patch.object(bridge, "readiness_agy_tmux") as fallback:
                    bridge.readiness_snapshot(request, str(self.home))
                fallback.assert_not_called()

    def test_antigravity_fallback_rejects_invalid_socket_or_expired_deadline(self):
        for socket in ("", "../holy", "bad\nname", None, "x" * 256):
            with self.subTest(socket=socket), patch.object(bridge, "readiness_run") as run:
                self.assertIsNone(bridge.readiness_agy_tmux("/unused", str(self.home), time.monotonic() + 1, {}, str(self.home), socket))
                run.assert_not_called()
        with patch.object(bridge, "readiness_run") as run:
            self.assertIsNone(bridge.readiness_agy_tmux("/unused", str(self.home), time.monotonic() - 1, {}, str(self.home), "fixture-gui"))
            run.assert_not_called()

    def test_antigravity_fallback_still_invalidates_changed_configuration(self):
        request = self.request()
        def fallback(*args):
            settings = self.home / ".gemini/antigravity-cli/settings.json"
            settings.parent.mkdir(parents=True)
            settings.write_text("{}")
            return (0, b"")
        with patch.object(bridge.sys, "platform", "darwin"), patch.object(bridge, "readiness_run", self.probe), \
                patch.object(bridge, "readiness_agy_tmux", fallback):
            row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][2]
        self.assertEqual(row["authentication"], {"state": "stale", "code": "config_changed"})

    def test_antigravity_server_job_has_its_own_deadline(self):
        request, tmux = self.agy_tmux_fixture()
        agy = self.home / "agy"
        agy.write_text("#!" + sys.executable + "\nimport time\ntime.sleep(30)\n")
        run = bridge.readiness_run
        def delayed_client(argv, directory, deadline, environment=None):
            # Let the client outlive the inner deadline to observe server cleanup.
            return run(argv, directory, deadline + 2, environment)
        clock = time.monotonic
        start = clock()
        # macOS Python 3.9's monotonic origin differs per process. Simulate an
        # old bridge even when this fixture is the first test in a fresh process.
        with patch.object(bridge.shutil, "which", return_value=str(tmux)), patch.object(bridge, "readiness_run", delayed_client), \
                patch.object(bridge.time, "monotonic", side_effect=lambda: clock() + 3600):
            self.assertIsNone(bridge.readiness_agy_tmux(str(agy), str(self.home), start + 3600 + .3, {}, str(self.home), "fixture-gui"))
        self.assertLess(clock() - start, 2)

    def test_antigravity_fallback_quotes_shell_and_tmux_format_metacharacters(self):
        _, tmux = self.agy_tmux_fixture()
        agy = self.home / "agy 'literal #{pid}"
        agy.write_text("#!/bin/sh\nexit 0\n")
        agy.chmod(0o700)
        with patch.object(bridge.shutil, "which", return_value=str(tmux)):
            result = bridge.readiness_agy_tmux(str(agy), str(self.home), time.monotonic() + 2, {}, str(self.home), "fixture-gui")
        self.assertEqual(result, (0, b""))

    def test_helper_mismatch_and_remote_path_do_not_borrow_local_success(self):
        request = self.request()
        helper = self.home / request["manifest"]["helper"]["relativePath"]
        helper.write_text("outdated helper")
        request["readinessExecutables"]["codex"] = "/missing-on-execution-host/codex"
        with patch.object(bridge, "readiness_run", self.probe):
            result = bridge.readiness_snapshot(request, str(self.home))
        self.assertEqual(result["runtimes"][1]["binary"]["state"], "missing")
        self.assertTrue(all(r["helper"]["state"] == "stale" for r in result["runtimes"]))
        helper.unlink()
        with patch.object(bridge, "readiness_run", self.probe):
            result = bridge.readiness_snapshot(request, str(self.home))
        self.assertTrue(all(r["helper"]["state"] == "missing" for r in result["runtimes"]))

    def test_cli_update_invalidates_capability_and_approval_health(self):
        request = self.request()
        calls = []
        def changed(argv, *args, **kwargs):
            calls.append(argv)
            if "--version" in argv:
                return (0, b"9.9.9")
            if kwargs.get("rpc"):
                return self.listing()
            return self.probe(argv, *args, **kwargs)
        with patch.object(bridge, "readiness_run", changed):
            result = bridge.readiness_snapshot(request, str(self.home))
        self.assertTrue(all(r["capabilities"]["state"] == "stale" for r in result["runtimes"]))
        claude, codex, agy = result["runtimes"]
        self.assertEqual(claude["hooks"]["code"], "hooks_missing")
        self.assertEqual(claude["authentication"]["code"], "auth_required")
        self.assertEqual(codex["hooks"], {"state": "stale", "code": "release_unverified"})
        self.assertEqual(codex["authentication"]["code"], "auth_required")
        self.assertEqual(agy["hooks"]["code"], "agy_hooks_missing")
        self.assertTrue(any("models" in argv for argv in calls))

    def test_codex_upgrade_preserves_actionable_native_hook_findings(self):
        request = self.request()
        for fields, code in (({"trustStatus": "untrusted"}, "hooks_unapproved"),
                             ({"trustStatus": "modified"}, "hooks_changed"),
                             ({"enabled": False}, "hooks_disabled"),
                             ({"command": "different command"}, "hooks_missing"),
                             ({"timeoutSec": 0}, "hooks_mismatch")):
            with self.subTest(code=code):
                def upgraded(argv, *args, **kwargs):
                    if Path(argv[0]).name == "codex" and "--version" in argv:
                        return (0, b"codex-cli 0.157.2")
                    if kwargs.get("rpc"):
                        return self.listing(**fields)
                    return self.probe(argv, *args, **kwargs)
                with patch.object(bridge, "readiness_run", upgraded):
                    row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][1]
                self.assertEqual(row["version"], "0.157.2")
                self.assertEqual(row["capabilities"], {"state": "stale", "code": "release_unverified"})
                self.assertEqual(row["hooks"]["code"], code)
                self.assertEqual(row["authentication"]["code"], "auth_required")

    def test_antigravity_upgrade_checks_registration_independently_of_release(self):
        request = self.request()
        location = self.home / ".agent-do/install-path"
        location.parent.mkdir()
        location.write_text(str(self.home / "agent-do-source"))
        for ready in (True, False):
            with self.subTest(ready=ready):
                calls = []
                def upgraded(argv, *args, **kwargs):
                    calls.append(argv)
                    if Path(argv[0]).name == "agy" and "--version" in argv:
                        return (0, b"agy 1.5.18")
                    if "agent-do-antigravity-register.py" in argv[1]:
                        return (0, json.dumps({"contract": "antigravity-hooks-status/1", "ready": ready}).encode())
                    if "models" in argv:
                        return (0, b"fixture-private-secret")
                    return self.probe(argv, *args, **kwargs)
                with patch.object(bridge, "readiness_run", upgraded):
                    row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][2]
                self.assertEqual(row["version"], "1.5.18")
                self.assertEqual(row["capabilities"], {"state": "stale", "code": "release_unverified"})
                self.assertEqual(row["integration"], {"state": "healthy", "code": "integration_current"} if ready else
                                 {"state": "missing", "code": "agy_hooks_missing"})
                self.assertEqual(row["hooks"], {"state": "stale", "code": "release_unverified"} if ready else
                                 {"state": "missing", "code": "agy_hooks_missing"})
                self.assertEqual(row["authentication"]["code"], "auth_present")
                self.assertEqual(sum("agent-do-antigravity-register.py" in argv[1] for argv in calls), 1)
                self.assertNotIn("fixture-private-secret", json.dumps(row))

    def test_integration_requires_actual_runtime_hook_documents(self):
        request = self.request()
        for runtime, index, relative in (("claude", 0, ".claude/settings.json"), ("codex", 1, ".codex/hooks.json")):
            settings = self.home / relative
            settings.parent.mkdir(exist_ok=True)
            for content, expected in ((None, "missing"), ({}, "missing"),
                                      ({"hooks": {"UserPromptSubmit": [{"hooks": [{"command": "outdated"}]}]}}, "missing"),
                                      ({"hooks": []}, "unavailable"), (self.desired, "healthy")):
                with self.subTest(runtime=runtime, content=content):
                    if content is not None:
                        settings.write_text(json.dumps(content))
                    with patch.object(bridge, "readiness_run", self.probe):
                        row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][index]
                    self.assertEqual(row["integration"]["state"], expected)
                    self.assertEqual(row["integration"]["code"], "integration_current" if expected == "healthy" else "integration_missing")

    def test_codex_integration_requires_notify_adapter_and_guarded_configuration(self):
        request = self.request()
        manifest = request["manifest"]
        adapter = {"id": "codex-notify", "relativePath": ".local/share/holy-ghostty/codex-notify.py", "content": "# current fixture\n"}
        guarded = {"id": "codex-notify-config", "relativePath": ".codex/config.toml", "guardedTopLevelKey": "notify",
                   "ownershipMarker": "# fixture v11", "ownershipMarkerPrefix": "# fixture v", "desiredLine": 'notify = ["fixture"]'}
        manifest["exactFiles"] = [adapter, {"id": "opencode", "relativePath": "unrelated-missing-file", "content": "unrelated"}]
        manifest["guardedTextDocuments"] = [guarded]
        settings = self.home / ".codex/hooks.json"
        settings.parent.mkdir()
        settings.write_text(json.dumps(self.desired))
        files = {self.home / adapter["relativePath"]: adapter["content"],
                 self.home / guarded["relativePath"]: guarded["ownershipMarker"] + "\n" + guarded["desiredLine"] + "\n"}
        for path, content in files.items():
            path.write_text(content)
        for absent in (None, *files):
            with self.subTest(absent=absent):
                if absent:
                    absent.unlink()
                with patch.object(bridge, "readiness_run", self.probe):
                    row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][1]
                self.assertEqual(row["integration"]["code"], "integration_missing" if absent else "integration_current")
                if absent:
                    absent.write_text(files[absent])

    def test_claude_configured_and_antigravity_registered_keep_native_limits(self):
        request = self.request()
        settings = self.home / ".claude/settings.json"
        settings.parent.mkdir()
        settings.write_text(json.dumps(self.desired))
        location = self.home / ".agent-do/install-path"
        location.parent.mkdir()
        location.write_text(str(self.home / "agent-do-source"))
        def configured(argv, *args, **kwargs):
            if "--json" in argv and "status" in argv and Path(argv[0]).name != "claude":
                return (0, b'{"contract":"antigravity-hooks-status/1","ready":true}')
            if "--version" not in argv and Path(argv[0]).name == "claude":
                return (0, b'{"loggedIn":true,"email":"fixture-private-secret"}')
            if "models" in argv:
                return (0, b"fixture-private-secret")
            return self.probe(argv, *args, **kwargs)
        with patch.object(bridge, "readiness_run", configured), patch.dict(os.environ, {"HOME": str(self.home)}, clear=True):
            result = bridge.readiness_snapshot(request, str(self.home))
        claude, _, agy = result["runtimes"]
        self.assertEqual(claude["authentication"]["state"], "healthy")
        self.assertEqual(claude["integration"]["code"], "integration_current")
        self.assertEqual(claude["hooks"], {"state": "unavailable", "code": "hooks_native_review"})
        self.assertEqual(agy["hooks"]["code"], "hooks_configured")
        self.assertEqual(agy["integration"], {"state": "healthy", "code": "integration_current"})
        self.assertEqual(agy["authentication"]["state"], "healthy")
        self.assertEqual(agy["capabilities"]["state"], "unsupported")
        self.assertNotIn("fixture-private-secret", json.dumps(result))

    def test_custom_config_cannot_borrow_default_configuration_health(self):
        request = self.request()
        def upgraded(argv, *args, **kwargs):
            if Path(argv[0]).name == "codex" and "--version" in argv:
                return (0, b"0.157.2")
            return self.probe(argv, *args, **kwargs)
        with patch.object(bridge, "readiness_run", upgraded), patch.dict(os.environ, {"CODEX_HOME": str(self.home / "custom-codex")}):
            row = bridge.readiness_snapshot(request, str(self.home))["runtimes"][1]
        self.assertEqual(row["integration"]["code"], "config_override")
        self.assertEqual(row["hooks"]["code"], "config_override")
        self.assertEqual(row["capabilities"]["code"], "release_unverified")
        self.assertEqual(row["authentication"]["state"], "unavailable")

    def opencode(self, version="2.5.1", auth=(0, b'[{"id":"a","name":"fixture-private-secret","connections":[{"type":"env"}]}]'),
                 installed="// current plugin\n", environment=None):
        with tempfile.TemporaryDirectory(dir=self.home) as root:
            home = Path(root)
            binary = home / "opencode"
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o700)
            plugin = home / ".config/opencode/plugins/holy-agent-state.ts"
            plugin.parent.mkdir(parents=True)
            if installed is not None:
                plugin.write_text(installed)
            manifest = {"protocolVersion": 1, "generationVersion": 17, "lifecycleValues": ["working"],
                "helper": {"relativePath": "helper.sh", "content": "fixture"}, "hookDocuments": [], "guardedTextDocuments": [],
                "exactFiles": [{"id": "opencode", "relativePath": str(plugin.relative_to(home)), "content": "// current plugin\n"}],
                "nativeCapabilities": [{"runtime": "opencode", "executable": "opencode", "release": "2.5.1", "unavailable": []}]}
            calls = []
            def run(argv, *args, **kwargs):
                calls.append(argv[1:])
                if "auth" in argv:
                    self.assertGreater(args[1] - time.monotonic(), 5.5)
                    self.assertLessEqual(args[1] - time.monotonic(), 6)
                return (0, b"opencode v" + version.encode()) if "--version" in argv else auth
            with patch.object(bridge, "readiness_run", run), patch.dict(os.environ, environment(home) if environment else {}):
                result = bridge.readiness_snapshot({"manifest": manifest, "directory": str(home), "budgetMs": 16000,
                    "readinessExecutables": {"opencode": str(binary)}}, str(home))
            self.assertNotIn("fixture-private-secret", json.dumps(result))
            return result["runtimes"][0], calls

    def test_opencode_current_release_plugin_and_credentials_are_healthy(self):
        row, calls = self.opencode()
        self.assertEqual((row["runtime"], row["version"]), ("opencode", "2.5.1"))
        self.assertEqual(row["binary"]["code"], "executable_current")
        self.assertEqual(row["integration"], {"state": "healthy", "code": "integration_current"})
        self.assertEqual(row["hooks"], {"state": "healthy", "code": "hooks_configured"})
        self.assertEqual(row["authentication"], {"state": "healthy", "code": "auth_present"})
        self.assertEqual(row["capabilities"], {"state": "healthy", "code": "events_supported"})
        # A readiness check must never start the shared background service.
        self.assertEqual(calls, [["--version"], ["auth", "list", "--standalone", "--format", "json"]])

    def test_opencode_without_credentials_or_with_an_unreadable_list_is_never_healthy(self):
        for auth, code in (((0, b"[]"), "auth_required"), ((0, b'[{"connections":[]}]'), "auth_required"),
                           ((0, b"No authenticated integrations"), "auth_unverified"), ((0, b'["a"]'), "auth_unverified"),
                           ((0, b"{}"), "auth_unverified"), ((1, b"[]"), "auth_unverified"), (None, "auth_unverified")):
            with self.subTest(auth=auth):
                self.assertEqual(self.opencode(auth=auth)[0]["authentication"]["code"], code)

    def test_opencode_version_one_is_unsupported_and_other_version_two_releases_are_unverified(self):
        for version in ("1.19.5", "0.9.0"):
            row, calls = self.opencode(version=version)
            self.assertEqual(row["version"], version)
            self.assertEqual(row["binary"], {"state": "unsupported", "code": "version_unsupported"})
            self.assertEqual(row["capabilities"], {"state": "unsupported", "code": "events_unsupported"})
            self.assertNotEqual(row["hooks"]["state"], "healthy")
            self.assertEqual(calls, [["--version"]])
        for version in ("2.0.0", "2.6.0", "10.0.0"):
            row, _ = self.opencode(version=version)
            self.assertEqual(row["capabilities"], {"state": "stale", "code": "release_unverified"})
            self.assertEqual(row["hooks"], {"state": "stale", "code": "release_unverified"})
            self.assertEqual(row["authentication"]["code"], "auth_present")

    def test_opencode_missing_or_version_one_plugin_needs_repair(self):
        for installed in (None, 'import type { Plugin } from "@opencode-ai/plugin"\n', "// current plugin\n// edited\n"):
            with self.subTest(installed=installed):
                row, _ = self.opencode(installed=installed)
                self.assertEqual(row["integration"], {"state": "missing", "code": "integration_missing"})
                self.assertEqual(row["hooks"], {"state": "missing", "code": "hooks_missing"})

    def test_opencode_custom_configuration_folder_needs_native_review(self):
        cases = ((lambda home: {"XDG_CONFIG_HOME": str(home / "xdg")}, True),
                 (lambda home: {"OPENCODE_CONFIG_DIR": str(home / ".config/opencode-ohmy")}, True),
                 (lambda home: {"XDG_CONFIG_HOME": str(home / ".config"), "OPENCODE_CONFIG_DIR": ""}, False),
                 (lambda home: {"XDG_CONFIG_HOME": str(home / "xdg"), "OPENCODE_CONFIG_DIR": str(home / ".config/opencode")}, False))
        for index, (environment, custom) in enumerate(cases):
            with self.subTest(index=index):
                row, _ = self.opencode(environment=environment)
                self.assertEqual(row["integration"]["code"], "config_override" if custom else "integration_current")
                self.assertEqual(row["hooks"]["code"], "config_override" if custom else "hooks_configured")

    def test_config_change_during_probe_invalidates_only_its_runtime(self):
        request = self.request()
        cases = (("claude", ".claude/settings.local.json"), ("codex", ".codex/config.toml"),
                 ("agy", ".gemini/antigravity-cli/settings.json"), ("agy", ".gemini/settings.json"),
                 ("agy", ".agent-do/install-path"))
        for executable, relative in cases:
            with self.subTest(executable=executable, path=relative):
                def update(argv, *args, **kwargs):
                    if Path(argv[0]).name == executable and "--version" in argv:
                        config = self.home / relative
                        config.parent.mkdir(parents=True, exist_ok=True)
                        config.write_text("changed during check")
                    return self.probe(argv, *args, **kwargs)
                with patch.object(bridge, "readiness_run", update):
                    rows = bridge.readiness_snapshot(request, str(self.home))["runtimes"]
                runtime = "antigravity" if executable == "agy" else executable
                for row in rows:
                    for key in ("binary", "helper", "integration", "hooks", "authentication"):
                        if row["runtime"] == runtime:
                            self.assertEqual(row[key], {"state": "stale", "code": "config_changed"})
                        else:
                            self.assertNotEqual(row[key]["code"], "config_changed")

    def test_completed_runtime_is_not_invalidated_by_a_later_probe(self):
        request = self.request()
        def update(argv, *args, **kwargs):
            if Path(argv[0]).name == "codex" and "login" in argv:
                settings = self.home / ".claude/settings.local.json"
                settings.parent.mkdir()
                settings.write_text("{}")
            return self.probe(argv, *args, **kwargs)
        with patch.object(bridge, "readiness_run", update):
            rows = bridge.readiness_snapshot(request, str(self.home))["runtimes"]
        self.assertTrue(all(row["hooks"]["code"] != "config_changed" for row in rows))

    def test_antigravity_ancestor_settings_change_is_detected(self):
        request = self.request()
        project = self.home / "workspace/nested/project"
        project.mkdir(parents=True)
        request["directory"] = str(project)
        def update(argv, *args, **kwargs):
            if Path(argv[0]).name == "agy" and "--version" in argv:
                settings = project.parent / ".gemini/settings.json"
                settings.parent.mkdir()
                settings.write_text("{}")
            return self.probe(argv, *args, **kwargs)
        with patch.object(bridge, "readiness_run", update):
            rows = bridge.readiness_snapshot(request, str(self.home))["runtimes"]
        self.assertTrue(all(row["hooks"]["code"] != "config_changed" for row in rows[:2]))
        self.assertEqual(rows[2]["hooks"]["code"], "config_changed")

    def test_native_rpc_lifecycle_lists_only_and_never_grants_approval(self):
        program = self.home / "rpc.py"
        trace = self.home / "methods.jsonl"
        program.write_text('''import json,sys
for line in sys.stdin:
    r=json.loads(line)
    with open(sys.argv[1],"a") as f: f.write(r["method"]+"\\n")
    if r["method"]=="initialize": print(json.dumps({"id":1,"result":{}}),flush=True)
    if r["method"]=="hooks/list": print(json.dumps({"id":2,"result":{"data":[]}}),flush=True)
''')
        result = bridge.readiness_run([sys.executable, str(program), str(trace)], str(self.home), time.monotonic() + 2, rpc=True)
        self.assertEqual(result, {"data": []})
        self.assertEqual(trace.read_text().splitlines(), ["initialize", "initialized", "hooks/list"])

    def test_host_link_overwrites_client_executable_paths_with_execution_host_resolution(self):
        request = self.request()
        for name in ("claude", "codex", "agy"):
            (self.home / name).write_text("#!/bin/sh\nprintf '9.9.9\\n'\n")
        request["readinessExecutables"] = {name: "/foreign-client/" + name for name in ("claude", "codex", "agy")}
        request.update(action="inspect", readiness=True, expectedHome=str(self.home))
        helper = AgentProcess(environment={"HOME": str(self.home), "PATH": str(self.home) + ":/usr/bin:/bin:/opt/homebrew/bin"})
        try:
            identity = operation_result(helper, 1, "bridge.home", {})
            args = {"expected_home": identity["home"], "uid": identity["uid"], "host_boot_id": identity["host_boot_id"]}
            response = operation_result(helper, 2, "bridge.probe", args, body=json.dumps(request).encode())
            result = json.loads(response["stdout"])
            self.assertIn("directory", result, result)
            self.assertEqual(result["directory"], str(self.home))
            for row in result["runtimes"]:
                name = "agy" if row["runtime"] == "antigravity" else row["runtime"]
                self.assertEqual(row["executable"], str(self.home / name))
                self.assertEqual(row["version"], "9.9.9")
                self.assertEqual(row["capabilities"]["state"], "stale")
            self.assertFalse((self.home / ".holy-host-link/bridge-transaction.json").exists())
        finally:
            helper.close()

    def test_probe_time_and_output_are_bounded(self):
        start = time.monotonic()
        self.assertIsNone(bridge.readiness_run([sys.executable, "-c", "import time; time.sleep(30)"], str(self.home), start + .1))
        self.assertLess(time.monotonic() - start, 2)
        self.assertIsNone(bridge.readiness_run([sys.executable, "-c", "print('x'*300000)"], str(self.home), time.monotonic() + 2))

    def test_incompatible_rpc_reply_or_early_exit_is_unavailable(self):
        for program in ("print('9.9.9')", "print('null')", "print('[]')", "pass"):
            with self.subTest(program=program):
                self.assertIsNone(bridge.readiness_run([sys.executable, "-c", program],
                    str(self.home), time.monotonic() + 2, rpc=True))


if __name__ == "__main__":
    unittest.main()
