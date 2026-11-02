import base64
import json
import os
import pty
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
import uuid

from test_agent import AgentProcess, TmuxFixture, agent, helper_source
from test_operations import operation_result, operation_start


def target(helper, fixture, number="1", name="test"):
    frames = helper.inventory([fixture.name], number=number)
    rows = [row for frame in frames if frame["kind"] == "snapshot_chunk" for row in frame["rows"]]
    row = next(row for row in rows if row["session_name"] == name)
    return {"socket": fixture.name, "server_epoch": row["server_epoch"], "session_id": row["session_id"],
            "created": row["session_created"], "uid": str(os.getuid())}


class Viewer:
    def __init__(self, fixture, token):
        self.fixture = fixture
        self.master, slave = pty.openpty()
        self.process = subprocess.Popen([fixture.tmux, "-L", fixture.name, "attach", "-t", "=test"],
            stdin=slave, stdout=slave, stderr=slave, start_new_session=True,
            env=dict(fixture.env, HOLY_VIEWER_ID=token, TERM="xterm-256color"))
        os.close(slave)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            lines = fixture.run("list-clients", "-F", "#{client_pid}|#{client_name}").decode().splitlines()
            match = next((line.split("|", 1)[1] for line in lines if line.startswith(str(self.process.pid) + "|")), None)
            if match:
                self.name = match
                return
            time.sleep(.01)
        raise AssertionError("fixture viewer did not attach")

    def close(self):
        if self.process.poll() is None:
            # The fixture's exact child, never a user client or server.
            self.process.terminate()
            self.process.wait(timeout=5)
        os.close(self.master)


class SessionOperationTests(unittest.TestCase):
    def test_viewer_proof_has_reserved_service_while_enrichment_is_busy(self):
        fixture = TmuxFixture()
        # A deterministic two-second enrichment stall, with the real request
        # scheduler, target validation and tmux client inspection unchanged.
        source = helper_source().replace(b'        if op == "worker.preflight":',
            b'        if op == "worker.preflight":\n            self.cancel.wait(2)')
        helper = AgentProcess(source=source)
        try:
            args = dict(target(helper, fixture), viewer_id=str(uuid.uuid4()))
            operation_start(helper, 2, "worker.preflight", {"directory": "/"})
            self.assertEqual(helper.until("accepted")["request_id"], "2")
            started = time.monotonic()
            result = operation_result(helper, 3, "viewer.inspect", args)
            self.assertEqual(result, {"status": "prepared"})
            self.assertLess(time.monotonic() - started, 1)
            helper.send("cancel", request_id="2")
            self.assertTrue(helper.until("cancel_result")["canceled"])
        finally:
            helper.close(); fixture.close()

    def test_detach_owns_only_one_viewer_and_reconciles_without_touching_other_clients(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-detach-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            token = str(uuid.uuid4())
            own, foreign = Viewer(fixture, token), Viewer(fixture, str(uuid.uuid4()))
            try:
                args = dict(target(helper, fixture), viewer_id=token)
                identity = str(uuid.uuid4())
                result = operation_result(helper, 2, "viewer.detach", args, operation_id=identity, order=1)
                self.assertEqual(result, {"status": "applied", "outcome": "detached"})
                own.process.wait(timeout=5)
                self.assertIsNone(foreign.process.poll())
                self.assertEqual(fixture.run("list-clients", "-F", "#{client_name}").decode().strip(), foreign.name)
                self.assertEqual(operation_result(helper, 3, "viewer.detach", args, operation_id=identity, order=1), result)
                helper.close()
                helper = AgentProcess(environment=dict(os.environ, HOME=folder))
                self.assertEqual(operation_result(helper, 1, "mutation.reconcile", dict(args, original_op="viewer.detach"))["status"], "applied")
                fixture.run("has-session", "-t", "=test")
                self.assertIsNone(foreign.process.poll())
            finally:
                helper.close(); own.close(); foreign.close(); fixture.close()

    def test_external_viewer_move_between_inspection_and_detach_fails_the_queue_guard(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-detach-race-") as folder:
            source = helper_source().replace(b'        name, pid, created, session_id, token = matching[0]', b'''        name, pid, created, session_id, token = matching[0]
        with open(os.path.join(os.environ["HOME"], "observed"), "w") as receipt:
            receipt.write("ready")
        while not os.path.exists(os.path.join(os.environ["HOME"], "continue")):
            self.cancel.wait(.01)
''')
            helper = AgentProcess(environment=dict(os.environ, HOME=folder), source=source)
            token = str(uuid.uuid4()); viewer = Viewer(fixture, token)
            try:
                fixture.run("new-session", "-d", "-s", "other", "sleep 600")
                args = dict(target(helper, fixture), viewer_id=token)
                operation_start(helper, 2, "viewer.detach", args, operation_id=str(uuid.uuid4()), order=1)
                deadline = time.monotonic() + 5
                while not (Path(folder) / "observed").exists() and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertTrue((Path(folder) / "observed").exists())
                fixture.run("switch-client", "-c", viewer.name, "-t", "=other")
                (Path(folder) / "continue").touch()
                error = helper.until("error")
                self.assertEqual(error["code"], "conflict")
                self.assertIsNone(viewer.process.poll())
                self.assertEqual(fixture.run("list-clients", "-F", "#{session_name}").decode().strip(), "other")
            finally:
                helper.close(); viewer.close(); fixture.close()

    def test_fixed_rich_inspector_keeps_classification_git_and_exact_target(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-inspect-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                directory = Path(folder) / "project with spaces"
                directory.mkdir()
                subprocess.run(["git", "init", "-q", str(directory)], check=True)
                (directory / "file.txt").write_text("untracked")
                fixture.run("new-session", "-d", "-s", "rich", "-c", str(directory), "sleep 600")
                fixture.run("set-option", "-t", "=rich:", "@holy_runtime", "claude")
                fixture.run("set-option", "-t", "=rich:", "@holy_title", "Stable project")
                fixture.run("set-option", "-t", "=rich:", "@holy_note_v1", base64.b64encode(b"note").decode())
                args = target(helper, fixture, name="rich")
                result = operation_result(helper, 2, "session.inspect", args)
                fields = result["stdout"].strip("\n").split("\x1f")
                self.assertEqual(len(fields), 26)
                self.assertEqual(fields[:5], ["rich", "0", "1", "Stable project", "claude"])
                self.assertEqual(Path(fields[6]).resolve(), directory.resolve())
                self.assertEqual(Path(fields[10]).resolve(), directory.resolve())
                self.assertEqual(fields[17], "1")
                self.assertEqual(fields[19], base64.b64encode(b"note").decode())
                self.assertEqual(operation_result(helper, 3, "session.probe", args)["status"], "present")
                with self.assertRaises(agent.LinkError) as wrong:
                    operation_result(helper, 4, "session.inspect", dict(args, server_epoch="0" * 64))
                self.assertEqual(wrong.exception.code, "identity_changed")
                stats = helper.until("heartbeat")["children"]
                self.assertEqual(stats["started"], stats["reaped"])
            finally:
                helper.close()
                fixture.close()

    def test_two_helpers_kill_only_exact_identity_and_replay_cannot_kill_replacement(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-kill-") as folder:
            helpers = [AgentProcess(environment=dict(os.environ, HOME=folder)) for _ in range(2)]
            try:
                fixture.run("new-session", "-d", "-s", "anchor", "sleep 600")
                args = target(helpers[0], fixture)
                operation_id = str(uuid.uuid4())
                result = operation_result(helpers[0], 2, "session.killVerified", args, operation_id=operation_id, order=1)
                self.assertEqual(result, {"status": "applied", "outcome": "killed"})
                self.assertEqual(operation_result(helpers[1], 1, "session.probe", args)["status"], "absent")
                self.assertEqual(operation_result(helpers[1], 2, "session.killVerified", args,
                    operation_id=str(uuid.uuid4()), order=1)["outcome"], "already_absent")
                fixture.run("new-session", "-d", "-s", "test", "sleep 600")  # external writer
                replacement = fixture.run("display-message", "-p", "-t", "=test:", "#{session_id}").strip()
                self.assertNotEqual(replacement.decode(), args["session_id"])
                self.assertEqual(operation_result(helpers[0], 3, "session.killVerified", args, operation_id=operation_id, order=1), result)
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helpers[0], 4, "session.killVerified", dict(args, created=str(int(args["created"]) + 1)), operation_id=operation_id, order=1)
                self.assertEqual(conflict.exception.code, "conflict")
                self.assertEqual(fixture.run("display-message", "-p", "-t", "=test:", "#{session_id}").strip(), replacement)
                self.assertEqual(operation_result(helpers[1], 3, "mutation.reconcile", dict(args, original_op="session.killVerified"))["status"], "applied")
            finally:
                for helper in helpers:
                    helper.close()
                fixture.close()

    def test_kill_reply_loss_reconciles_but_new_server_is_unknown(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-kill-loss-") as folder:
            source = helper_source().replace(b"self.finished_execution = True", b'''self.finished_execution = True
            if self.request["op"] == "session.killVerified":
                with open(os.path.join(os.environ["HOME"], "committed"), "w") as receipt:
                    receipt.write("done")
                time.sleep(2)
''')
            first = AgentProcess(environment=dict(os.environ, HOME=folder), source=source)
            second = None
            try:
                fixture.run("new-session", "-d", "-s", "anchor", "sleep 600")
                args = target(first, fixture)
                operation_start(first, 2, "session.killVerified", args, operation_id=str(uuid.uuid4()), order=1)
                deadline = time.monotonic() + 5
                while not (Path(folder) / "committed").exists() and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertTrue((Path(folder) / "committed").exists())
                first.process.kill(); first.process.wait(timeout=5)
                second = AgentProcess(environment=dict(os.environ, HOME=folder))
                self.assertEqual(operation_result(second, 1, "mutation.reconcile", dict(args, original_op="session.killVerified"))["status"], "applied")
                fixture.run("kill-server")
                fixture.run("-f", "/dev/null", "new-session", "-d", "-s", "test", "sleep 600")
                with self.assertRaises(agent.LinkError) as changed:
                    operation_result(second, 2, "mutation.reconcile", dict(args, original_op="session.killVerified"))
                self.assertEqual(changed.exception.code, "identity_changed")
                fixture.run("has-session", "-t", "=test")
            finally:
                first.close()
                if second:
                    second.close()
                fixture.close()

    def test_last_session_kill_has_positive_receipt_dead_socket_never_means_absent(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-last-kill-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                args = target(helper, fixture)
                self.assertEqual(operation_result(helper, 2, "session.killVerified", args,
                    operation_id=str(uuid.uuid4()), order=1)["outcome"], "killed")
                with self.assertRaises(agent.LinkError):
                    operation_result(helper, 3, "session.probe", args)
                stats = helper.until("heartbeat")["children"]
                self.assertEqual(stats["started"], stats["reaped"])
                self.assertEqual(stats["live"], "0")
            finally:
                helper.close()
                subprocess.run([fixture.tmux, "-L", fixture.name, "kill-server"], env=fixture.env, capture_output=True)
