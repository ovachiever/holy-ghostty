import base64
from concurrent.futures import ThreadPoolExecutor
import fcntl
import hashlib
import json
import os
from pathlib import Path
import pty
import shlex
import shutil
import subprocess
import struct
import sys
import tempfile
import termios
import threading
import time
import types
import unittest
import uuid

from private_home import tmux_socket_path, unlink_tmux_socket
from test_agent import AgentProcess, TmuxFixture, agent, helper_source, AGENT
from test_operations import operation_result, operation_start


def creation_fields(home="/"):
    return {"runtime": "shell", "command": "printf 'started\\n' >> launches; sleep 600", "initial_input": "", "directory": home,
               "title": "Creation title", "objective": "Objective", "task_title": "Task", "task_source": "source",
               "transport_target": "fixture", "note": base64.b64encode(b"persisted note").decode(), "note_stamp": "100",
               "journal_timeout_ms": "5000", "environment": {"HOME": home}}


def creation(helper, fixture, home, number=1):
    context = operation_result(helper, number, "session.createContext", {})
    args = {"socket": fixture.name, "name": "created", "uid": context["uid"], "host_boot_id": context["host_boot_id"],
            "creation_id": str(uuid.uuid4()), "holy_session_id": str(uuid.uuid4())}
    payload = creation_fields(home)
    return args, json.dumps(payload, sort_keys=True).encode()


class CreationTests(unittest.TestCase):
    def test_new_runtime_creation_scrubs_parent_identity_but_preserves_api_configuration(self):
        identity_keys = ("DROID_SESSION_ID", "FACTORY_SESSION_ID", "CURSOR_SESSION_ID", "AMP_THREAD_ID", "AMP_CURRENT_THREAD_ID")
        api_keys = ("FACTORY_API_KEY", "CURSOR_API_KEY", "AMP_API_KEY")
        for runtime in ("droid", "cursor", "amp"):
            with self.subTest(runtime=runtime), tempfile.TemporaryDirectory(prefix="holy-runtime-create-") as folder:
                fixture = TmuxFixture()
                helper = AgentProcess(environment=dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite")))
                try:
                    for key in identity_keys:
                        fixture.run("set-environment", "-g", key, "inherited-parent")
                    args, body = creation(helper, fixture, folder)
                    payload = json.loads(body)
                    payload["runtime"] = runtime
                    payload["environment"].update({key: "explicit-parent" for key in identity_keys})
                    payload["environment"].update({key: "fixture-api-value" for key in api_keys})
                    program = "import os,json,pathlib,time; pathlib.Path('environment.json').write_text(json.dumps({k:os.environ.get(k) for k in " + repr(identity_keys + api_keys) + "})); time.sleep(60)"
                    payload["command"] = shlex.join([sys.executable, "-c", program])
                    result = operation_result(helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1,
                                              body=json.dumps(payload).encode())
                    self.assertEqual(result["status"], "applied")
                    observed = Path(folder) / "environment.json"
                    deadline = time.monotonic() + 5
                    while not observed.exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    values = json.loads(observed.read_text())
                    self.assertEqual({key: values[key] for key in identity_keys}, dict.fromkeys(identity_keys))
                    self.assertEqual({key: values[key] for key in api_keys}, dict.fromkeys(api_keys, "fixture-api-value"))
                    self.assertEqual(fixture.run("show-option", "-qv", "-t", "=created:", "@holy_runtime").decode().strip(), runtime)
                finally:
                    helper.close()
                    fixture.close()

    def test_parent_lead_payload_is_optional_validated_and_never_unstamped(self):
        body = creation_fields()
        self.assertNotIn("parent_lead", agent.creation_payload(json.dumps(body).encode()))
        for value in ("none", "", "ses_d8613e73effe43hu5aPKhDjRe5", "a" * 128):
            accepted = dict(body, parent_lead=value, parent_lead_stamp="5")
            self.assertEqual(agent.creation_payload(json.dumps(accepted).encode())["parent_lead"], value)
        for refused in ({"parent_lead": "lead"}, {"parent_lead": "a" * 129, "parent_lead_stamp": "5"},
                        {"parent_lead": "lead; kill-server", "parent_lead_stamp": "5"},
                        {"parent_lead": "lead", "parent_lead_stamp": "x"},
                        {"parent_lead": "lead", "parent_lead_stamp": str(1 << 63)}):
            with self.assertRaises(agent.LinkError) as error:
                agent.creation_payload(json.dumps(dict(body, **refused)).encode())
            self.assertEqual(error.exception.code, "invalid_metadata")

    def test_confirmed_dead_cleanup_does_not_block_next_creation_after_restart(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-cleanup-block-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            # Inject only the failed cleanup-verification report, after the
            # real owned CLI is reaped. No fixture orphan is left behind.
            source = helper_source().replace(b'                        self.reaped += 1', b'''                        self.reaped += 1
                if "source-file" in argv:
                    self.block_mutations(process.pid)
                    raise LinkError("child_cleanup_failed", "cleanup")''')
            helper = AgentProcess(environment=env, source=source)
            try:
                args, body = creation(helper, fixture, folder)
                with self.assertRaises(agent.LinkError) as unknown:
                    operation_result(helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1, body=body)
                self.assertEqual(unknown.exception.code, "outcome_unknown")
                frames = helper.inventory([fixture.name], number="3")
                self.assertEqual(frames[-1]["coverage"][0]["status"], "complete")
                helper.close(); helper = AgentProcess(environment=env)
                result = operation_result(helper, 4, "session.create", dict(args, name="another", creation_id=str(uuid.uuid4())),
                    operation_id=str(uuid.uuid4()), order=2, body=body)
                self.assertEqual(result["status"], "applied")
                self.assertEqual(len(fixture.run("list-sessions").splitlines()), 3)
                self.assertEqual(list((Path(folder) / ".holy-host-link").glob("cleanup-blocked-*")), [])
            finally:
                helper.close(); fixture.close()

    def test_detached_create_replay_and_fresh_helper_reconciliation_never_repeat_bootstrap(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            helper = AgentProcess(environment=env)
            try:
                args, body = creation(helper, fixture, folder)
                identity = str(uuid.uuid4())
                result = operation_result(helper, 2, "session.create", args, operation_id=identity, order=1, body=body)
                self.assertEqual(result["status"], "applied")
                self.assertNotEqual(result["session_id"], "$0")
                self.assertEqual(result["journal_issue"], "")
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=created:", "#{session_attached}").strip(), b"0")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "=created:", "@holy_title").strip(), b"Creation title")
                self.assertEqual(fixture.run("show-option", "-pqv", "-t", "=created:", "@holy_agent_state_owner_v1").strip(), b"holy")
                self.assertEqual(operation_result(helper, 3, "session.create", args, operation_id=identity, order=1, body=body), result)
                with self.assertRaises(agent.LinkError) as conflict:
                    changed = json.loads(body); changed["command"] = "touch MUST_NOT_RUN"
                    operation_result(helper, 4, "session.create", args, operation_id=identity, order=1, body=json.dumps(changed).encode())
                self.assertEqual(conflict.exception.code, "conflict")
                helper.close(); helper = AgentProcess(environment=env)
                recovered = operation_result(helper, 1, "mutation.reconcile", dict(args, original_op="session.create", original_operation_id=identity), body=body)
                self.assertEqual(recovered, result)
                self.assertEqual((Path(folder) / "launches").read_text().splitlines(), ["started"])
                self.assertFalse((Path(folder) / "MUST_NOT_RUN").exists())
                self.assertTrue((Path(folder) / "journal.sqlite").exists())
                self.assertEqual(len(fixture.run("list-sessions").splitlines()), 2)
            finally:
                helper.close(); fixture.close()

    def test_streamed_creation_delivers_indented_and_special_text_exactly(self):
        # The creation command reaches tmux as configuration text. A quoted
        # word that spans lines loses each continuation line's indentation
        # there, so every word must travel on one line and arrive unchanged.
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-exact-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            helper = AgentProcess(environment=env)
            try:
                args, body = creation(helper, fixture, folder)
                text = "~ first\n    indented $HOME \"quoted\" \\ tail\n\tTabbed ~/x"
                payload = json.loads(body)
                payload["command"] = "printf %s " + shlex.quote(text) + " > exact; sleep 600"
                body = json.dumps(payload, sort_keys=True).encode()
                result = operation_result(helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1, body=body)
                self.assertEqual(result["status"], "applied")
                self.assertEqual(result["journal_issue"], "")
                exact = Path(folder) / "exact"
                deadline = time.monotonic() + 5
                while not exact.exists() and time.monotonic() < deadline:
                    time.sleep(.02)
                self.assertEqual(exact.read_text(), text)
            finally:
                helper.close(); fixture.close()

    def test_cleanup_after_create_dispatch_cannot_kill_the_detached_server_or_hosted_program(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-cleanup-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            # Inject loss while the owned CLI is still unreaped, immediately
            # after tmux emits the newly created session ID. Real cleanup runs.
            fixture.run("kill-server")
            source = helper_source().replace(b'args["socket"] == "holy"', ('args["socket"] == ' + repr(fixture.name)).encode())
            source = source.replace(b'                        on_bytes(block)', b'''                        if "source-file" in argv:
                            raise LinkError("fixture_reply_lost", "child")
                        on_bytes(block)''')
            helper = AgentProcess(environment=env, source=source)
            try:
                args, body = creation(helper, fixture, folder)
                operation_id = str(uuid.uuid4())
                with self.assertRaises(agent.LinkError) as lost:
                    operation_result(helper, 2, "session.create", args, operation_id=operation_id, order=1, body=body)
                self.assertEqual(lost.exception.code, "outcome_unknown")
                fixture.run("has-session", "-t", "=created")
                counts = helper.until("heartbeat")["children"]
                self.assertEqual(counts["started"], counts["reaped"])
                self.assertEqual(counts["live"], "0")
                helper.close(); helper = AgentProcess(environment=env)
                result = operation_result(helper, 1, "mutation.reconcile", dict(args, original_op="session.create", original_operation_id=operation_id), body=body)
                self.assertEqual(result["status"], "applied")
                self.assertEqual((Path(folder) / "launches").read_text().splitlines(), ["started"])
                self.assertEqual(len(fixture.run("list-sessions").splitlines()), 1)
                self.assertEqual(fixture.run("show-option", "-gv", "mouse").strip(), b"on")
            finally:
                helper.close(); fixture.close()

    def test_cancelled_upload_and_external_name_collision_cannot_create_or_overwrite(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-reject-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite")))
            try:
                args, body = creation(helper, fixture, folder)
                helper.send("request_start", request_id="2", op="session.create", args=args, budget_ms=5000,
                    body_bytes=str(len(body)), body_sha256=hashlib.sha256(body).hexdigest(), operation_id=str(uuid.uuid4()), operation_order="1")
                helper.send("cancel", request_id="2")
                self.assertEqual(helper.until("error")["code"], "canceled_before_start")
                self.assertTrue(helper.until("cancel_result")["canceled"])
                self.assertEqual(len(fixture.run("list-sessions").splitlines()), 1)
                fixture.run("new-session", "-d", "-s", "created", "sleep 600")  # Independent external writer.
                existing = fixture.run("display-message", "-p", "-t", "=created:", "#{session_id}")
                with self.assertRaises(agent.LinkError):
                    operation_result(helper, 3, "session.create", args, operation_id=str(uuid.uuid4()), order=2, body=body)
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=created:", "#{session_id}"), existing)
                self.assertFalse((Path(folder) / "launches").exists())
                self.assertEqual(len(fixture.run("list-sessions").splitlines()), 2)
            finally:
                helper.close(); fixture.close()

    def test_two_helpers_and_rename_reconcile_the_original_creation_without_duplication(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-concurrent-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            helpers = [AgentProcess(environment=env), AgentProcess(environment=env)]
            try:
                args, body = creation(helpers[0], fixture, folder)
                identity = str(uuid.uuid4())
                with ThreadPoolExecutor(max_workers=2) as pool:
                    futures = [pool.submit(operation_result, helper, 2, "session.create", args,
                        operation_id=identity, order=1, body=body) for helper in helpers]
                    results = [future.result() for future in futures]
                self.assertEqual(results[0], results[1])
                fixture.run("rename-session", "-t", results[0]["session_id"], "renamed-external")
                helpers[1].close(); helpers[1] = AgentProcess(environment=env)
                result = operation_result(helpers[1], 1, "session.create", args, operation_id=identity, order=1, body=body)
                self.assertEqual(result["session_id"], results[0]["session_id"])
                self.assertEqual(result["name"], "renamed-external")
                self.assertEqual(len(fixture.run("list-sessions").splitlines()), 2)
                self.assertEqual((Path(folder) / "launches").read_text().splitlines(), ["started"])
                changed = json.loads(body); changed["command"] = "touch MUST_NOT_RUN"
                helpers[1].close(); helpers[1] = AgentProcess(environment=env)
                with self.assertRaises(agent.LinkError):
                    operation_result(helpers[1], 1, "session.create", args, operation_id=identity, order=1, body=json.dumps(changed).encode())
                self.assertFalse((Path(folder) / "MUST_NOT_RUN").exists())
                fixture.run("kill-session", "-t", results[0]["session_id"])
                with self.assertRaises(agent.LinkError) as unknown:
                    operation_result(helpers[1], 2, "mutation.reconcile", dict(args,
                        original_op="session.create", original_operation_id=identity), body=body)
                self.assertEqual(unknown.exception.code, "outcome_unknown")
                self.assertEqual(len(fixture.run("list-sessions").splitlines()), 1)
            finally:
                for helper in helpers:
                    helper.close()
                fixture.close()

    def test_journal_failure_is_visible_without_stopping_the_hosted_program(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-journal-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=folder))
            try:
                args, body = creation(helper, fixture, folder)
                result = operation_result(helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1, body=body)
                self.assertEqual(result["journal_issue"], "restore_failed")
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=created:", "#{pane_dead}").strip(), b"0")
                self.assertEqual((Path(folder) / "launches").read_text().splitlines(), ["started"])
            finally:
                helper.close(); fixture.close()

    def test_initial_input_is_delivered_once_before_the_hosted_command_reads(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-initial-input-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            helper = AgentProcess(environment=env)
            try:
                args, body = creation(helper, fixture, folder)
                payload = json.loads(body)
                payload.update(command='IFS= read -r value; printf "%s" "$value" >> received; sleep 600', initial_input="once; $(literal)\n")
                body = json.dumps(payload).encode()
                identity = str(uuid.uuid4())
                result = operation_result(helper, 2, "session.create", args, operation_id=identity, order=1, body=body)
                deadline = time.monotonic() + 5
                received = Path(folder) / "received"
                while not received.exists() and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertEqual(received.read_text(), "once; $(literal)")
                helper.close(); helper = AgentProcess(environment=env)
                self.assertEqual(operation_result(helper, 1, "mutation.reconcile", dict(args,
                    original_op="session.create", original_operation_id=identity), body=body), result)
                self.assertEqual(received.read_text(), "once; $(literal)")
            finally:
                helper.close(); fixture.close()

    def test_exact_attach_runs_no_bootstrap_and_refuses_a_reused_server(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-attach-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite")))
            process = None; master = None
            try:
                args, body = creation(helper, fixture, folder)
                result = operation_result(helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1, body=body)
                attach_args = {key: result[key] for key in ("socket", "server_epoch", "session_id", "created")}
                attach_args["viewer_id"] = str(uuid.uuid4())
                fixture.run("set-option", "-g", "window-size", "smallest")
                fixture.run("set-option", "-g", "focus-events", "off")
                master, slave = pty.openpty()
                process = subprocess.Popen([sys.executable, str(AGENT.with_name("holy_host_attach.py")), json.dumps(attach_args)],
                    env=dict(fixture.env, HOME=folder, TERM="xterm-256color"), stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
                os.close(slave)
                deadline = time.monotonic() + 5
                while fixture.run("display-message", "-p", "-t", "=created:", "#{session_attached}").strip() != b"1" and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertIsNone(process.poll())
                self.assertEqual(fixture.run("list-clients", "-F", "#{I/e:HOLY_VIEWER_ID}").decode().strip(), attach_args["viewer_id"])
                self.assertEqual(fixture.run("show-option", "-gv", "window-size").strip(), b"latest")
                self.assertEqual(fixture.run("show-option", "-gv", "focus-events").strip(), b"on")
                self.assertEqual((Path(folder) / "launches").read_text().splitlines(), ["started"])
                process.terminate(); process.wait(timeout=5); os.close(master); master = None
                # External replacement after preflight, before tmux's actual
                # attach queue runs. The synchronous identity guard must fail.
                source = AGENT.with_name("holy_host_identity.py").read_text() + "\n" + AGENT.with_name("holy_host_attach.py").read_text().replace('    for option, value in', '''    subprocess.check_call([binary, "-L", target["socket"], "kill-server"])
    subprocess.check_call([binary, "-L", target["socket"], "-f", "/dev/null", "new-session", "-d", "-s", "created", "sleep 600"])
    subprocess.check_call([binary, "-L", target["socket"], "set-option", "-g", "window-size", "smallest"])
    subprocess.check_call([binary, "-L", target["socket"], "set-option", "-g", "focus-events", "off"])
    for option, value in''')
                raced = subprocess.run([sys.executable, "-c", source, json.dumps(attach_args)],
                    env=fixture.env, capture_output=True, timeout=5)
                self.assertNotEqual(raced.returncode, 0)
                self.assertEqual(fixture.run("show-option", "-gv", "window-size").strip(), b"smallest")
                self.assertEqual(fixture.run("show-option", "-gv", "focus-events").strip(), b"off")
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=created:", "#{session_attached}").strip(), b"0")
                fixture.run("kill-server")
                fixture.run("-f", "/dev/null", "new-session", "-d", "-s", "created", "sleep 600")
                fixture.run("set-option", "-g", "window-size", "smallest")
                fixture.run("set-option", "-g", "focus-events", "off")
                refused = subprocess.run([sys.executable, str(AGENT.with_name("holy_host_attach.py")), json.dumps(attach_args)],
                    env=fixture.env, capture_output=True, timeout=5)
                self.assertNotEqual(refused.returncode, 0)
                self.assertIn(b"HOLY_ATTACH_REFUSED", refused.stderr)
                self.assertEqual(fixture.run("show-option", "-gv", "window-size").strip(), b"smallest")
                self.assertEqual(fixture.run("show-option", "-gv", "focus-events").strip(), b"off")
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=created:", "#{session_attached}").strip(), b"0")
            finally:
                if process and process.poll() is None:
                    process.terminate(); process.wait(timeout=5)
                if master is not None:
                    os.close(master)
                helper.close(); fixture.close()


class CreationPayloadTests(unittest.TestCase):
    """Real typed creation with Board-sized payloads; no server/session kills."""

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix="holy-create-payload-")
        self.addCleanup(self.folder.cleanup)
        self.home = Path(self.folder.name)
        self.finished = self.home / "finished"
        self.socket = "holy-create-payload-" + uuid.uuid4().hex[:12]
        self.tmux = shutil.which("tmux")
        self.assertIsNotNone(self.tmux)
        self.env = dict(agent.clean_environment(), HOME=str(self.home),
            HOLY_HOST_STATE_DATABASE=str(self.home / "journal.sqlite"), LC_ALL="en_US.UTF-8")
        self.prefix = [self.tmux, "-N", "-L", self.socket]
        program = ("import pathlib,time; end=time.monotonic()+30\n"
            f"while not pathlib.Path({str(self.finished)!r}).exists() and time.monotonic()<end: time.sleep(.02)")
        self.hold = "exec " + shlex.join([sys.executable, "-c", program])
        self.addCleanup(self.finish_fixture)
        # Exercise the managed-server config on this UUID-owned socket only.
        self.source = helper_source().replace(b'args["socket"] == "holy"',
            ('args["socket"] == ' + repr(self.socket)).encode())
        self.helper = AgentProcess(environment=self.env, source=self.source)
        self.addCleanup(lambda: self.helper.close())

    def finish_fixture(self):
        self.finished.touch()
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            result = subprocess.run(self.prefix + ["list-sessions"], env=self.env, capture_output=True, timeout=2)
            if result.returncode != 0:
                unlink_tmux_socket(self.socket, self.env)
                return
            time.sleep(.02)
        self.fail("private fixture did not exit naturally")

    def payload(self):
        context = operation_result(self.helper, 1, "session.createContext", {})
        args = dict(socket=self.socket, name="board-worker", uid=context["uid"],
            host_boot_id=context["host_boot_id"], creation_id=str(uuid.uuid4()), holy_session_id=str(uuid.uuid4()))
        # A real Board brief plus the bundled journal crossed tmux's 16 KiB
        # command frame. Include tmux/shell syntax to prove literal transport.
        self.brief = ("Claim this track's children in order. $HOME ; #{pid} ") * 60 + '\n%if 1\n"quoted" \\ Ω'
        self.command = "printf '%s' " + shlex.quote(self.brief) + " > received; printf 'started\\n' >> launches; " + self.hold
        payload = dict(runtime="shell", command=self.command, initial_input="", directory=str(self.home),
            title="Board 'track' ; $HOME #{pid}", objective="Claim and build mn-5db142", task_title="", task_source="",
            transport_target="fixture", note=base64.b64encode(b"mn-5db142").decode(), note_stamp="100",
            parent_lead="antigravity-58fbbcdc545b4e53", parent_lead_stamp="200",
            journal_timeout_ms="5000", environment={"HOME": str(self.home), "HOLY_FIXTURE_TEXT": self.brief})
        operation = types.SimpleNamespace(request={"args": args},
            collector=types.SimpleNamespace(tmux=self.tmux, environment=self.env))
        self.assertGreater(len(agent.creation_script(operation, payload, str(uuid.uuid4()), "0" * 64).encode()), 16384)
        return args, json.dumps(payload, sort_keys=True).encode()

    def assert_started_once(self, result):
        self.assertEqual(result["status"], "applied")
        deadline = time.monotonic() + 3
        while not (self.home / "launches").exists() and time.monotonic() < deadline:
            time.sleep(.01)
        self.assertEqual((self.home / "launches").read_text().splitlines(), ["started"])
        self.assertEqual((self.home / "received").read_text(), self.brief)
        command = subprocess.check_output(self.prefix + ["show-option", "-qv", "-t", result["session_id"],
            "@holy_command"], env=self.env, timeout=2).decode().removesuffix("\n")
        self.assertEqual(command, self.command)
        for option, expected in (("@holy_parent_lead_v1", "antigravity-58fbbcdc545b4e53"),
                                 ("@holy_parent_lead_updated_at_v1", "200")):
            self.assertEqual(subprocess.check_output(self.prefix + ["show-option", "-qv", "-t", result["session_id"],
                option], env=self.env, timeout=2).decode().strip(), expected)
        environment = subprocess.check_output(self.prefix + ["show-environment", "-t", result["session_id"],
            "HOLY_FIXTURE_TEXT"], env=self.env, timeout=2).decode().removesuffix("\n")
        self.assertEqual(environment, "HOLY_FIXTURE_TEXT=" + self.brief)
        # The normal managed creation path preserves identity as metadata,
        # but reserves no left-hand title block in the footer.
        for name, expected in (("status-left", ""), ("status-left-length", "0"), ("status-right-length", "512"),
                               ("mouse", "on"), ("allow-passthrough", "on"), ("set-clipboard", "on"),
                               ("window-size", "latest"), ("focus-events", "on"), ("aggressive-resize", "on")):
            actual = subprocess.check_output(self.prefix + ["show-option", "-gqv", name],
                env=self.env, timeout=2).decode().removesuffix("\n")
            self.assertEqual(actual, expected)
        right = subprocess.check_output(self.prefix + ["show-option", "-gqv", "status-right"],
            env=self.env, timeout=2).decode()
        self.assertIn("@holy_usage_compact_v1", right)
        self.assertIn("@holy_usage_tiny_v1", right)
        self.assertIn("%H:%M", right)
        self.assertNotIn("pane_title", right)

    def test_board_sized_creation_on_a_fresh_managed_server(self):
        args, body = self.payload()
        identity = str(uuid.uuid4())
        result = operation_result(self.helper, 2, "session.create", args, operation_id=identity, order=1, body=body)
        self.assert_started_once(result)
        for name, expected in (("window-size", b"latest"), ("focus-events", b"on")):
            self.assertEqual(subprocess.check_output(self.prefix + ["show-option", "-gv", name], env=self.env).strip(), expected)
        self.assertEqual(subprocess.check_output(self.prefix + ["show-option", "-gv", "mouse"], env=self.env).strip(), b"on")
        self.assertEqual(operation_result(self.helper, 3, "session.create", args,
            operation_id=identity, order=1, body=body), result)
        changed = json.loads(body); changed["command"] = "touch MUST_NOT_RUN"
        with self.assertRaises(agent.LinkError) as conflict:
            operation_result(self.helper, 4, "session.create", args, operation_id=identity, order=1,
                body=json.dumps(changed).encode())
        self.assertEqual(conflict.exception.code, "conflict")
        self.assertFalse((self.home / "MUST_NOT_RUN").exists())

    def test_remote_server_raises_inherited_256_descriptor_limit(self):
        # Lower only the helper's soft limit. The actual creation owner must
        # raise it before tmux forks, and later panes must inherit that limit.
        self.helper.close()
        source = self.source.replace(b'    sys.exit(main())',
            b'    import resource\n    resource.setrlimit(resource.RLIMIT_NOFILE, (256, resource.getrlimit(resource.RLIMIT_NOFILE)[1]))\n    sys.exit(main())')
        self.helper = AgentProcess(environment=self.env, source=source)
        args, body = self.payload()
        result = operation_result(self.helper, 2, "session.create", args,
                                  operation_id=str(uuid.uuid4()), order=1, body=body)
        self.assert_started_once(result)
        observed = self.home / "inherited-limit"
        program = "import pathlib,resource; pathlib.Path(" + repr(str(observed)) + ").write_text(str(resource.getrlimit(resource.RLIMIT_NOFILE)[0]))"
        subprocess.check_call(self.prefix + ["new-window", "-d", "-t", "=board-worker",
            shlex.join([sys.executable, "-c", program])], env=self.env)
        deadline = time.monotonic() + 5
        while not observed.exists() and time.monotonic() < deadline:
            time.sleep(.01)
        self.assertEqual(observed.read_text(), "65536")

    def test_managed_model_refresh_removes_legacy_title_space(self):
        args, body = self.payload()
        result = operation_result(self.helper, 2, "session.create", args,
            operation_id=str(uuid.uuid4()), order=1, body=body)
        self.assert_started_once(result)
        frames = self.helper.inventory([self.socket], number="3")
        row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
        target = dict(socket=self.socket, server_epoch=row["server_epoch"], session_id=row["session_id"],
            created=row["session_created"], uid=str(os.getuid()), label="fixture model")
        # Every mutation is confined to the UUID socket created above.
        subprocess.check_call(self.prefix + ["has-session", "-t", "=board-worker"], env=self.env)
        subprocess.check_call(self.prefix + ["set-option", "-g", "status-left", "legacy title"], env=self.env)
        subprocess.check_call(self.prefix + ["set-option", "-g", "status-left-length", "68"], env=self.env)
        operation_result(self.helper, 4, "modelLabel.update", target, operation_id=str(uuid.uuid4()), order=2)
        self.assert_started_once(result)

    def test_board_sized_creation_preserves_an_existing_session(self):
        subprocess.check_call([self.tmux, "-L", self.socket, "-f", "/dev/null", "new-session", "-d",
            "-s", "existing-fixture", self.hold], env=self.env)
        for option in ("mouse", "allow-passthrough", "set-clipboard", "focus-events", "aggressive-resize"):
            subprocess.check_call(self.prefix + ["set-option", "-g", option, "off"], env=self.env)
        before = subprocess.check_output(self.prefix + ["list-panes", "-a", "-F", "#{pane_id}|#{pane_pid}"], env=self.env)
        args, body = self.payload()
        result = operation_result(self.helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1, body=body)
        self.assert_started_once(result)
        after = subprocess.check_output(self.prefix + ["list-panes", "-t", "=existing-fixture:", "-F", "#{pane_id}|#{pane_pid}"], env=self.env)
        self.assertEqual(after, before)
        self.assertEqual(len(subprocess.check_output(self.prefix + ["list-sessions"], env=self.env).splitlines()), 2)

    def test_lost_reply_reconciles_large_creation_without_starting_twice(self):
        self.helper.close()
        source = self.source.replace(b'            result = self.execute()', b'''            result = self.execute()
            if self.request["op"] == "session.create":
                raise LinkError("fixture_reply_lost", "operation")''')
        self.helper = AgentProcess(environment=self.env, source=source)
        args, body = self.payload()
        identity = str(uuid.uuid4())
        with self.assertRaises(agent.LinkError) as lost:
            operation_result(self.helper, 2, "session.create", args, operation_id=identity, order=1, body=body)
        self.assertEqual(lost.exception.code, "outcome_unknown")
        self.helper.close(); self.helper = AgentProcess(environment=self.env, source=self.source)
        result = operation_result(self.helper, 1, "mutation.reconcile", dict(args,
            original_op="session.create", original_operation_id=identity), body=body)
        self.assert_started_once(result)
        self.assertEqual(len(subprocess.check_output(self.prefix + ["list-sessions"], env=self.env).splitlines()), 1)

    def test_unknown_creation_without_markers_cannot_be_replayed(self):
        args, body = self.payload()
        with self.assertRaises(agent.LinkError) as unknown:
            operation_result(self.helper, 2, "mutation.reconcile", dict(args,
                original_op="session.create", original_operation_id=str(uuid.uuid4())), body=body)
        self.assertEqual(unknown.exception.code, "outcome_unknown")
        self.assertNotEqual(subprocess.run(self.prefix + ["list-sessions"], env=self.env, capture_output=True).returncode, 0)
        self.assertFalse((self.home / "launches").exists())

    def test_transient_cli_failure_preserves_created_worker_and_reconciles(self):
        self.helper.close()
        # Interrupt only the owned CLI after new-session's stdout arrives.
        # Its cleanup must not signal the server or the hosted program.
        source = self.source.replace(b'                        on_bytes(block)', b'''                        if "source-file" in argv:
                            raise LinkError("fixture_reply_lost", "child")
                        on_bytes(block)''')
        self.helper = AgentProcess(environment=self.env, source=source)
        args, body = self.payload()
        identity = str(uuid.uuid4())
        with self.assertRaises(agent.LinkError) as lost:
            operation_result(self.helper, 2, "session.create", args, operation_id=identity, order=1, body=body)
        self.assertEqual(lost.exception.code, "outcome_unknown")
        self.helper.close(); self.helper = AgentProcess(environment=self.env, source=self.source)
        result = operation_result(self.helper, 1, "mutation.reconcile", dict(args,
            original_op="session.create", original_operation_id=identity), body=body)
        self.assert_started_once(result)


class AttachmentLocaleTests(unittest.TestCase):
    """Real attach under the pool's locale, on a naturally exiting private server."""

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix="holy-attach-locale-")
        self.addCleanup(self.folder.cleanup)
        self.finished = Path(self.folder.name) / "finished"
        self.socket = "holy-attach-locale-" + uuid.uuid4().hex[:12]
        self.env = dict(agent.clean_environment(), HOME=self.folder.name, LC_ALL="C", LANG="C", TERM="xterm-256color")
        self.tmux = shutil.which("tmux")
        self.assertIsNotNone(self.tmux)
        self.prefix = [self.tmux, "-u", "-N", "-L", self.socket]
        # The fixture's only program exits on its own flag, with a safety deadline.
        # Cleanup never sends a server/session kill command, even on failure.
        program = ("import pathlib,time; end=time.monotonic()+30\n"
                   f"while not pathlib.Path({str(self.finished)!r}).exists() and time.monotonic()<end: time.sleep(.02)")
        subprocess.check_call([self.tmux, "-u", "-L", self.socket, "-f", "/dev/null",
            "new-session", "-d", "-s", "fixture", shlex.join([sys.executable, "-c", program])], env=self.env)
        self.addCleanup(self.finish_fixture)
        children = agent.Children()
        collector = agent.Collector(self.tmux, agent.boot_identity(children), children)
        collector.environment = dict(self.env, LC_ALL="en_US.UTF-8")
        rows = []
        collector.collect(self.socket, threading.Event(), 5, rows.append)
        self.assertEqual(len(rows), 1)
        row = rows[0]
        self.target = {"socket": self.socket, "server_epoch": row["server_epoch"],
                       "session_id": row["session_id"], "created": row["session_created"],
                       "viewer_id": str(uuid.uuid4())}

    def finish_fixture(self):
        self.finished.touch()
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            result = subprocess.run(self.prefix + ["has-session"], env=self.env, capture_output=True, timeout=2)
            if result.returncode != 0:
                unlink_tmux_socket(self.socket, self.env)
                return
            time.sleep(.02)
        self.fail("private fixture did not exit naturally")

    def run_tmux(self, *args):
        return subprocess.check_output(self.prefix + list(args), env=self.env, timeout=5).strip()

    def test_attachment_policy_hands_width_to_the_focused_client_without_resize(self):
        self.run_tmux("set-option", "-g", "window-size", "smallest")
        self.run_tmux("set-option", "-g", "focus-events", "off")
        clients = []

        def assert_width(width):
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                actual = self.run_tmux("display-message", "-p", "-t", self.target["session_id"] + ":", "#{window_width}")
                if actual == str(width).encode():
                    return
                time.sleep(.01)
            self.assertEqual(actual, str(width).encode())

        try:
            for width in (100, 160):
                master, slave = pty.openpty()
                try:
                    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, width, width * 10, 600))
                    target = dict(self.target, viewer_id=str(uuid.uuid4()))
                    process = subprocess.Popen([sys.executable, str(AGENT.with_name("holy_host_attach.py")), json.dumps(target)],
                        env=self.env, stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
                except BaseException:
                    os.close(master)
                    raise
                finally:
                    os.close(slave)
                clients.append((process, master))
                assert_width(width)
                self.assertIsNone(process.poll())

            # Production attachment heals the old server. Focus reports alone
            # must hand the shared pane between differently sized viewers.
            self.assertEqual(self.run_tmux("show-option", "-gv", "window-size"), b"latest")
            self.assertEqual(self.run_tmux("show-option", "-gv", "focus-events"), b"on")
            # The other Mac can remain focused. Reassert only the selected
            # client's focus, as SurfaceView's false/true refresh does.
            for focused, width in ((0, 100), (1, 160), (0, 100)):
                os.write(clients[focused][1], b"\x1b[O\x1b[I")
                assert_width(width)
        finally:
            for process, master in clients:
                if process.poll() is None:
                    process.terminate(); process.wait(timeout=5)
                os.close(master)

    def test_exact_attachment_in_c_locale_and_utf8_direct_and_bundled(self):
        source = AGENT.with_name("holy_host_identity.py").read_text() + "\n" + AGENT.with_name("holy_host_attach.py").read_text()
        for locale in ("C", "en_US.UTF-8"):
            for mode in ("direct", "bundled"):
                with self.subTest(locale=locale, mode=mode):
                    entry = [str(AGENT.with_name("holy_host_attach.py"))] if mode == "direct" else ["-c", source]
                    master, slave = pty.openpty()
                    process = None
                    try:
                        process = subprocess.Popen([sys.executable, *entry, json.dumps(self.target)],
                            env=dict(self.env, LC_ALL=locale), stdin=slave, stdout=slave, stderr=slave,
                            start_new_session=True)
                        os.close(slave); slave = None
                        deadline = time.monotonic() + 5
                        while process.poll() is None and time.monotonic() < deadline:
                            if self.run_tmux("display-message", "-p", "-t", self.target["session_id"] + ":", "#{session_attached}") == b"1":
                                break
                            time.sleep(.01)
                        os.set_blocking(master, False)
                        try:
                            output = os.read(master, 65536).decode(errors="replace")
                        except (BlockingIOError, OSError):
                            output = ""
                        self.assertIsNone(process.poll(), output)
                        self.assertEqual(self.run_tmux("list-clients", "-F", "#{I/e:HOLY_VIEWER_ID}").decode(), self.target["viewer_id"])
                    finally:
                        if process and process.poll() is None:
                            process.terminate(); process.wait(timeout=5)  # Only our attached client.
                        if slave is not None:
                            os.close(slave)
                        os.close(master)

    def test_changed_creation_and_server_are_still_refused_in_c_locale(self):
        for change, reason in (({"created": str(int(self.target["created"]) + 1)}, "session identity changed"),
                               ({"server_epoch": "0" * 64}, "server identity changed")):
            with self.subTest(change=change):
                result = subprocess.run([sys.executable, str(AGENT.with_name("holy_host_attach.py")),
                    json.dumps(dict(self.target, **change))], env=self.env, capture_output=True, timeout=5)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(("HOLY_ATTACH_REFUSED: " + reason).encode(), result.stderr)
                self.assertEqual(self.run_tmux("list-clients"), b"")


class AttachmentLocaleTeardownTests(unittest.TestCase):
    def test_finished_fixture_leaves_no_socket_file(self):
        case = AttachmentLocaleTests("test_exact_attachment_in_c_locale_and_utf8_direct_and_bundled")
        self.addCleanup(case.doCleanups)
        case.setUp()
        path = tmux_socket_path(case.socket, case.env)
        self.assertTrue(path.is_socket())
        self.assertTrue(case.doCleanups())
        self.assertFalse(path.exists())
