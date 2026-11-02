import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import pty
import subprocess
import sys
import tempfile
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
