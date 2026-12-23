"""Exact recovery evidence: recorded native facts and owned Host Link tmux fixtures."""
import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock
import uuid

from private_home import BASE, environment, unlink_tmux_socket
from test_agent import agent, AgentProcess
from test_operations import operation_result


# mn-0f4952 owns OpenCode's hook admission in holy_host_hook.py. Until it is on
# this branch the real admission code runs here with that one entry supplied;
# afterwards this changes nothing.
opencode_admitted = mock.patch.dict(agent.HOOK_RUNTIMES, {"opencode": "opencode"})


@opencode_admitted
class RecoveryEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.attempt = str(uuid.uuid4())
        self.conversation = str(uuid.uuid4())
        self.facts = dict.fromkeys(agent.RESTORE_FACTS, "")
        self.facts.update(pane_id="%3", pane_pid="200", pane_tty="/dev/ttys003",
                          pane_dead="0", pane_current_path="/project", pid="100",
                          start_time="1700000000", socket_path="/recorded/private/socket")
        self.facts.update({"@holy_restore_attempt_v1": self.attempt,
                           "@holy_agent_state_owner_v1": "holy"})
        self.rows = {
            300: dict(pid=300, parent=200, tty="ttys003", start="native-start", name="codex"),
            200: dict(pid=200, parent=100, tty="ttys003", start="pane-start", name="zsh"),
            100: dict(pid=100, parent=1, tty="??", start="server-start", name="tmux")}

    def native(self, runtime="codex", conversation=None):
        source = "gemini" if runtime == "antigravity" else runtime
        self.rows[300]["name"] = "agy" if runtime == "antigravity" else runtime
        self.facts["@holy_runtime"] = runtime
        conversation = conversation or self.conversation
        owner = agent.hook_binding(source, conversation,
            {"TMUX": "/recorded/private/socket,100,0", "TMUX_PANE": "%3"},
            self.facts, self.rows, 300)
        self.facts[agent.HOOK_OWNER] = owner
        self.facts[agent.HOOK_METADATA] = agent.hook_metadata_wire(owner, source, 1000,
            {"conversation": conversation, "cwd": "/project", "hook_event_name": "SessionStart"})

    def verdict(self, runtime="codex"):
        return agent.restore_verdict(self.facts, self.rows, self.attempt, runtime, self.conversation, "/project")

    def test_new_runtime_requests_remain_unconfirmed_without_native_evidence(self):
        for runtime in ("droid", "cursor", "amp"):
            with self.subTest(runtime=runtime):
                self.setUp()
                self.conversation = "T-" + str(uuid.uuid4()) if runtime == "amp" else str(uuid.uuid4())
                agent.restore_request(self.attempt, runtime, self.conversation, "/project")
                self.assertEqual(self.verdict(runtime)["outcome"], "unconfirmed")
                with self.assertRaises(ValueError):
                    agent.restore_request(self.attempt, runtime, "id;injection", "/project")
                self.facts["@holy_restore_exit_v1"] = self.attempt + "|1"
                self.assertEqual(self.verdict(runtime)["outcome"], "rejected")

    def test_new_runtime_native_facts_reject_wrong_conversations_and_dead_producers(self):
        for runtime in ("droid", "cursor", "amp"):
            with self.subTest(runtime=runtime):
                self.setUp()
                self.conversation = "T-" + str(uuid.uuid4()) if runtime == "amp" else str(uuid.uuid4())
                # Recorded facts exercise the restore consumer directly. Native
                # hook admission remains the lifecycle adapter's responsibility.
                owner = "v1|fixture|100|server|%3|300|" + agent.hook_start_token(self.rows[300]) + "|fixture"
                self.facts[agent.HOOK_OWNER] = owner
                metadata = dict(owner=owner, source=runtime, conversation="wrong-conversation",
                                cwd="/project", observed_ms=1000)
                self.facts[agent.HOOK_METADATA] = base64.b64encode(json.dumps(metadata).encode()).decode()
                self.assertEqual(self.verdict(runtime)["outcome"], "rejected")
                metadata["conversation"] = self.conversation
                self.facts[agent.HOOK_METADATA] = base64.b64encode(json.dumps(metadata).encode()).decode()
                self.rows.pop(300)
                self.assertEqual(self.verdict(runtime)["outcome"], "rejected")

    def test_each_runtime_requires_its_exact_native_conversation_and_directory(self):
        for runtime in ("claude", "codex", "antigravity", "opencode"):
            with self.subTest(runtime=runtime):
                self.setUp()
                if runtime == "opencode":
                    self.conversation = "ses_d8613e73effe43hu5aPKhDjRe5"
                self.native(runtime)
                value = self.verdict(runtime)
                self.assertEqual(value["outcome"], "confirmed")
                self.assertEqual(value["conversation"], self.conversation)
                self.assertEqual(value["directory"], "/project")
                self.assertEqual(value["source"], "gemini" if runtime == "antigravity" else runtime)

    def test_live_shell_and_delayed_hook_are_unconfirmed_until_exact_native_evidence(self):
        self.assertEqual(self.verdict()["outcome"], "unconfirmed")
        self.native()
        self.assertEqual(self.verdict()["outcome"], "confirmed")

    def test_explicit_provider_rejection_wins_over_stale_native_hook_and_live_shell(self):
        self.native()
        self.facts["@holy_restore_exit_v1"] = self.attempt + "|2"
        value = self.verdict()
        self.assertEqual(value["outcome"], "rejected")
        self.assertIn("status 2", value["reason"])
        self.assertEqual(self.facts["pane_dead"], "0")

    def test_wrong_conversation_and_wrong_provider_never_confirm(self):
        self.native(conversation=str(uuid.uuid4()))
        self.assertEqual(self.verdict()["outcome"], "rejected")
        self.setUp()
        self.native("claude")
        self.assertEqual(self.verdict()["outcome"], "conflict")

    def test_opencode_never_confirms_another_conversation_directory_or_dead_process(self):
        for mutation, outcome in (("conversation", "rejected"), ("cwd", "unconfirmed"), ("missing", "rejected"),
                                  ("pid_reuse", "rejected"), ("ended", "rejected"), ("no_evidence", "unconfirmed"),
                                  ("provider", "conflict")):
            with self.subTest(mutation=mutation):
                self.setUp()
                self.conversation = "ses_d8613e73effe43hu5aPKhDjRe5"
                self.native("codex" if mutation == "provider" else "opencode",
                            "ses_d8614c410ffeVqcJgjpsf4DiKq" if mutation == "conversation" else None)
                if mutation == "missing":
                    self.rows.pop(300)
                elif mutation == "pid_reuse":
                    self.rows[300]["start"] = "replacement"
                elif mutation == "no_evidence":
                    self.facts[agent.HOOK_METADATA] = ""
                elif mutation in ("cwd", "ended"):
                    metadata = agent.hook_decode_metadata(self.facts[agent.HOOK_METADATA])
                    metadata.update({"ended": True} if mutation == "ended" else {"cwd": "/umbrella"})
                    self.facts[agent.HOOK_METADATA] = base64.b64encode(json.dumps(metadata).encode()).decode()
                self.assertEqual(self.verdict("opencode")["outcome"], outcome)

    def test_only_antigravity_conversations_must_be_uuids(self):
        agent.restore_request(self.attempt, "opencode", "ses_d8613e73effe43hu5aPKhDjRe5", "/project")
        with self.assertRaises(ValueError):
            agent.restore_request(self.attempt, "antigravity", "ses_d8613e73effe43hu5aPKhDjRe5", "/project")
        with self.assertRaises(ValueError):
            agent.restore_request(self.attempt, "opencode", "ses_x; rm -rf /", "/project")

    def test_live_opencode_pane_names_its_conversation(self):
        self.conversation = "ses_d8613e73effe43hu5aPKhDjRe5"
        self.native("opencode")
        value = agent.restore_live_identity(self.facts, self.rows)
        self.assertEqual((value["live_runtime"], value["live_conversation"]), ("opencode", self.conversation))

    def test_stale_process_pid_reuse_ended_owner_and_missing_process_never_confirm(self):
        for mutation in ("pid_reuse", "missing", "pane_replaced", "ended", "cwd"):
            with self.subTest(mutation=mutation):
                self.setUp()
                self.native()
                if mutation == "pid_reuse":
                    self.rows[300]["start"] = "replacement"
                elif mutation == "missing":
                    self.rows.pop(300)
                elif mutation == "pane_replaced":
                    self.facts["pane_pid"] = "201"
                else:
                    metadata = agent.hook_decode_metadata(self.facts[agent.HOOK_METADATA])
                    metadata.update({"ended": True} if mutation == "ended" else {"cwd": "/umbrella"})
                    self.facts[agent.HOOK_METADATA] = base64.b64encode(json.dumps(metadata).encode()).decode()
                self.assertNotEqual(self.verdict()["outcome"], "confirmed")

    def test_foreign_attempt_and_malformed_metadata_fail_closed(self):
        self.native()
        self.facts["@holy_restore_attempt_v1"] = str(uuid.uuid4())
        self.assertEqual(self.verdict()["outcome"], "conflict")
        self.facts["@holy_restore_attempt_v1"] = self.attempt
        self.facts[agent.HOOK_METADATA] = "not-base64"
        self.assertEqual(self.verdict()["outcome"], "unconfirmed")

    def test_live_identity_requires_current_native_owner_not_a_stale_register(self):
        self.native()
        value = agent.restore_live_identity(self.facts, self.rows)
        self.assertEqual(value["live_conversation"], self.conversation)
        self.assertEqual(value["live_runtime"], "codex")
        for mutation in ("missing", "reused", "ended", "runtime", "malformed"):
            with self.subTest(mutation=mutation):
                self.setUp()
                self.native()
                if mutation == "missing":
                    self.rows.pop(300)
                elif mutation == "reused":
                    self.rows[300]["start"] = "another-process"
                elif mutation == "runtime":
                    self.facts["@holy_runtime"] = "claude"
                elif mutation == "malformed":
                    self.facts[agent.HOOK_METADATA] = "invalid"
                else:
                    metadata = agent.hook_decode_metadata(self.facts[agent.HOOK_METADATA])
                    metadata["ended"] = True
                    self.facts[agent.HOOK_METADATA] = base64.b64encode(json.dumps(metadata).encode()).decode()
                with self.assertRaises((ValueError, agent.HookRefused)):
                    agent.restore_live_identity(self.facts, self.rows)

    def test_intentional_shell_requires_attempt_and_actual_directory(self):
        self.assertEqual(self.verdict("shell")["outcome"], "confirmed")
        self.facts["pane_current_path"] = "/umbrella"
        self.assertEqual(self.verdict("shell")["outcome"], "unconfirmed")

    def test_pinned_agy_without_forwarded_cwd_remains_explicitly_unconfirmed(self):
        self.native("antigravity")
        metadata = agent.hook_decode_metadata(self.facts[agent.HOOK_METADATA])
        metadata.pop("cwd")
        self.facts[agent.HOOK_METADATA] = base64.b64encode(json.dumps(metadata).encode()).decode()
        value = self.verdict("antigravity")
        self.assertEqual(value["outcome"], "unconfirmed")
        self.assertIn("did not report a project directory", value["reason"])


class OwnedRecoveryFixture:
    """The command boundary, including cleanup, enforces ownership before exec."""
    def __init__(self, native=False, runtime="codex"):
        self.runtime = runtime
        self.run_id = str(uuid.uuid4())
        self.socket = "holy-restore-test-" + uuid.uuid4().hex
        self.home = Path(tempfile.mkdtemp(prefix="restore-", dir=BASE)).resolve()
        self.marker = self.home / ".owner"
        self.marker.write_text(self.run_id)
        self.env = environment(self.home)
        self.tmux = shutil.which("tmux")
        if not self.tmux:
            raise RuntimeError("tmux is required for the owned Restore fixture")
        self.name = "recovery"
        self.native_executable = self.home / runtime
        if native:
            source = self.home / "native-fixture.c"
            source.write_text("#include <unistd.h>\nint main(void) { sleep(300); return 0; }\n")
            subprocess.run(["/usr/bin/cc", str(source), "-o", str(self.native_executable)],
                           check=True, env=self.env, capture_output=True, timeout=30)
        self.identity = None
        self.require(self.socket, self.name)
        socket_path = Path("/private/tmp") / ("tmux-" + str(os.getuid())) / self.socket
        if socket_path.exists():
            raise RuntimeError("Refusing an existing socket")
        raw = self.command("-f", "/dev/null", "new-session", "-d", "-P",
            "-F", "#{session_id}|#{pid}|#{start_time}|#{pane_id}", "-s", self.name,
            "-c", str(self.home), "exec " + agent.hook_quote(str(self.native_executable) if native else "/bin/sleep") + " 300")
        self.identity = raw.strip()
        self.command("set-option", "-p", "-t", "=recovery:", "@holy_test_run", self.run_id)

    def require(self, socket, name):
        if socket != self.socket or not socket.startswith("holy-restore-test-") or name != self.name \
                or self.marker.read_text() != self.run_id or self.marker.stat().st_uid != os.getuid() \
                or not self.home.is_relative_to(BASE.resolve()) or self.env["HOME"] != str(self.home):
            raise ValueError("Refusing unowned lifecycle fixture")

    def command(self, *args):
        self.require(self.socket, self.name)
        return subprocess.check_output([self.tmux, "-L", self.socket, *args],
            text=True, env=self.env, stderr=subprocess.PIPE, timeout=5)

    def request(self, helper, number, kind, args, **kwargs):
        self.require(args.get("socket"), args.get("name", self.name))
        if "session_id" in args and args["session_id"] != self.identity.split("|")[0]:
            raise ValueError("Refusing an unowned session incarnation")
        return operation_result(helper, number, kind, args, budget=10000, **kwargs)

    def native_identity(self, conversation):
        """Synthetic native process: a fixture-owned sleeper named for its runtime.
        Exercises real PID/TTY/start-token checks without a provider or API call.
        """
        self.command("set-option", "-p", "-t", "=recovery:", "@holy_agent_state_owner_v1", "holy")
        self.command("set-option", "-p", "-t", "=recovery:", "@holy_runtime", self.runtime)
        prefix = [self.tmux, "-L", self.socket]
        run = lambda argv: subprocess.check_output(argv, text=True, env=self.env, timeout=5)
        deadline = time.monotonic() + 3
        while True:
            facts = agent.restore_live_facts(prefix, "=recovery:", run)
            pid = int(facts["pane_pid"])
            rows = agent.hook_processes(pid=pid, previous_owner=facts.get(agent.HOOK_OWNER, ""))
            if rows.get(pid, {}).get("name") == self.runtime:
                break
            if time.monotonic() >= deadline:
                raise RuntimeError("Synthetic native process never started")
            time.sleep(.01)
        owner = agent.hook_binding(self.runtime, conversation,
            {"TMUX": facts["socket_path"] + "," + facts["pid"] + ",0", "TMUX_PANE": facts["pane_id"]},
            facts, rows, pid, native=True)
        metadata = agent.hook_metadata_wire(owner, self.runtime, 1000,
            {"conversation": conversation, "cwd": str(self.home), "hook_event_name": "SessionStart"})
        self.command("set-option", "-p", "-t", "=recovery:", agent.HOOK_OWNER, owner)
        self.command("set-option", "-p", "-t", "=recovery:", agent.HOOK_METADATA, metadata)
        return pid

    def close(self):
        self.require(self.socket, self.name)
        current = self.command("display-message", "-p", "-t", "=recovery:",
            "#{session_id}|#{pid}|#{start_time}|#{pane_id}|#{@holy_test_run}").strip()
        if current != self.identity + "|" + self.run_id:
            raise RuntimeError("Refusing cleanup after fixture incarnation changed")
        session, pid, started, pane = self.identity.split("|")
        condition = "#{&&:#{==:#{pid}," + pid + "},#{&&:#{==:#{start_time}," + started \
            + "},#{&&:#{==:#{pane_id}," + pane + "},#{==:#{@holy_test_run}," + self.run_id + "}}}}"
        self.command("if-shell", "-F", "-t", session, condition, "kill-session -t " + session)
        unlink_tmux_socket(self.socket, self.env)


class RecoveryHostLinkTests(unittest.TestCase):
    def test_standalone_rekey_streams_large_multiline_bootstrap(self):
        fixture = OwnedRecoveryFixture(native=True)
        try:
            old_pid = fixture.native_identity("wrong-conversation")
            prefix = [fixture.tmux, "-L", fixture.socket]
            target = agent.restore_live_target(prefix, "=recovery:")
            marker = fixture.home / "standalone-rekey.txt"
            program = "#" + "padding" * 4000 + "\nif True:\n    from pathlib import Path\n    Path(%r).write_text('indentation preserved')\n" % str(marker)
            bootstrap = "python3 -c " + agent.hook_quote(program) + " && exec /bin/sleep 300"
            self.assertGreater(len(bootstrap.encode()), 20000)
            result = agent.restore_rekey(prefix, "=recovery:", target["rekey_token"], str(uuid.uuid4()),
                "codex", "saved-conversation", str(fixture.home), bootstrap)
            self.assertEqual(result["status"], "applied")
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(.01)
            self.assertEqual(marker.read_text(), "indentation preserved")
            self.assertNotEqual(int(fixture.command("display-message", "-p", "-t", "=recovery:", "#{pane_pid}")), old_pid)
            capture = fixture.command("capture-pane", "-p", "-t", "=recovery:")
            self.assertNotIn("command too long", capture)
            self.assertNotIn("IndentationError", capture)
        finally:
            fixture.close()

    def test_same_conversation_and_unknown_reconciliation_never_replace_the_pane(self):
        fixture = OwnedRecoveryFixture(native=True)
        helper = AgentProcess(environment=fixture.env)
        try:
            pid = fixture.native_identity("saved-conversation")
            target = fixture.request(helper, 1, "session.restoreTarget", {"socket": fixture.socket, "name": fixture.name})
            args = {key: target[key] for key in agent.Operation.TARGET_KEYS}
            args.update(token=target["rekey_token"], attempt=str(uuid.uuid4()), runtime="codex",
                        conversation="saved-conversation", directory=str(fixture.home), bootstrap="exec /bin/sleep 300")
            value = fixture.request(helper, 2, "session.restoreRekey", args, operation_id=str(uuid.uuid4()), order=1)
            self.assertEqual(value["status"], "not_applied")
            value = fixture.request(helper, 3, "mutation.reconcile", dict(args, original_op="session.restoreRekey"))
            self.assertEqual(value["status"], "unknown")
            self.assertEqual(int(fixture.command("display-message", "-p", "-t", "=recovery:", "#{pane_pid}")), pid)
            fixture.command("split-window", "-d", "-t", "=recovery:", "exec /bin/sleep 300")
            value = fixture.request(helper, 4, "session.restoreTarget", {"socket": fixture.socket, "name": fixture.name})
            self.assertIn("identity_failure", value)
            self.assertNotIn("rekey_token", value)
        finally:
            helper.close()
            fixture.close()

    def test_explicit_rekey_replaces_exact_owned_pane_and_requires_new_native_confirmation(self):
        fixture = OwnedRecoveryFixture(native=True)
        helper = AgentProcess(environment=fixture.env)
        try:
            old_pid = fixture.native_identity("wrong-conversation")
            target = fixture.request(helper, 1, "session.restoreTarget", {"socket": fixture.socket, "name": fixture.name})
            self.assertEqual(target["live_conversation"], "wrong-conversation")
            attempt = str(uuid.uuid4())
            args = {key: target[key] for key in agent.Operation.TARGET_KEYS}
            args.update(token=target["rekey_token"], attempt=attempt, runtime="codex",
                        conversation="saved-conversation", directory=str(fixture.home),
                        bootstrap="exec " + agent.hook_quote(str(fixture.native_executable)) + " 300")
            marker = fixture.home / "large-rekey.txt"
            payload = "spaces ' \" $HOME ~ \\ café λ\n    indentation\tkept"
            program = "#" + "padding" * 4000 + "\nif True:\n    from pathlib import Path\n    Path(%r).write_text(%r)\n" % (str(marker), payload)
            args["bootstrap"] = "python3 -c " + agent.hook_quote(program) + " && " + args["bootstrap"]
            self.assertGreater(len(args["bootstrap"].encode()), 20000)
            operation_id = str(uuid.uuid4())
            value = fixture.request(helper, 2, "session.restoreRekey", args, operation_id=operation_id, order=1)
            self.assertEqual(value["status"], "applied")
            deadline = time.monotonic() + 5
            while fixture.command("display-message", "-p", "-t", "=recovery:", "#{pane_current_command}").strip() != "codex":
                if time.monotonic() >= deadline:
                    self.fail("Large re-key bootstrap did not reach the native fixture")
                time.sleep(.01)
            self.assertEqual(marker.read_text(), payload)
            observation = {key: args[key] for key in agent.Operation.TARGET_KEYS | {"attempt", "runtime", "conversation", "directory"}}
            value = fixture.request(helper, 3, "session.restoreObserve", observation)
            self.assertNotEqual(value["outcome"], "confirmed")
            new_pid = fixture.native_identity("saved-conversation")
            self.assertNotEqual(new_pid, old_pid)
            self.assertEqual(marker.read_text(), payload)
            value = fixture.request(helper, 4, "session.restoreObserve", observation)
            self.assertEqual(value["outcome"], "confirmed")
            # Replay and reconnect reconciliation are read-only after dispatch.
            value = fixture.request(helper, 5, "session.restoreRekey", args, operation_id=operation_id, order=1)
            self.assertEqual(value["status"], "applied")
            helper.close()
            helper = AgentProcess(environment=fixture.env)
            value = fixture.request(helper, 6, "mutation.reconcile", dict(args, original_op="session.restoreRekey"))
            self.assertEqual(value["status"], "applied")
            self.assertEqual(int(fixture.command("display-message", "-p", "-t", "=recovery:", "#{pane_pid}")), new_pid)
        finally:
            helper.close()
            fixture.close()

    def test_changed_confirmation_token_refuses_replacement(self):
        fixture = OwnedRecoveryFixture(native=True)
        helper = AgentProcess(environment=fixture.env)
        try:
            pid = fixture.native_identity("wrong-conversation")
            target = fixture.request(helper, 1, "session.restoreTarget", {"socket": fixture.socket, "name": fixture.name})
            fixture.command("set-option", "-p", "-t", "=recovery:", "@holy_agent_state_v1",
                            "v1|codex|working|1000|changed|wrong-conversation|user-prompt")
            args = {key: target[key] for key in agent.Operation.TARGET_KEYS}
            args.update(token=target["rekey_token"], attempt=str(uuid.uuid4()), runtime="codex",
                        conversation="saved-conversation", directory=str(fixture.home), bootstrap="exec /bin/sleep 300")
            value = fixture.request(helper, 2, "session.restoreRekey", args, operation_id=str(uuid.uuid4()), order=1)
            self.assertEqual(value["status"], "not_applied")
            self.assertEqual(int(fixture.command("display-message", "-p", "-t", "=recovery:", "#{pane_pid}")), pid)
        finally:
            helper.close()
            fixture.close()

    def test_tmux_queue_rechecks_evidence_after_host_inspection(self):
        fixture = OwnedRecoveryFixture(native=True)
        try:
            pid = fixture.native_identity("wrong-conversation")
            prefix = [fixture.tmux, "-L", fixture.socket]
            run = lambda argv: subprocess.check_output(argv, text=True, env=fixture.env, timeout=5)
            target = agent.restore_live_target(prefix, "=recovery:", command=run)
            def race(argv, input_data=None):
                fixture.command("set-option", "-p", "-t", "=recovery:", agent.HOOK_METADATA, "changed")
                return subprocess.check_output(argv, input=input_data, env=fixture.env, timeout=5).decode()
            value = agent.restore_rekey(prefix, "=recovery:", target["rekey_token"], str(uuid.uuid4()),
                "codex", "saved-conversation", str(fixture.home), "exec /bin/sleep 300", command=run, mutate=race)
            self.assertNotEqual(value["status"], "applied")
            self.assertEqual(int(fixture.command("display-message", "-p", "-t", "=recovery:", "#{pane_pid}")), pid)
        finally:
            fixture.close()

    @opencode_admitted
    def test_opencode_recovery_confirms_only_the_live_process_that_reported_it(self):
        fixture = OwnedRecoveryFixture(native=True, runtime="opencode")
        try:
            conversation, attempt = "ses_d8613e73effe43hu5aPKhDjRe5", str(uuid.uuid4())
            pid = fixture.native_identity(conversation)
            fixture.command("set-option", "-p", "-t", "=recovery:", "@holy_restore_attempt_v1", attempt)
            prefix = [fixture.tmux, "-L", fixture.socket]
            run = lambda argv: subprocess.check_output(argv, text=True, env=fixture.env, timeout=5)
            def observe(wanted=conversation, directory=str(fixture.home)):
                return agent.restore_observe(prefix, "=recovery:", attempt, "opencode", wanted, directory, command=run)
            value = observe()
            self.assertEqual(value["outcome"], "confirmed", value["reason"])
            self.assertEqual(value["native_pid"], str(pid))
            self.assertEqual(observe(wanted="ses_d8614c410ffeVqcJgjpsf4DiKq")["outcome"], "rejected")
            self.assertEqual(observe(directory="/umbrella")["outcome"], "unconfirmed")
            # The pane lives on with a new process; the old report stays on it.
            fixture.command("respawn-pane", "-k", "-t", "=recovery:",
                            "exec " + agent.hook_quote(str(fixture.native_executable)) + " 300")
            self.assertNotEqual(observe()["outcome"], "confirmed")
        finally:
            fixture.close()

    def test_host_target_and_shell_confirmation_use_owned_execution_host(self):
        fixture = OwnedRecoveryFixture()
        helper = AgentProcess(environment=fixture.env)
        try:
            target = fixture.request(helper, 1, "session.restoreTarget",
                {"socket": fixture.socket, "name": fixture.name})
            self.assertEqual(target.pop("status"), "present")
            self.assertIn("identity_failure", target)
            target = {key: target[key] for key in agent.Operation.TARGET_KEYS}
            target["uid"] = str(os.getuid())
            attempt = str(uuid.uuid4())
            fixture.command("set-option", "-p", "-t", "=recovery:", "@holy_restore_attempt_v1", attempt)
            args = dict(target, attempt=attempt, runtime="shell", conversation="", directory=str(fixture.home))
            value = fixture.request(helper, 2, "session.restoreObserve", args)
            self.assertEqual(value["outcome"], "confirmed")
            self.assertEqual(value["server_epoch"], target["server_epoch"])
            args.update(runtime="codex", conversation="nonexistent")
            value = fixture.request(helper, 3, "session.restoreObserve", args)
            self.assertEqual(value["outcome"], "unconfirmed")
            fixture.command("set-option", "-p", "-t", "=recovery:", "@holy_restore_exit_v1", attempt + "|2")
            value = fixture.request(helper, 4, "session.restoreObserve", args)
            self.assertEqual(value["outcome"], "rejected")
            self.assertIn("status 2", value["reason"])
            # Refusal is checked before sending anything to tmux or Host Link.
            for socket in ("default", "holy", "another-fixture"):
                with self.assertRaisesRegex(ValueError, "unowned"):
                    fixture.request(helper, 5, "session.restoreTarget", {"socket": socket, "name": fixture.name})
            with self.assertRaisesRegex(ValueError, "unowned"):
                fixture.request(helper, 6, "session.restoreTarget", {"socket": fixture.socket, "name": "not-owned"})
        finally:
            helper.close()
            fixture.close()

    def test_target_absence_is_authoritative_without_starting_a_server(self):
        fixture = OwnedRecoveryFixture()
        fixture.close()
        helper = AgentProcess(environment=fixture.env)
        try:
            value = fixture.request(helper, 1, "session.restoreTarget",
                {"socket": fixture.socket, "name": fixture.name})
            self.assertEqual(value["status"], "absent")
        finally:
            helper.close()


if __name__ == "__main__":
    unittest.main()
