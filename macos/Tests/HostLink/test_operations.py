import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid
import time

from test_agent import AgentProcess, TmuxFixture, agent, helper_source


def operation_start(helper, number, op, args, budget=5000, operation_id=None, order=None, body=None):
    identity = {} if operation_id is None else {"operation_id": operation_id, "operation_order": str(order)}
    if op == "archive.query" or body is not None:
        if body is None:
            body = base64.b64decode(args["request"], validate=True)
            args = {}
        helper.send("request_start", request_id=str(number), op=op, args=args, budget_ms=budget,
                    body_bytes=str(len(body)), body_sha256=hashlib.sha256(body).hexdigest(), **identity)
        parts = 0
        for offset in range(0, len(body), 32768):
            helper.send("request_part", request_id=str(number), index=str(parts), data=base64.b64encode(body[offset:offset+32768]).decode())
            parts += 1
        helper.send("request_commit", request_id=str(number), parts=str(parts))
    else:
        helper.send("request", request_id=str(number), op=op, args=args, budget_ms=budget, **identity)


def operation_result(helper, number, op, args, budget=5000, operation_id=None, order=None, body=None):
    operation_start(helper, number, op, args, budget, operation_id, order, body)
    raw, parts = bytearray(), 0
    while True:
        frame, _ = helper.frame()
        if frame.get("request_id") != str(number):
            continue
        if frame["kind"] == "error":
            raise agent.LinkError(frame["code"], frame["stage"])
        if frame["kind"] == "result_part":
            assert frame["index"] == str(parts)
            raw.extend(base64.b64decode(frame["data"], validate=True))
            parts += 1
        if frame["kind"] == "result_end":
            assert frame["parts"] == str(parts) and frame["bytes"] == str(len(raw))
            assert frame["sha256"] == hashlib.sha256(raw).hexdigest()
            return json.loads(raw)


class UploadAdmissionTests(unittest.TestCase):
    """Exercise lane reservations through the production chunked wire path."""

    def setUp(self):
        from test_bridge import request

        self.home = tempfile.TemporaryDirectory(prefix="holy-upload-lanes-")
        self.addCleanup(self.home.cleanup)
        # A real child keeps the enrichment operation in flight until canceled.
        git = Path(self.home.name) / "git"
        git.write_text("#!/bin/sh\nexec /bin/sleep 60\n")
        git.chmod(0o700)
        self.helper = AgentProcess(environment=dict(os.environ, HOME=self.home.name,
            PATH=self.home.name + ":" + os.environ["PATH"]))
        self.addCleanup(self.helper.close)
        args, self.body = request(self.helper, self.home.name)
        self.args = dict(args, original_op="bridge.install", original_operation_id=str(uuid.uuid4()))

    def start_upload(self, number, op="mutation.reconcile", args=None, body=None, **identity):
        body = self.body if body is None else body
        self.helper.send("request_start", request_id=str(number), op=op,
            args=self.args if args is None else args, budget_ms=30000,
            body_bytes=str(len(body)), body_sha256=hashlib.sha256(body).hexdigest(), **identity)

    def assert_reconciles(self, number):
        result = operation_result(self.helper, number, "mutation.reconcile", self.args, body=self.body)
        self.assertEqual(result["status"], "not_applied")

    def assert_overloaded(self, number):
        frame = self.helper.until("error")
        self.assertEqual((frame["request_id"], frame["code"], frame["stage"]),
                         (str(number), "overloaded", "admission"))

    def cancel_upload(self, number):
        self.helper.send("cancel", request_id=str(number))
        frame = self.helper.until("error")
        self.assertEqual((frame["request_id"], frame["code"]), (str(number), "canceled_before_start"))
        self.assertTrue(self.helper.until("cancel_result")["canceled"])

    def test_reconcile_body_completes_during_slow_enrichment_operation(self):
        self.helper.send("request", request_id="2", op="git.snapshot",
                         args={"directory": self.home.name}, budget_ms=30000)
        self.assertEqual(self.helper.until("accepted")["request_id"], "2")
        self.assert_reconciles(3)
        self.helper.send("cancel", request_id="2")
        frame = self.helper.until("error")
        self.assertEqual((frame["request_id"], frame["code"]), ("2", "canceled"))

    def test_reconcile_body_completes_during_enrichment_and_mutation_uploads(self):
        self.start_upload(2, "archive.query", {}, b"{}")
        self.start_upload(3, "bridge.install",
                          {k: v for k, v in self.args.items() if not k.startswith("original_")},
                          operation_id=str(uuid.uuid4()), operation_order="1")
        self.assert_reconciles(4)
        self.cancel_upload(2)
        self.cancel_upload(3)

    def test_interactive_upload_reserves_against_another_upload_and_plain_request(self):
        self.start_upload(2)
        self.start_upload(3)
        self.assert_overloaded(3)
        self.helper.send("request", request_id="4", op="session.createContext", args={}, budget_ms=5000)
        self.assert_overloaded(4)
        self.cancel_upload(2)
        self.assert_reconciles(5)

    def test_interactive_operation_blocks_another_upload_and_plain_request(self):
        # Hold the real bridge transaction lock so reconcile remains in flight.
        folder = Path(self.home.name) / ".holy-host-link"
        folder.mkdir(mode=0o700, exist_ok=True)
        with (folder / "bridge.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            operation_start(self.helper, 2, "mutation.reconcile", self.args, budget=30000, body=self.body)
            self.assertEqual(self.helper.until("accepted")["request_id"], "2")
            self.start_upload(3)
            self.assert_overloaded(3)
            self.helper.send("request", request_id="4", op="session.createContext", args={}, budget_ms=5000)
            self.assert_overloaded(4)

    def test_enrichment_upload_and_plain_request_ignore_interactive_upload(self):
        self.start_upload(2)
        result = operation_result(self.helper, 3, "worker.preflight", {"directory": self.home.name})
        self.assertEqual(result["exists"], "true")
        self.start_upload(4, "archive.query", {}, b"{}")
        self.cancel_upload(4)
        self.cancel_upload(2)

    def test_enrichment_upload_reserves_its_own_lane(self):
        self.start_upload(2, "archive.query", {}, b"{}")
        self.start_upload(3, "archive.query", {}, b"{}")
        self.assert_overloaded(3)
        self.helper.send("request", request_id="4", op="worker.preflight",
                         args={"directory": self.home.name}, budget_ms=5000)
        self.assert_overloaded(4)
        self.cancel_upload(2)


class OperationTests(unittest.TestCase):
    def test_generated_title_repair_is_conditional_idempotent_and_reconcilable(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-title-repair-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                frames = helper.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                target = dict(socket=fixture.name, server_epoch=row["server_epoch"], session_id=row["session_id"],
                              created=row["session_created"], uid=str(os.getuid()))
                encoded = base64.b64encode(b"Shell 84").decode()
                args = dict(target, title_reset=encoded, title_reset_stamp="200")
                fixture.run("set-option", "-t", "$0", "@holy_title_v1", encoded)
                fixture.run("set-option", "-t", "$0", "@holy_title_updated_at_v1", "200")
                fixture.run("set-option", "-t", "$0", "@holy_note_v1", "aGVsbG8=")
                reconcile = dict(args, original_op="metadata.compareAndSet")
                self.assertEqual(operation_result(helper, 2, "mutation.reconcile", reconcile)["status"], "not_applied")
                identity = str(uuid.uuid4())
                self.assertEqual(operation_result(helper, 3, "metadata.compareAndSet", args, operation_id=identity, order=1)["status"], "applied")
                self.assertEqual(operation_result(helper, 4, "metadata.compareAndSet", args, operation_id=identity, order=1)["status"], "applied")
                self.assertEqual(operation_result(helper, 5, "mutation.reconcile", reconcile)["status"], "applied")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_title_v1").strip(), b"")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_title_updated_at_v1").strip(), b"")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_note_v1").strip(), b"aGVsbG8=")
                # A preserved human edit can be older than the bogus generated
                # stamp. Repair reconciliation must still let that edit stand.
                human = base64.b64encode(b"Human rename").decode()
                fixture.run("set-option", "-t", "$0", "@holy_title_v1", human)
                fixture.run("set-option", "-t", "$0", "@holy_title_updated_at_v1", "100")
                self.assertEqual(operation_result(helper, 6, "mutation.reconcile", reconcile)["status"], "superseded")
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helper, 7, "metadata.compareAndSet", args, operation_id=str(uuid.uuid4()), order=2)
                self.assertEqual(conflict.exception.stage, "precondition")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_title_v1").strip(), human.encode())
                for number, invalid in enumerate((dict(args, title_reset=human), dict(args, title_reset_stamp="bad"),
                                                  dict(args, title=human, title_stamp="300")), 8):
                    with self.assertRaises(agent.LinkError) as refused:
                        operation_result(helper, number, "metadata.compareAndSet", invalid, operation_id=str(uuid.uuid4()), order=number)
                    self.assertEqual(refused.exception.code, "invalid_metadata")
            finally:
                helper.close(); fixture.close()

    def test_title_repair_checks_the_register_again_inside_the_tmux_queue(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-title-race-") as folder:
            # Put an external rename after the helper's read/precondition and
            # before its real tmux CAS. The server, not the read, must fence it.
            source = helper_source().replace(
                b'command = "; ".join(commands + ["display-message -p HOLY_APPLIED"])',
                b'''if "title_reset" in args:
            self.command([self.collector.tmux, "-L", args["socket"], "set-option", "-t", target, "@holy_title_v1", "SHVtYW4gcmVuYW1l"])
            self.command([self.collector.tmux, "-L", args["socket"], "set-option", "-t", target, "@holy_title_updated_at_v1", "300"])
        command = "; ".join(commands + ["display-message -p HOLY_APPLIED"])''')
            helper = AgentProcess(environment=dict(os.environ, HOME=folder), source=source)
            try:
                frames = helper.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                encoded = base64.b64encode(b"Shell 85").decode()
                fixture.run("set-option", "-t", "$0", "@holy_title_v1", encoded)
                fixture.run("set-option", "-t", "$0", "@holy_title_updated_at_v1", "200")
                args = dict(socket=fixture.name, server_epoch=row["server_epoch"], session_id=row["session_id"],
                            created=row["session_created"], uid=str(os.getuid()), title_reset=encoded, title_reset_stamp="200")
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helper, 2, "metadata.compareAndSet", args, operation_id=str(uuid.uuid4()), order=1)
                self.assertEqual(conflict.exception.stage, "precondition")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_title_v1").strip(), b"SHVtYW4gcmVuYW1l")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_title_updated_at_v1").strip(), b"300")
            finally:
                helper.close(); fixture.close()

    def test_unapplied_seen_reconciliation_uses_canonical_tie_order(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-repair-seen-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder,
                HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite")))
            try:
                frames = helper.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                args = dict(socket=fixture.name, server_epoch=row["server_epoch"], session_id=row["session_id"],
                    created=row["session_created"], uid=str(os.getuid()), seen="v1|unread||600",
                    journal_timeout_ms="5000", original_op="metadata.compareAndSet")
                self.assertEqual(operation_result(helper, 2, "mutation.reconcile", args)["status"], "not_applied")
                # Unread wins an equal timestamp, so seen at that timestamp is
                # still older in the canonical register's total order.
                fixture.run("set-option", "-t", "=test:", "@holy_seen_v1", "v1|seen|500|600")
                self.assertEqual(operation_result(helper, 3, "mutation.reconcile", args)["status"], "not_applied")
                fixture.run("set-option", "-t", "=test:", "@holy_seen_v1", "v1|unread||600")
                self.assertEqual(operation_result(helper, 4, "mutation.reconcile", args)["status"], "applied")
                self.assertEqual(operation_result(helper, 5, "mutation.reconcile",
                    dict(args, seen="v1|seen|500|600"))["status"], "superseded")
            finally:
                helper.close(); fixture.close()

    def test_metadata_reconciliation_distinguishes_unapplied_from_conflicts_and_partial_state(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-repair-metadata-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                frames = helper.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                target = dict(socket=fixture.name, server_epoch=row["server_epoch"], session_id=row["session_id"],
                              created=row["session_created"], uid=str(os.getuid()))
                value = base64.b64encode(b"requested").decode()
                args = dict(target, title=value, title_stamp="200", note=value, note_stamp="200")
                number = 1
                def reconcile():
                    nonlocal number
                    number += 1
                    return operation_result(helper, number, "mutation.reconcile", dict(args, original_op="metadata.compareAndSet"))["status"]
                self.assertEqual(reconcile(), "not_applied")
                for field in ("title", "note"):
                    fixture.run("set-option", "-t", "=test:", "@holy_" + field + "_v1", value)
                    fixture.run("set-option", "-t", "=test:", "@holy_" + field + "_updated_at_v1", "100")
                self.assertEqual(reconcile(), "not_applied")
                fixture.run("set-option", "-t", "=test:", "@holy_title_updated_at_v1", "200")
                self.assertEqual(reconcile(), "unknown")  # mixed fields
                fixture.run("set-option", "-t", "=test:", "@holy_note_updated_at_v1", "200")
                self.assertEqual(reconcile(), "applied")
                fixture.run("set-option", "-t", "=test:", "@holy_note_v1", base64.b64encode(b"conflicting").decode())
                self.assertEqual(reconcile(), "unknown")  # equal stamp, different value
                for field in ("title", "note"):
                    fixture.run("set-option", "-t", "=test:", "@holy_" + field + "_updated_at_v1", "300")
                self.assertEqual(reconcile(), "superseded")
                # A delayed older intent cannot roll back the newer state.
                number += 1
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helper, number, "metadata.compareAndSet", args, operation_id=str(uuid.uuid4()), order=1)
                self.assertEqual(conflict.exception.stage, "precondition")
            finally:
                helper.close(); fixture.close()

    def test_zero_exit_without_mutation_receipt_stays_unknown_and_reconciles(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-missing-receipt-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            source = helper_source().replace(b'return result.decode("utf-8", "strict")',
                                            b'return "" if mutation else result.decode("utf-8", "strict")')
            helper = AgentProcess(environment=env, source=source)
            try:
                frames = helper.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                args = {"socket": fixture.name, "server_epoch": row["server_epoch"], "session_id": row["session_id"],
                        "created": row["session_created"], "uid": str(os.getuid()),
                        "title": base64.b64encode(b"committed without receipt").decode(), "title_stamp": "100"}
                with self.assertRaises(agent.LinkError) as unknown:
                    operation_result(helper, 2, "metadata.compareAndSet", args, operation_id=str(uuid.uuid4()), order=1)
                self.assertEqual((unknown.exception.code, unknown.exception.stage), ("outcome_unknown", "operation"))
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_title").strip(), b"committed without receipt")
                helper.close(); helper = AgentProcess(environment=env)
                result = operation_result(helper, 1, "mutation.reconcile", dict(args, original_op="metadata.compareAndSet"))
                self.assertEqual(result["status"], "applied")
                for marker in ("HOLY_APPLIED", "HOLY_DETACHED", "HOLY_KILLED"):
                    agent.Operation.require_receipt(marker, marker)
                    with self.assertRaises(agent.LinkError) as missing:
                        agent.Operation.require_receipt("", marker)
                    self.assertEqual(missing.exception.code, "outcome_unknown")
                    with self.assertRaises(agent.LinkError) as conflict:
                        agent.Operation.require_receipt("HOLY_CONFLICT", marker)
                    self.assertEqual(conflict.exception.stage, "precondition")
            finally:
                helper.close(); fixture.close()

    def test_lost_reply_reconciles_after_helper_restart_and_reused_server_is_rejected(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-lost-reply-") as folder:
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=str(Path(folder) / "journal.sqlite"))
            # Crash only after the real adapter committed and reaped its CLI.
            source = helper_source().replace(b"self.finished_execution = True", b'''self.finished_execution = True
            if self.request["op"] in self.WRITES:
                with open(os.path.join(os.environ["HOME"], "committed"), "w") as receipt:
                    receipt.write("committed")
                time.sleep(2)
''')
            first = AgentProcess(environment=env, source=source)
            second = None
            try:
                frames = first.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                target = {"socket": fixture.name, "server_epoch": row["server_epoch"], "session_id": row["session_id"],
                          "created": row["session_created"], "uid": str(os.getuid())}
                args = dict(target, note=base64.b64encode(b"survives reply loss").decode(), note_stamp="100")
                first.send("request", request_id="2", op="metadata.compareAndSet", args=args, budget_ms=5000,
                           operation_id=str(uuid.uuid4()), operation_order="1")
                deadline = time.monotonic() + 5
                while not (Path(folder) / "committed").exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue((Path(folder) / "committed").exists())
                first.process.kill()  # The fixture-owned helper only, after CLI reap.
                first.process.wait(timeout=5)
                second = AgentProcess(environment=env)
                result = operation_result(second, 1, "mutation.reconcile", dict(args, original_op="metadata.compareAndSet"))
                self.assertEqual(result["status"], "applied")
                fixture.run("kill-server")  # UUID fixture, never a user's namespace.
                fixture.run("-f", "/dev/null", "new-session", "-d", "-s", "test", "sleep 600")
                with self.assertRaises(agent.LinkError) as changed:
                    operation_result(second, 2, "metadata.compareAndSet", args, operation_id=str(uuid.uuid4()), order=2)
                self.assertEqual(changed.exception.code, "identity_changed")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_note_v1"), b"")
            finally:
                first.close()
                if second:
                    second.close()
                fixture.close()

    def test_model_clear_preserves_provider_ownership_and_rejects_wrong_account(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-model-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                frames = helper.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                target = {"socket": fixture.name, "server_epoch": row["server_epoch"], "session_id": row["session_id"],
                          "created": row["session_created"], "uid": str(os.getuid()), "label": "Astra max"}
                operation_result(helper, 2, "modelLabel.update", target, operation_id=str(uuid.uuid4()), order=1)
                self.assertEqual(fixture.run("show-option", "-pv", "-t", "%0", "@holy_model_source").strip(), b"app")
                fixture.run("set-option", "-p", "-t", "%0", "@holy_model_source", "claude")
                result = operation_result(helper, 3, "modelLabel.update", dict(target, label=""), operation_id=str(uuid.uuid4()), order=2)
                self.assertEqual(result["status"], "preserved_provider_label")
                self.assertEqual(fixture.run("show-option", "-pv", "-t", "%0", "@holy_model_label").strip(), b"Astra max")
                for index, source in enumerate(("codex", "gemini", "future-provider"), 10):
                    fixture.run("set-option", "-p", "-t", "%0", "@holy_model_source", source)
                    result = operation_result(helper, index, "modelLabel.update", dict(target, label="STALE"),
                                              operation_id=str(uuid.uuid4()), order=index)
                    self.assertEqual(result["status"], "preserved_provider_label")
                    self.assertEqual(fixture.run("show-option", "-pv", "-t", "%0", "@holy_model_label").strip(), b"Astra max")
                with self.assertRaises(agent.LinkError):
                    operation_result(helper, 14, "modelLabel.update", dict(target, uid=str(os.getuid() + 1)), operation_id=str(uuid.uuid4()), order=14)
                self.assertEqual(fixture.run("show-option", "-pv", "-t", "%0", "@holy_model_source").strip(), b"future-provider")
            finally:
                helper.close()
                fixture.close()

    def test_two_helpers_and_external_writer_preserve_metadata_and_replay_safety(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-metadata-") as folder:
            database = str(Path(folder) / "journal.sqlite")
            fixture.run("set-option", "-t", "$0", "@holy_agent_state_owner_v1", "holy")
            fixture.run("set-option", "-t", "$0", "@holy_host_state_db_v1", database)
            env = dict(os.environ, HOME=folder, HOLY_HOST_STATE_DATABASE=database)
            helpers = [AgentProcess(environment=env), AgentProcess(environment=env)]
            try:
                frames = helpers[0].inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                target = {"socket": fixture.name, "server_epoch": row["server_epoch"],
                          "session_id": row["session_id"], "created": row["session_created"], "uid": str(os.getuid())}
                title = "Title '\"; #(/bin/touch forbidden)\nline\ttwo"
                first = dict(target, title=base64.b64encode(title.encode()).decode(), title_stamp="100")
                identity = str(uuid.uuid4())
                result = operation_result(helpers[0], 2, "metadata.compareAndSet", first, operation_id=identity, order=1)
                self.assertEqual(result["status"], "applied")
                self.assertEqual(fixture.run("show-option", "-v", "-t", "$0", "@holy_title").decode().rstrip("\n"), title)
                self.assertEqual(operation_result(helpers[0], 3, "metadata.compareAndSet", first, operation_id=identity, order=1), result)
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helpers[0], 4, "metadata.compareAndSet", dict(first, title_stamp="101"), operation_id=identity, order=1)
                self.assertEqual(conflict.exception.code, "conflict")
                second = dict(target, title=base64.b64encode(b"newer").decode(), title_stamp="200")
                operation_result(helpers[1], 1, "metadata.compareAndSet", second, operation_id=str(uuid.uuid4()), order=1)
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helpers[0], 5, "metadata.compareAndSet", dict(first, title_stamp="150"), operation_id=str(uuid.uuid4()), order=2)
                self.assertEqual(conflict.exception.code, "conflict")
                # Independent tmux writer, outside both helper locks.
                fixture.run("set-option", "-t", "$0", "@holy_title_v1", base64.b64encode(b"external").decode(),
                            ";", "set-option", "-t", "$0", "@holy_title_updated_at_v1", "300")
                with self.assertRaises(agent.LinkError):
                    operation_result(helpers[1], 2, "metadata.compareAndSet", second, operation_id=str(uuid.uuid4()), order=2)
                self.assertEqual(fixture.run("show-option", "-v", "-t", "$0", "@holy_title_v1").strip(), base64.b64encode(b"external"))
                with self.assertRaises(agent.LinkError) as old:
                    operation_result(helpers[0], 6, "metadata.compareAndSet", first, operation_id=identity, order=1)
                self.assertEqual(old.exception.code, "outcome_unknown")
                superseded = operation_result(helpers[0], 7, "mutation.reconcile", dict(first, original_op="metadata.compareAndSet"))
                self.assertEqual(superseded["status"], "superseded")
                equal_conflict = operation_result(helpers[0], 8, "mutation.reconcile", dict(first, title_stamp="300", original_op="metadata.compareAndSet"))
                self.assertEqual(equal_conflict["status"], "unknown")
                seen = dict(target, seen="v1|seen|500|600", journal_timeout_ms="5000")
                operation_result(helpers[0], 9, "metadata.compareAndSet", seen, operation_id=str(uuid.uuid4()), order=3)
                import sqlite3
                with sqlite3.connect(database) as connection:
                    self.assertEqual(connection.execute("SELECT wire_value FROM host_indicator_state WHERE option_name='@holy_seen_v1'").fetchone()[0], seen["seen"])
                # Equal-stamp unread beats seen, including with two viewers.
                operation_result(helpers[1], 3, "metadata.compareAndSet", dict(seen, seen="v1|unread||600"), operation_id=str(uuid.uuid4()), order=3)
                with self.assertRaises(agent.LinkError):
                    operation_result(helpers[0], 10, "metadata.compareAndSet", seen, operation_id=str(uuid.uuid4()), order=4)
                self.assertFalse((Path(folder) / "forbidden").exists())
            finally:
                for helper in helpers:
                    helper.close()
                fixture.close()

    def test_real_git_round_trips_paths_and_origin_as_data(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-'$()-") as folder:
            root = Path(folder)
            subprocess.run(["/usr/bin/git", "init", "-q", str(root)], check=True)
            origin = "git@github.com:team/a;$(touch forbidden).git"
            subprocess.run(["/usr/bin/git", "-C", str(root), "remote", "add", "origin", origin], check=True)
            (root / "file\nwith\ttabs").write_text("untracked")
            helper = AgentProcess()
            try:
                reply = operation_result(helper, 1, "git.snapshot", {"directory": str(root)})
                self.assertEqual(os.path.realpath(reply["worktree"]), os.path.realpath(folder))
                self.assertIn("??", reply["status"])
                self.assertEqual(operation_result(helper, 2, "repo.origin", {"directory": str(root)})["origin"], origin)
                self.assertFalse((root / "forbidden").exists())
                self.assertEqual(operation_result(helper, 3, "worker.preflight", {"directory": str(root)})["exists"], "true")
                self.assertEqual(operation_result(helper, 4, "worker.preflight", {"directory": str(root / "missing")})["exists"], "false")
                small_dir = root / "small_untracked"
                small_dir.mkdir()
                (small_dir / "a.txt").write_text("a")
                (small_dir / "b.txt").write_text("b")
                expanded = operation_result(helper, 5, "git.snapshot", {"directory": str(root)})["status"]
                self.assertIn("small_untracked/a.txt", expanded)
                big_dir = root / "huge_untracked"
                big_dir.mkdir()
                for idx in range(510):
                    (big_dir / f"item_{idx}.txt").write_text("x")
                collapsed = operation_result(helper, 6, "git.snapshot", {"directory": str(root)})["status"]
                self.assertIn("?? huge_untracked/", collapsed)
                self.assertNotIn("huge_untracked/item_0.txt", collapsed)
            finally:
                helper.close()

    def test_parent_lead_register_carries_every_token_shape_and_refuses_the_rest(self):
        fixture = TmuxFixture()
        helper = AgentProcess()
        try:
            frames = helper.inventory([fixture.name])
            row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
            self.assertEqual((row["@holy_parent_lead_v1"], row["@holy_parent_lead_updated_at_v1"]), ("", ""))
            target = dict(socket=fixture.name, server_epoch=row["server_epoch"], session_id=row["session_id"],
                          created=row["session_created"], uid=str(os.getuid()))
            # mn-03fc34: a worker's parent Lead is the same versioned
            # register. Every token shape survives tmux's own formats.
            stamp, order = 700, 1
            for token in ("antigravity-58fbbcdc545b4e53", "58fbbcdc-545b-4e53-a8ee-b44668ec94b7",
                          "ses_d8613e73effe43hu5aPKhDjRe5", "host:lead.v1_a-b", "a" * 128, "none", ""):
                parent = dict(target, parent_lead=token, parent_lead_stamp=str(stamp))
                self.assertEqual(operation_result(helper, 10 + order, "metadata.compareAndSet", parent,
                                                  operation_id=str(uuid.uuid4()), order=order)["status"], "applied")
                for option, expected in (("@holy_parent_lead_v1", token), ("@holy_parent_lead_updated_at_v1", str(stamp))):
                    self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", option).decode().strip(), expected)
                stamp, order = stamp + 1, order + 1
            for code, value, at in (("conflict", "late-lead", "600"), ("conflict", "same-stamp", str(stamp - 1)),
                                    ("invalid_metadata", "a" * 129, "900"), ("invalid_metadata", "lead}; kill-server", "900"),
                                    ("invalid_metadata", "lead\n", "900"), ("invalid_metadata", "lead", "")):
                with self.assertRaises(agent.LinkError) as refused:
                    operation_result(helper, 10 + order, "metadata.compareAndSet",
                                     dict(target, parent_lead=value, parent_lead_stamp=at),
                                     operation_id=str(uuid.uuid4()), order=order)
                self.assertEqual(refused.exception.code, code, value)
                order += 1
            frames = helper.inventory([fixture.name], number=str(10 + order))
            parent_row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
            self.assertEqual((parent_row["@holy_parent_lead_v1"], parent_row["@holy_parent_lead_updated_at_v1"]),
                             ("", str(stamp - 1)))
        finally:
            helper.close()
            fixture.close()

    def test_lead_metadata_and_session_freshness_round_trip_across_runtimes(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-lead-freshness-") as folder:
            home = Path(folder)
            claude_dir = home / ".claude" / "projects" / "demo-proj"
            claude_dir.mkdir(parents=True)
            claude_file = claude_dir / "conv-claude.jsonl"
            claude_file.write_text(
                '{"type":"assistant","isSidechain":false,"message":{"usage":{"input_tokens":100,"cache_creation_input_tokens":320000}}}\n'
                '{"type":"system","subtype":"compact_boundary","compactMetadata":{"postTokens":14000}}\n',
                encoding="utf-8",
            )
            codex_dir = home / ".codex" / "sessions" / "2026" / "12" / "02"
            codex_dir.mkdir(parents=True)
            codex_file = codex_dir / "rollout-2026-12-02-conv-codex.jsonl"
            codex_file.write_text(
                '{"type":"compacted","payload":{"window_number":2}}\n'
                '{"type":"compacted","payload":{"window_number":3}}\n'
                '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":95000}}}}\n',
                encoding="utf-8",
            )
            agy_dir = home / ".gemini" / "antigravity-cli" / "brain" / "conv-agy" / ".system_generated" / "logs"
            agy_dir.mkdir(parents=True)
            agy_file = agy_dir / "transcript.jsonl"
            agy_file.write_text(
                '{"type":"CHECKPOINT"}\n'
                '{"type":"PLANNER_RESPONSE","input_tokens":50000,"cache_read_tokens":280000}\n',
                encoding="utf-8",
            )

            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                frames = helper.inventory([fixture.name])
                row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                self.assertEqual(row["@holy_lead_v1"], "")
                target = dict(socket=fixture.name, server_epoch=row["server_epoch"], session_id=row["session_id"],
                              created=row["session_created"], uid=str(os.getuid()))

                lead_args = dict(target, lead="1", lead_stamp="500")
                self.assertEqual(operation_result(helper, 2, "metadata.compareAndSet", lead_args,
                                                  operation_id=str(uuid.uuid4()), order=1)["status"], "applied")
                frames = helper.inventory([fixture.name], number="3")
                updated_row = next(frame["rows"][0] for frame in frames if frame["kind"] == "snapshot_chunk")
                self.assertEqual(updated_row["@holy_lead_v1"], "1")
                self.assertEqual(updated_row["@holy_lead_updated_at_v1"], "500")

                with self.assertRaises(agent.LinkError) as stale:
                    operation_result(helper, 4, "metadata.compareAndSet", dict(target, lead="0", lead_stamp="400"),
                                     operation_id=str(uuid.uuid4()), order=2)
                self.assertEqual(stale.exception.code, "conflict")

                self.assertEqual(operation_result(helper, 5, "metadata.compareAndSet", dict(target, lead="0", lead_stamp="600"),
                                                  operation_id=str(uuid.uuid4()), order=3)["status"], "applied")
                self.assertEqual(fixture.run("show-option", "-qv", "-t", "$0", "@holy_lead_v1").strip(), b"0")

                fresh = operation_result(helper, 6, "session.freshness", {
                    "queries": "claude|conv-claude,codex|conv-codex,antigravity|conv-agy,claude|missing-id"
                })
                self.assertEqual(fresh, {
                    "claude|conv-claude": "1|14000",
                    "codex|conv-codex": "2|95000",
                    "antigravity|conv-agy": "1|330000",
                })

                with agy_file.open("a", encoding="utf-8") as fh:
                    fh.write('{"type":"CONTEXT_SUMMARY"}\n{"type":"PLANNER_RESPONSE","input_tokens":42000}\n')
                fresh2 = operation_result(helper, 7, "session.freshness", {"queries": "antigravity|conv-agy"})
                self.assertEqual(fresh2, {"antigravity|conv-agy": "2|42000"})

                for idx, bad in enumerate(({"queries": "shell|abc"}, {"queries": "claude|../escape"}, {"extra": "1"}), 8):
                    with self.assertRaises(agent.LinkError) as err:
                        operation_result(helper, idx, "session.freshness", bad)
                    self.assertEqual(err.exception.code, "invalid_freshness_arguments")
            finally:
                helper.close()
                fixture.close()

    def test_worker_search_preserves_all_version_manager_locations(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-home-") as folder:
            home = Path(folder)
            tool = home / ".nvm/versions/node/v22.16.0/bin/codex"
            tool.parent.mkdir(parents=True)
            (home / ".nvm/versions/node/v24.19.0/bin").mkdir(parents=True)
            tool.write_text("#!/bin/sh\nexit 0\n")
            tool.chmod(0o700)
            # tmux remains on PATH; a unique local name is tested directly below.
            previous = os.environ.copy()
            try:
                os.environ["HOME"] = folder
                os.environ["PATH"] = "/usr/bin:/bin"
                self.assertEqual(agent.Operation.executable("codex"), str(tool))
                self.assertEqual(agent.Operation.executable("holy-p4-no-such-executable"), "")
                for location in (".volta/bin", ".bun/bin", ".opencode/bin", ".pyenv/shims", ".local/bin", ".npm-global/bin", ".npm/bin"):
                    with self.subTest(location=location):
                        path = home / location / "holy-test-executable"
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_text("#!/bin/sh\nexit 0\n")
                        path.chmod(0o700)
                        self.assertEqual(agent.Operation.executable("holy-test-executable"), str(path))
                        path.unlink()
            finally:
                os.environ.clear()
                os.environ.update(previous)

    def test_new_harness_discovery_and_preflight_use_owned_install_paths(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory(prefix="holy-harness-paths-") as folder:
            home = Path(folder)
            targets = {"droid": ".factory/bin/droid", "amp": ".amp/bin/amp",
                       "cursor-agent": ".local/share/cursor-agent/versions/2026.12.15/cursor-agent",
                       "agent": ".local/share/cursor-agent/versions/2026.12.15/agent"}
            for relative in targets.values():
                tool = home / relative
                tool.parent.mkdir(parents=True, exist_ok=True)
                tool.write_text("#!/bin/sh\nexit 0\n")
                tool.chmod(0o700)
            with patch.dict(os.environ, {"HOME": folder, "PATH": "/usr/bin:/bin"}), patch.object(agent.shutil, "which", return_value=None):
                for name, relative in targets.items():
                    self.assertEqual(agent.Operation.executable(name), str(home / relative))
            helper = AgentProcess(environment=dict(os.environ, HOME=folder, PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"))
            try:
                for number, name in enumerate(targets, 1):
                    result = operation_result(helper, number, "worker.preflight", {"executable": name})
                    self.assertEqual(result["path"], str(home / targets[name]))
                (home / targets["cursor-agent"]).unlink()
                result = operation_result(helper, 5, "worker.preflight", {"executable": "cursor-agent"})
                self.assertEqual(result["path"], str(home / targets["agent"]))
            finally:
                helper.close()

    def test_generic_agent_on_path_is_not_cursor_evidence(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory(prefix="holy-generic-agent-") as folder:
            path = Path(folder) / "bin/agent"
            path.parent.mkdir()
            path.write_text("#!/bin/sh\nexit 0\n")
            path.chmod(0o700)
            with patch.dict(os.environ, {"HOME": folder, "PATH": str(path.parent)}):
                self.assertEqual(agent.Operation.executable("agent"), "")
                self.assertEqual(agent.Operation.executable("cursor-agent"), "")

    def test_amp_notify_identity_uses_uuid_prefix_not_suffix(self):
        thread = "T-019b1234-5678-7abc-9def-0123456789ab"
        self.assertTrue(agent.notify_shares_identity("amp-019b123456787abc", thread))
        self.assertTrue(agent.notify_shares_identity("session-019b12345678", thread.lower()))
        self.assertFalse(agent.notify_shares_identity("session-0123456789ab", thread))

    def test_rejects_untyped_commands_and_option_injection(self):
        helper = AgentProcess()
        try:
            for number, op, args in [(1, "shell", {"command": "touch forbidden"}),
                                     (2, "git.snapshot", {"directory": "-C/tmp"}),
                                     (3, "worker.preflight", {"executable": "$(touch forbidden)"}),
                                     (4, "repo.origin", {"directory": "/", "command": "status"})]:
                with self.subTest(op=op, args=args), self.assertRaises(agent.LinkError):
                    operation_result(helper, number, op, args)
        finally:
            helper.close()

    def test_hung_read_cancels_without_starving_inventory_or_leaving_children(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-p4-tools-") as folder:
            git = Path(folder) / "git"
            git.write_text("#!/bin/sh\ntrap '' TERM\nsleep 600 &\nwait\n")
            git.chmod(0o700)
            helper = AgentProcess(environment=dict(os.environ, PATH=folder + ":" + os.environ["PATH"]))
            try:
                helper.send("request", request_id="1", op="git.snapshot", args={"directory": folder}, budget_ms=30000)
                helper.until("accepted")
                frames = helper.inventory([fixture.name], number="2")
                self.assertEqual(frames[-1]["coverage"][0]["status"], "complete")
                helper.send("cancel", request_id="1")
                error = helper.until("error")
                self.assertEqual(error["code"], "canceled")
                counts = helper.until("heartbeat")["children"]
                self.assertEqual(counts["started"], counts["reaped"])
                self.assertEqual(counts["live"], "0")
                self.assertEqual(operation_result(helper, 3, "worker.preflight", {"directory": folder})["exists"], "true")
            finally:
                helper.close()
                fixture.close()


if __name__ == "__main__":
    unittest.main()

class TargetLockTests(unittest.TestCase):
    def test_concurrent_first_creators_share_the_real_target_lock(self):
        import multiprocessing
        import threading
        context = multiprocessing.get_context("fork")
        barrier = context.Barrier(2)
        results = context.Queue()
        with tempfile.TemporaryDirectory(prefix="holy-target-lock-") as folder:
            homes = [Path(folder) / str(i) for i in range(40)]
            for home in homes:
                home.mkdir()
            def contend():
                try:
                    operation = agent.Operation.__new__(agent.Operation)
                    operation.cancel = threading.Event()
                    operation.deadline = time.monotonic() + 15
                    operation.request = {"args": dict(socket="private", server_epoch="e" * 64,
                                                     session_id="$0", created="1")}
                    for home in homes:
                        os.environ["HOME"] = str(home)
                        barrier.wait(timeout=5)
                        with operation.target_lock():
                            self.assertTrue((home / ".holy-host-link/operations.lock").is_file())
                        barrier.wait(timeout=5)
                    results.put(None)
                except BaseException as error:
                    results.put(repr(error))
                    barrier.abort()
            workers = [context.Process(target=contend) for _ in range(2)]
            try:
                for worker in workers:
                    worker.start()
                outcomes = [results.get(timeout=20) for _ in workers]
                for worker in workers:
                    worker.join(timeout=5)
                    self.assertEqual(worker.exitcode, 0)
                self.assertEqual(outcomes, [None, None])
            finally:
                for worker in workers:
                    if worker.is_alive():
                        worker.terminate()
                        worker.join(timeout=5)
                results.close()

    def test_existing_symlink_and_unsafe_mode_remain_refused(self):
        import threading
        from unittest import mock
        with tempfile.TemporaryDirectory(prefix="holy-target-lock-safety-") as folder:
            state = Path(folder) / ".holy-host-link"
            state.mkdir(mode=0o700)
            foreign = Path(folder) / "foreign"
            foreign.write_text("preserve")
            lock = state / "operations.lock"
            lock.symlink_to(foreign)
            operation = agent.Operation.__new__(agent.Operation)
            operation.cancel = threading.Event()
            operation.deadline = time.monotonic() + 5
            operation.request = {"args": dict(socket="private", server_epoch="e" * 64,
                                             session_id="$0", created="1")}
            with mock.patch.dict(os.environ, HOME=folder):
                with self.assertRaises(OSError), operation.target_lock():
                    self.fail("symlink granted a lock")
                self.assertEqual(foreign.read_text(), "preserve")
                lock.unlink()
                lock.write_text("")
                lock.chmod(0o644)
                with self.assertRaises(agent.LinkError) as error, operation.target_lock():
                    self.fail("unsafe mode granted a lock")
                self.assertEqual(error.exception.code, "unsafe_lock_file")


class ViewerDetachAbsenceTests(unittest.TestCase):
    """Real typed detach on UUID-owned servers, including reaping races."""

    def setUp(self):
        from test_session_operations import target
        self.fixture = TmuxFixture()
        self.addCleanup(self.fixture.close)
        self.fixture.run("set-option", "-s", "exit-empty", "off")
        self.folder = tempfile.TemporaryDirectory(prefix="holy-detach-absence-")
        self.addCleanup(self.folder.cleanup)
        self.environment = dict(os.environ, HOME=self.folder.name)
        self.helper = AgentProcess(environment=self.environment)
        self.addCleanup(lambda: self.helper.close())
        self.args = dict(target(self.helper, self.fixture), viewer_id=str(uuid.uuid4()))

    def detach(self, args=None):
        return operation_result(self.helper, 2, "viewer.detach", args or self.args,
                                operation_id=str(uuid.uuid4()), order=1)

    def restart_helper(self, source=None):
        self.helper.close()
        self.helper = AgentProcess(environment=self.environment, source=source)

    def test_reaped_session_is_applied_and_reconciles_after_helper_restart(self):
        self.fixture.run("new-session", "-d", "-s", "survivor", "sleep 600")
        self.fixture.run("kill-session", "-t", self.args["session_id"])
        expected = {"status": "applied", "outcome": "already_absent"}
        self.assertEqual(self.detach(), expected)
        self.restart_helper()
        self.assertEqual(operation_result(self.helper, 1, "mutation.reconcile",
                         dict(self.args, original_op="viewer.detach")), expected)
        self.fixture.run("has-session", "-t", "=survivor")

    def test_last_reaped_session_on_live_empty_server_is_proven_absent(self):
        self.fixture.run("kill-session", "-t", self.args["session_id"])
        self.assertEqual(self.detach(), {"status": "applied", "outcome": "already_absent"})
        self.assertEqual(self.fixture.run("list-sessions"), b"")

    def test_reaping_between_presence_and_target_lookup_is_idempotent(self):
        # Insert one real reap at the exact race boundary, only on this
        # request's UUID-owned server; production lookup and recheck still run.
        source = helper_source().replace(b'''        try:
            row = self.target_row()
        except LinkError as error:''', b'''        try:
            self.command([self.collector.tmux, "-N"] + host_socket_arguments(args["socket"])
                         + ["kill-session", "-t", args["session_id"]])
            row = self.target_row()
        except LinkError as error:''')
        self.restart_helper(source)
        self.assertEqual(self.detach(), {"status": "applied", "outcome": "already_absent"})

    def test_same_session_without_this_viewer_is_already_detached(self):
        self.assertEqual(self.detach(), {"status": "applied", "outcome": "already_detached"})
        self.fixture.run("has-session", "-t", self.args["session_id"])

    def test_reused_session_id_with_changed_creation_time_is_not_absence(self):
        with self.assertRaises(agent.LinkError) as error:
            self.detach(dict(self.args, created=str(int(self.args["created"]) + 1)))
        self.assertEqual(error.exception.code, "identity_changed")

    def test_replacement_server_is_not_absence(self):
        self.fixture.run("kill-server")
        self.fixture.run("-f", "/dev/null", "new-session", "-d", "-s", "replacement", "sleep 600")
        with self.assertRaises(agent.LinkError) as error:
            self.detach()
        self.assertEqual(error.exception.code, "identity_changed")
        self.fixture.run("has-session", "-t", "=replacement")

    def test_unreachable_server_preserves_command_error(self):
        self.fixture.run("kill-server")
        try:
            with self.assertRaises(agent.LinkError) as error:
                self.detach()
            self.assertEqual((error.exception.code, error.exception.stage), ("tmux_exit_1", "child"))
        finally:
            self.fixture.run("-f", "/dev/null", "new-session", "-d", "-s", "cleanup", "sleep 600")

    def test_census_command_failure_cannot_become_absence_on_live_server(self):
        source = helper_source().replace(
            b'                raw = self.command(prefix + ["list-sessions", "-F", "#{q:session_id}\\t#{q:session_created}"])',
            b'                raise LinkError("tmux_exit_1", "child", "fixture EMFILE")')
        self.assertNotEqual(source, helper_source())
        self.restart_helper(source)
        with self.assertRaises(agent.LinkError) as error:
            self.detach()
        self.assertEqual((error.exception.code, error.exception.stage), ("tmux_exit_1", "child"))
        self.fixture.run("has-session", "-t", self.args["session_id"])


class ViewerBatchTests(unittest.TestCase):
    """Exercise production batch decoding/fencing without a tmux server."""
    def setUp(self):
        import socket
        import types
        self.folder = tempfile.TemporaryDirectory(prefix='holy-viewer-batch-')
        self.socket_path = str(Path(self.folder.name) / 'socket')
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.bind(self.socket_path)
        self.boot = 'fixture-boot'
        self.epoch = agent.host_server_epoch(self.boot, '12', '100', self.socket_path, str(os.getuid()), os.stat(self.socket_path))
        self.queries = [dict(key=str(uuid.uuid4()), socket='owned-fixture', server_epoch=self.epoch,
            session_id='$' + str(i), created=str(1000+i), uid=str(os.getuid()), viewer_id=str(uuid.uuid4())) for i in range(50)]
        self.clients = []
        self.replaced = set()
        self.commands = []
        self.operation = agent.Operation.__new__(agent.Operation)
        self.operation.collector = types.SimpleNamespace(boot=self.boot, tmux='fixture-tmux')
        self.operation.request = {'args': {'queries': json.dumps(self.queries)}}
        def command(argv):
            self.commands.append(argv)
            if argv[3] == 'unavailable':
                raise agent.LinkError('command_failed')
            if 'list-clients' in argv:
                return ''.join('\t'.join(row) + '\n' for row in self.clients)
            self.assertIn('list-sessions', argv)
            after = any('list-clients' in prior for prior in self.commands)
            return ''.join('\t'.join(['12', '100', self.socket_path, str(os.getuid()), q['session_id'],
                '9000' if after and q['session_id'] in self.replaced else q['created'], '3.8']) + '\n' for q in self.queries[:50])
        self.operation.command = command

    def tearDown(self):
        self.socket.close()
        self.folder.cleanup()

    def execute(self):
        self.operation.request = {'op': 'viewers.inspect', 'args': {'queries': json.dumps(self.queries)}, 'budget_ms': 5000}
        agent.Operation.validate(self.operation.request)
        return json.loads(self.operation.viewers_inspect()['viewers'])

    def test_fifty_exact_viewers_need_three_commands_and_keep_individual_outcomes(self):
        self.clients = [['/dev/ttys' + str(i), str(800+i), '1200', q['session_id'], q['viewer_id']] for i,q in enumerate(self.queries)]
        answers = self.execute()
        self.assertEqual(len(self.commands), 3)
        self.assertEqual(len(answers), 50)
        for i,q in enumerate(self.queries):
            self.assertEqual(answers[q['key']]['status'], 'attached')
            self.assertEqual(answers[q['key']]['client_pid'], str(800+i))

    def test_replaced_target_does_not_poison_healthy_siblings_or_gain_old_proof(self):
        self.replaced.add('$7')
        answers = self.execute()
        self.assertEqual(answers[self.queries[7]['key']]['error'], 'identity_changed')
        self.assertEqual(sum(v.get('status') == 'prepared' for v in answers.values()), 49)

    def test_another_client_a_moved_viewer_and_ambiguous_viewer_are_not_attachment_proof(self):
        self.clients = [['/dev/ttys1', '800', '1200', '$0', str(uuid.uuid4())],
            ['/dev/ttys2', '801', '1200', '$20', self.queries[1]['viewer_id']],
            ['/dev/ttys3', '802', '1200', '$2', self.queries[2]['viewer_id']],
            ['/dev/ttys4', '803', '1200', '$2', self.queries[2]['viewer_id']]]
        answers = self.execute()
        self.assertEqual(answers[self.queries[0]['key']]['status'], 'prepared')
        self.assertEqual(answers[self.queries[1]['key']]['error'], 'viewer_moved')
        self.assertEqual(answers[self.queries[2]['key']]['error'], 'ambiguous_viewer')

    def test_unavailable_socket_has_its_own_error_and_does_not_mask_other_socket(self):
        self.queries.append(dict(self.queries[0], key=str(uuid.uuid4()), socket='unavailable'))
        answers = self.execute()
        self.assertEqual(answers[self.queries[-1]['key']]['error'], 'command_failed')
        self.assertEqual(answers[self.queries[0]['key']]['status'], 'prepared')

    def test_bad_or_duplicated_request_identity_is_refused_before_reading(self):
        self.queries.append(self.queries[0])
        with self.assertRaises(agent.LinkError): self.execute()
        self.assertEqual(self.commands, [])
        self.queries.pop()
        self.queries[0]['viewer_id'] = 'not-an-identity'
        with self.assertRaises(agent.LinkError): self.execute()
        self.assertEqual(self.commands, [])

class WorkerWorktreeAdmissionTests(unittest.TestCase):
    def test_worktree_requests_are_closed_typed_mutations(self):
        request = dict(op='worker.worktree', budget_ms=30000, operation_id=str(uuid.uuid4()), operation_order='1',
                       args=dict(directory='/srv/board', item='mn-123abc', action='prepare', token=str(uuid.uuid4())))
        agent.Operation.validate(request)
        for change in ({'item': 'mn-123abc;touch bad'}, {'item': '../main'}, {'action': 'force'},
                       {'directory': 'relative'}, {'directory': '/srv/board\nother'}, {'token': 'no'}, {'shell': 'rm -rf'}):
            with self.assertRaises(agent.LinkError):
                agent.Operation.validate(dict(request, args=dict(request['args'], **change)))
        unsigned = dict(request)
        unsigned.pop('operation_id')
        with self.assertRaises(agent.LinkError):
            agent.Operation.validate(unsigned)

    def test_dead_unix_socket_is_absent_but_live_listener_is_not(self):
        import socket
        from private_home import BASE
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            # macOS sockaddr_un paths are short, so use a relative pathname
            # inside this private directory without touching operator sockets.
            old = os.getcwd()
            try:
                os.chdir(folder)
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
                    listener.bind('listener')
                    listener.listen()
                    self.assertFalse(agent.worktree_socket_absent('listener'))
                self.assertTrue(agent.worktree_socket_absent('listener'))
                self.assertTrue(agent.worktree_socket_absent('missing'))
            finally:
                os.chdir(old)


class ShoggothOperationTests(unittest.TestCase):
    def test_create_and_restore_admit_shoggoth_with_exact_native_evidence(self):
        payload = dict(runtime="shoggoth", command="holy-shoggoth --frame salon", initial_input="", directory="/project",
            title="Holy Shoggoth", objective="", task_title="", task_source="", transport_target="studio", note="", note_stamp="",
            journal_timeout_ms="5000", environment={})
        self.assertEqual(agent.creation_payload(json.dumps(payload).encode())["runtime"], "shoggoth")
        attempt, conversation = str(uuid.uuid4()), str(uuid.uuid4())
        facts = dict.fromkeys(agent.RESTORE_FACTS, "")
        facts.update(pane_id="%3", pane_pid="200", pane_tty="/dev/ttys003", pane_dead="0", pane_current_path="/project",
            pid="100", start_time="1700000000", socket_path="/recorded/socket")
        facts.update({"@holy_runtime": "shoggoth", "@holy_restore_attempt_v1": attempt, "@holy_agent_state_owner_v1": "holy"})
        rows = {300: dict(pid=300, parent=200, tty="ttys003", start="native", name="python3.13"),
                200: dict(pid=200, parent=100, tty="ttys003", start="pane", name="zsh")}
        owner = agent.hook_binding("shoggoth", conversation, {"TMUX": "/recorded/socket,100,0", "TMUX_PANE": "%3"},
            facts, rows, 300, native=True)
        facts[agent.HOOK_OWNER] = owner
        facts[agent.HOOK_METADATA] = agent.hook_metadata_wire(owner, "shoggoth", 1000,
            dict(conversation=conversation, cwd="/project", model="studio-base-31b:base (salon)"))
        self.assertEqual(agent.restore_verdict(facts, rows, attempt, "shoggoth", conversation, "/project")["outcome"], "confirmed")
        self.assertEqual(agent.restore_verdict(facts, rows, attempt, "shoggoth", "different", "/project")["outcome"], "rejected")
        rows[300]["start"] = "reused"
        self.assertEqual(agent.restore_verdict(facts, rows, attempt, "shoggoth", conversation, "/project")["outcome"], "rejected")
