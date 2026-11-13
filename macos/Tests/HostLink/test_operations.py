import base64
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
                with self.assertRaises(agent.LinkError):
                    operation_result(helper, 4, "modelLabel.update", dict(target, uid=str(os.getuid() + 1)), operation_id=str(uuid.uuid4()), order=3)
                self.assertEqual(fixture.run("show-option", "-pv", "-t", "%0", "@holy_model_source").strip(), b"claude")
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
            finally:
                helper.close()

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
