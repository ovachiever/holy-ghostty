"""Real CLI/SQLite fixtures. All data and credential instrumentation use private HOME."""
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
import uuid

from test_agent import AgentProcess, TmuxFixture, agent, helper_source
from test_operations import operation_result


class BoardArchiveTests(unittest.TestCase):
    def test_locate_reads_35_boards_through_host_link_without_an_origin_board(self):
        binary = shutil.which("agent-do")
        self.assertIsNotNone(binary)
        with tempfile.TemporaryDirectory(prefix="holy-board-locate-") as folder:
            home = Path(folder)
            env = {key: value for key, value in os.environ.items() if key in ("PATH", "TMPDIR", "USER", "LOGNAME", "LANG")}
            env["HOME"] = folder
            registry = home / ".agent-do/manna/serve"
            registry.mkdir(parents=True)
            boards = {}
            for i in range(35):
                root = home / ("board-" + str(i))
                manna = root / ".manna"
                manna.mkdir(parents=True)
                (manna / "issues.jsonl").write_text(json.dumps({
                    "id": "mn-abcdef" if i == 0 else "mn-111111", "title": "target", "status": "open"}) + "\n")
                # Full-state derivation of unrelated boards would block here.
                if i != 0:
                    os.mkfifo(manna / "drift.yaml")
                boards[str(i)] = {"path": str(root)}
            (home / "board-33/.manna/issues.jsonl").write_text("malformed")
            (registry / "boards.json").write_text(json.dumps({"boards": boards}))
            helper = AgentProcess(environment=env)
            try:
                for number, item, expected in ((1, "mn-abcdef", 1), (2, "mn-222222", 0)):
                    started = time.monotonic()
                    result = operation_result(helper, number, "board.locate", {"id": item}, budget=2000)
                    elapsed = time.monotonic() - started
                    self.assertEqual(result["exit_code"], "0", result)
                    payload = json.loads(result["stdout"])
                    self.assertEqual(len(payload["matches"]), expected)
                    self.assertEqual(len(payload["unreadable"]), 1)
                    self.assertEqual(payload["examined"], 35)
                    self.assertLess(elapsed, 2)
                    print("MN705D1F Host Link locate", item, "seconds=", elapsed)
                # Two holders must survive transport as two choices.
                (home / "board-1/.manna/issues.jsonl").write_text((home / "board-0/.manna/issues.jsonl").read_text())
                result = operation_result(helper, 3, "board.locate", {"id": "mn-abcdef"}, budget=2000)
                self.assertEqual(len(json.loads(result["stdout"])["matches"]), 2)
                for number, arguments in ((4, {"id": "mn-abcdef", "directory": str(home)}),
                                           (5, {"id": "mn-abcdeF"}), (6, {"id": "mn-abcdef; touch bad"})):
                    with self.assertRaises(agent.LinkError):
                        operation_result(helper, number, "board.locate", arguments, budget=2000)
                self.assertFalse((home / ".manna").exists())
            finally:
                helper.close()

    def test_real_board_state_action_reconciliation_root_fence_and_credentials(self):
        binary = shutil.which("agent-do")
        self.assertIsNotNone(binary)
        with tempfile.TemporaryDirectory(prefix="holy-p4-board-") as folder:
            home = Path(folder)
            root = home / "repo with ' 雪"
            root.mkdir()
            env = {key: value for key, value in os.environ.items() if key in ("PATH", "TMPDIR", "USER", "LOGNAME", "LANG")}
            env["HOME"] = folder
            subprocess.run(["git", "init", "-q", str(root)], env=env, check=True)
            for argv in (["manna", "init"], ["manna", "create", "Host Link fixture"]):
                result = subprocess.run([binary] + argv, cwd=root, env=env, capture_output=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stderr.decode())
            item = json.loads((root / ".manna/issues.jsonl").read_text().splitlines()[0])["id"]
            # Observe the actual child boundary, then exec the real CLI. This
            # instrumentation does not manufacture a successful CLI response.
            bindir = home / "bin"
            bindir.mkdir()
            wrapper = bindir / "agent-do"
            wrapper.write_text("#!" + sys.executable + "\nimport os,json,hashlib\n"
                "record={k:(hashlib.sha256(os.environ[k].encode()).hexdigest() if k.endswith('TOKEN') else os.environ[k]) "
                "for k in ('MANNA_SESSION_ID','MANNA_SESSION_TOKEN','CLAUDE_SESSION_ID','CODEX_THREAD_ID') if k in os.environ}\n"
                "if not os.environ.get('HOLY_FIXTURE_OBSERVED'):\n with open(os.path.join(os.environ['HOME'],'child-env.jsonl'),'a') as f: f.write(json.dumps(record)+'\\n')\n"
                "os.environ['HOLY_FIXTURE_OBSERVED']='1'\n"
                "os.execve(" + repr(binary) + ",[" + repr(binary) + "]+__import__('sys').argv[1:],os.environ)\n")
            wrapper.chmod(0o700)
            helper_env = dict(env, PATH=str(bindir) + os.pathsep + env["PATH"], MANNA_SESSION_TOKEN="foreign-inherited-token",
                              MANNA_SESSION_ID="foreign", CLAUDE_SESSION_ID="foreign", CODEX_THREAD_ID="foreign")
            helper = AgentProcess(environment=helper_env)
            try:
                state = operation_result(helper, 1, "board.state", {"directory": str(root)}, budget=30000)
                self.assertEqual(state["exit_code"], "0", state)
                self.assertTrue(json.loads(state["stdout"])["success"])
                token = uuid.uuid4().hex + uuid.uuid4().hex
                claimant = "holy-p4-" + uuid.uuid4().hex[:12]
                args = {"directory": str(root), "argv": json.dumps(["manna", "claim", item]), "action_id": str(uuid.uuid4()),
                        "claimant_id": claimant, "claimant_token": token}
                args.update({key: state[key] for key in ("root_device", "root_inode", "uid", "host_boot_id")})
                identity = str(uuid.uuid4())
                result = operation_result(helper, 2, "board.action", args, budget=30000, operation_id=identity, order=1)
                self.assertEqual(result["exit_code"], "0", result)
                replay = operation_result(helper, 3, "board.action", args, budget=30000, operation_id=identity, order=1)
                self.assertEqual(replay, result)
                reconciled = operation_result(helper, 4, "mutation.reconcile",
                    dict({key: value for key, value in args.items() if key != "claimant_token"}, original_op="board.action"), budget=30000)
                self.assertEqual(reconciled["status"], "applied")
                estate = operation_result(helper, 5, "board.estate", {}, budget=30000)
                self.assertEqual(estate["exit_code"], "0")
                self.assertIn("boards", json.loads(estate["stdout"]))
                records = [json.loads(line) for line in (home / "child-env.jsonl").read_text().splitlines()]
                self.assertEqual(len(records), 4)  # replay never executes a child
                self.assertEqual(records[0], {})
                self.assertEqual(records[1], {"MANNA_SESSION_ID": claimant, "MANNA_SESSION_TOKEN": hashlib.sha256(token.encode()).hexdigest()})
                self.assertEqual(records[2:], [{}, {}])
                self.assertNotIn(token, json.dumps([state, result, replay, reconciled, estate]))
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helper, 10, "board.action", dict(args, argv=json.dumps(["manna", "abandon", item])),
                                     operation_id=identity, order=1)
                self.assertEqual(conflict.exception.code, "conflict")
                helper.close()
                source = helper_source().replace(b"self.finished_execution = True", b'''self.finished_execution = True
            if self.request["op"] == "board.action":
                with open(os.path.join(os.environ["HOME"], "action-committed"), "w") as receipt:
                    receipt.write("committed")
                time.sleep(2)
''')
                helper = AgentProcess(environment=helper_env, source=source)
                release = dict(args, argv=json.dumps(["manna", "abandon", item]), action_id=str(uuid.uuid4()))
                helper.send("request", request_id="1", op="board.action", args=release, budget_ms=30000,
                            operation_id=str(uuid.uuid4()), operation_order="1")
                deadline = time.monotonic() + 30
                while not (home / "action-committed").exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue((home / "action-committed").exists())
                helper.process.kill()  # Fixture helper, after its real CLI was reaped.
                helper.process.wait(timeout=5)
                helper.close()
                helper = AgentProcess(environment=helper_env)
                recovered = operation_result(helper, 1, "mutation.reconcile",
                    dict({key: value for key, value in release.items() if key != "claimant_token"}, original_op="board.action"), budget=30000)
                self.assertEqual(recovered["status"], "applied")
                self.assertEqual(len((home / "child-env.jsonl").read_text().splitlines()), 6)
                for argv in (["manna", "delete", "--all"], ["manna", "serve"], ["sh", "-c", "true"]):
                    with self.assertRaises(agent.LinkError):
                        operation_result(helper, 6 + (["manna", "delete", "--all"], ["manna", "serve"], ["sh", "-c", "true"]).index(argv),
                            "board.action", dict(args, argv=json.dumps(argv)), operation_id=str(uuid.uuid4()), order=2)
                moved = home / "old-repo"
                root.rename(moved)
                root.mkdir()
                (root / ".manna").mkdir()
                with self.assertRaises(agent.LinkError) as changed:
                    operation_result(helper, 9, "board.action", args, operation_id=str(uuid.uuid4()), order=2)
                self.assertEqual(changed.exception.code, "board_identity_changed")
                self.assertEqual(len((home / "child-env.jsonl").read_text().splitlines()), 6)
            finally:
                helper.close()

    def test_board_state_types_an_absent_board_and_carries_an_uninitialized_refusal(self):
        # mn-8993cd. Holy's Board client reads exactly this failure as "no board
        # in that directory" (HolyMannaBoardClient.isAbsentBoardReply) and a
        # Manna-id link then searches the host's other boards. A directory
        # whose .manna exists but was never initialized passes the open and
        # answers in the real CLI's own words instead.
        binary = shutil.which("agent-do")
        self.assertIsNotNone(binary)
        with tempfile.TemporaryDirectory(prefix="holy-board-absent-") as folder:
            home = Path(folder)
            env = {key: value for key, value in os.environ.items() if key in ("PATH", "TMPDIR", "USER", "LOGNAME", "LANG")}
            env["HOME"] = folder
            umbrella = home / "Custom-Coding"
            umbrella.mkdir()
            uninitialized = home / "registered"
            (uninitialized / ".manna").mkdir(parents=True)
            # The premise: a directory with no board, a path that does not
            # exist, and a board directory nothing ever initialized.
            self.assertTrue(umbrella.is_dir() and not (umbrella / ".manna").exists())
            self.assertFalse((home / "gone").exists())
            self.assertEqual(list((uninitialized / ".manna").iterdir()), [])
            helper = AgentProcess(environment=env)
            try:
                for number, directory in ((1, umbrella), (2, home / "gone")):
                    with self.assertRaises(agent.LinkError) as absent:
                        operation_result(helper, number, "board.state", {"directory": str(directory)}, budget=30000)
                    self.assertEqual((absent.exception.code, absent.exception.stage), ("FileNotFoundError", "operation"))
                refusal = operation_result(helper, 3, "board.state", {"directory": str(uninitialized)}, budget=30000)
                self.assertEqual(refusal["exit_code"], "2", refusal)
                reply = json.loads(refusal["stdout"])
                self.assertIs(reply["success"], False)
                self.assertTrue(reply["error"].startswith("Storage not initialized."), reply)
                # Neither answer left a board behind in a directory that had none.
                self.assertFalse((umbrella / ".manna").exists())
                self.assertEqual(list((uninitialized / ".manna").iterdir()), [])
            finally:
                helper.close()

    def test_chunked_request_cancel_and_bad_digest_never_start_an_archive_child(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-upload-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                before = None
                helper.send("heartbeat")
                while before is None:
                    frame, _ = helper.frame()
                    before = frame.get("children")
                body = b"x" * 100000
                helper.send("request_start", request_id="1", op="archive.query", args={}, budget_ms=5000,
                            body_bytes=str(len(body)), body_sha256=hashlib.sha256(body).hexdigest())
                helper.send("request_part", request_id="1", index="0", data=base64.b64encode(body[:32768]).decode())
                helper.send("cancel", request_id="1")
                while True:
                    frame, _ = helper.frame()
                    if frame.get("request_id") == "1" and frame["kind"] == "error":
                        self.assertEqual(frame["code"], "canceled_before_start")
                        break
                helper.send("request_start", request_id="2", op="archive.query", args={}, budget_ms=5000,
                            body_bytes="1", body_sha256=hashlib.sha256(b"y").hexdigest())
                helper.send("request_part", request_id="2", index="0", data="eA==")
                helper.send("request_commit", request_id="2", parts="1")
                while True:
                    frame, _ = helper.frame()
                    if frame.get("request_id") == "2" and frame["kind"] == "error":
                        self.assertEqual(frame["code"], "invalid_body_digest")
                        break
                while True:
                    frame, _ = helper.frame()
                    if "children" in frame:
                        self.assertEqual(frame["children"], before)
                        break
            finally:
                helper.close()

    def test_archive_readonly_paging_schema_failure_and_large_page_bound(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-archive-") as folder:
            database = Path(folder) / "Library/Application Support/org.holyghostty.app/HolyGhostty/holy-archive.sqlite3"
            database.parent.mkdir(parents=True)
            with sqlite3.connect(database) as connection:
                connection.execute("CREATE TABLE archive_messages(id TEXT,session_id TEXT,role TEXT,content TEXT,timestamp REAL,sequence INTEGER)")
                connection.executemany("INSERT INTO archive_messages VALUES(?,?,?,?,?,?)",
                    [(str(i), "literal ' ; DROP TABLE archive_messages; 雪", "assistant", "row " + str(i), None, i) for i in range(4)])
                connection.execute("PRAGMA user_version=1")
            original = hashlib.sha256(database.read_bytes()).hexdigest()
            request = {"operation": "messages", "session_id": "literal ' ; DROP TABLE archive_messages; 雪", "limit": 2, "offset": 1,
                       "supported_schema_version": 1, "bundle_identifiers": ["org.holyghostty.app"]}
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                payload = lambda value: {"request": base64.b64encode(json.dumps(value).encode()).decode()}
                result = operation_result(helper, 1, "archive.query", payload(request))
                page = json.loads(result["stdout"])
                self.assertEqual(page["total"], 4)
                self.assertEqual([row["content"] for row in page["messages"]], ["row 1", "row 2"])
                self.assertEqual(hashlib.sha256(database.read_bytes()).hexdigest(), original)
                for number, invalid in enumerate((dict(request, supported_schema_version=0), dict(request, operation="delete"), dict(request, limit=-1)), 2):
                    failure = operation_result(helper, number, "archive.query", payload(invalid))
                    self.assertNotEqual(failure["exit_code"], "0")
                    self.assertTrue(failure["stderr"])
                self.assertEqual(hashlib.sha256(database.read_bytes()).hexdigest(), original)
                with sqlite3.connect(database) as connection:
                    connection.execute("UPDATE archive_messages SET content=? WHERE sequence=1", ("x" * (16 * 1024 * 1024),))
                with self.assertRaises(agent.LinkError) as oversized:
                    operation_result(helper, 5, "archive.query", payload(request), budget=15000)
                self.assertEqual(oversized.exception.code, "response_too_large")
                # The failed read does not poison the link or its child accounting.
                small = operation_result(helper, 6, "archive.query", payload(dict(request, offset=2)))
                self.assertEqual([row["content"] for row in json.loads(small["stdout"])["messages"]], ["row 2", "row 3"])
            finally:
                helper.close()
