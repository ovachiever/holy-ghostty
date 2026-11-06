import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import pty
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid

from test_agent import AgentProcess, TmuxFixture, agent, helper_source, AGENT
from test_operations import operation_result, operation_start


def creation(helper, fixture, home, number=1):
    context = operation_result(helper, number, "session.createContext", {})
    args = {"socket": fixture.name, "name": "created", "uid": context["uid"], "host_boot_id": context["host_boot_id"],
            "creation_id": str(uuid.uuid4()), "holy_session_id": str(uuid.uuid4())}
    payload = {"runtime": "shell", "command": "printf 'started\\n' >> launches; sleep 600", "initial_input": "", "directory": home,
               "title": "Creation title", "objective": "Objective", "task_title": "Task", "task_source": "source",
               "transport_target": "fixture", "note": base64.b64encode(b"persisted note").decode(), "note_stamp": "100",
               "journal_timeout_ms": "5000", "environment": {"HOME": home}}
    return args, json.dumps(payload, sort_keys=True).encode()


class CreationTests(unittest.TestCase):
    def test_unresolved_cleanup_blocks_writes_across_restart_while_inventory_continues(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-cleanup-block-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            # Inject only the failed cleanup-verification report, after the
            # real owned CLI is reaped. No fixture orphan is left behind.
            source = helper_source().replace(b'                        self.reaped += 1', b'''                        self.reaped += 1
                if "new-session" in argv:
                    self.block_mutations(process.pid)
                    raise LinkError("child_cleanup_failed", "cleanup")''')
            helper = AgentProcess(environment=env, source=source)
            try:
                args, body = creation(helper, fixture, folder)
                with self.assertRaises(agent.LinkError) as unknown:
                    operation_result(helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1, body=body)
                self.assertEqual(unknown.exception.code, "outcome_unknown")
                for index in range(2):
                    frames = helper.inventory([fixture.name], number="3")
                    self.assertEqual(frames[-1]["coverage"][0]["status"], "complete")
                    with self.assertRaises(agent.LinkError) as blocked:
                        operation_result(helper, 4, "session.create", dict(args, name="another", creation_id=str(uuid.uuid4())),
                            operation_id=str(uuid.uuid4()), order=2, body=body)
                    self.assertEqual(blocked.exception.code, "mutation_cleanup_unresolved")
                    self.assertEqual(len(fixture.run("list-sessions").splitlines()), 2)
                    if index == 0:
                        helper.close(); helper = AgentProcess(environment=env)
                self.assertEqual(len(list((Path(folder) / ".holy-host-link").glob("cleanup-blocked-*"))), 1)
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

    def test_cleanup_after_create_dispatch_cannot_kill_the_detached_server_or_hosted_program(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-create-cleanup-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            # Inject loss while the owned CLI is still unreaped, immediately
            # after tmux emits the newly created session ID. Real cleanup runs.
            fixture.run("kill-server")
            source = helper_source().replace(b'args["socket"] == "holy"', ('args["socket"] == ' + repr(fixture.name)).encode())
            source = source.replace(b'                        on_bytes(block)', b'''                        if "new-session" in argv:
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
                master, slave = pty.openpty()
                process = subprocess.Popen([sys.executable, str(AGENT.with_name("holy_host_attach.py")), json.dumps(attach_args)],
                    env=dict(fixture.env, HOME=folder, TERM="xterm-256color"), stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
                os.close(slave)
                deadline = time.monotonic() + 5
                while fixture.run("display-message", "-p", "-t", "=created:", "#{session_attached}").strip() != b"1" and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertIsNone(process.poll())
                self.assertEqual(fixture.run("list-clients", "-F", "#{I/e:HOLY_VIEWER_ID}").decode().strip(), attach_args["viewer_id"])
                self.assertEqual((Path(folder) / "launches").read_text().splitlines(), ["started"])
                process.terminate(); process.wait(timeout=5); os.close(master); master = None
                # External replacement after preflight, before tmux's actual
                # attach queue runs. The synchronous identity guard must fail.
                source = AGENT.with_name("holy_host_identity.py").read_text() + "\n" + AGENT.with_name("holy_host_attach.py").read_text().replace('    os.execv(binary, prefix', '''    subprocess.check_call([binary, "-L", target["socket"], "kill-server"])
    subprocess.check_call([binary, "-L", target["socket"], "-f", "/dev/null", "new-session", "-d", "-s", "created", "sleep 600"])
    os.execv(binary, prefix''')
                raced = subprocess.run([sys.executable, "-c", source, json.dumps(attach_args)],
                    env=fixture.env, capture_output=True, timeout=5)
                self.assertNotEqual(raced.returncode, 0)
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=created:", "#{session_attached}").strip(), b"0")
                fixture.run("kill-server")
                fixture.run("-f", "/dev/null", "new-session", "-d", "-s", "created", "sleep 600")
                refused = subprocess.run([sys.executable, str(AGENT.with_name("holy_host_attach.py")), json.dumps(attach_args)],
                    env=fixture.env, capture_output=True, timeout=5)
                self.assertNotEqual(refused.returncode, 0)
                self.assertIn(b"HOLY_ATTACH_REFUSED", refused.stderr)
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=created:", "#{session_attached}").strip(), b"0")
            finally:
                if process and process.poll() is None:
                    process.terminate(); process.wait(timeout=5)
                if master is not None:
                    os.close(master)
                helper.close(); fixture.close()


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
                return
            time.sleep(.02)
        self.fail("private fixture did not exit naturally")

    def run_tmux(self, *args):
        return subprocess.check_output(self.prefix + list(args), env=self.env, timeout=5).strip()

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
