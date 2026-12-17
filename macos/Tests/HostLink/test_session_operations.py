import base64
import json
import os
import pty
import shlex
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock
import uuid

from private_home import unlink_tmux_socket
from test_agent import AGENT, AgentProcess, TmuxFixture, agent, helper_source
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
    def test_fleet_inspect_tolerates_live_pane_path_and_pid_changes(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix='holy-fleet-') as folder:
            # Change the real fixture pane after rich inspection but before the
            # second census. The production identity checks remain unchanged.
            mutation = ('            self.command([self.collector.tmux, "-L", args["socket"], '
                        '"respawn-pane", "-k", "-t", "=test:", "-c", ' + repr(folder) + ', "sleep 600"])\n')
            source = helper_source().replace(b'            after = self.socket_rows()',
                mutation.encode() + b'            after = self.socket_rows()')
            helper = AgentProcess(source=source)
            try:
                args = target(helper, fixture)
                old_pid = fixture.run('display-message', '-p', '-t', '=test:', '#{pane_pid}').strip()
                result = operation_result(helper, 2, 'sessions.inspect',
                    {key: args[key] for key in ('socket', 'server_epoch', 'uid')})
                self.assertEqual(set(json.loads(result['sessions'])), {args['session_id']})
                self.assertNotEqual(fixture.run('display-message', '-p', '-t', '=test:', '#{pane_pid}').strip(), old_pid)
                self.assertEqual(Path(fixture.run('display-message', '-p', '-t', '=test:', '#{pane_current_path}').decode().strip()).resolve(), Path(folder).resolve())
            finally:
                helper.close()
                fixture.close()

    def test_fleet_inspect_retries_once_for_new_sibling(self):
        fixture = TmuxFixture()
        mutation = '''            if attempt == 0:
                self.command([self.collector.tmux, "-L", args["socket"], "new-session", "-d", "-s", "sibling", "sleep 600"])
'''
        source = helper_source().replace(b'            after = self.socket_rows()',
            mutation.encode() + b'            after = self.socket_rows()')
        helper = AgentProcess(source=source)
        try:
            args = target(helper, fixture)
            result = operation_result(helper, 2, 'sessions.inspect',
                {key: args[key] for key in ('socket', 'server_epoch', 'uid')})
            sessions = json.loads(result['sessions'])
            self.assertEqual(len(sessions), 2)
            self.assertEqual({row.split('\x1f')[0] for row in sessions.values()}, {'test', 'sibling'})
        finally:
            helper.close()
            fixture.close()

    def test_fleet_inspect_keeps_membership_and_epoch_guards(self):
        original = {'$0': ('1', 'test')}
        changed = dict(original, **{'$1': ('2', 'sibling')})
        cases = (
            ([original, changed, changed, original], '$0\trow\n', 2),
            ([original, original], '$1\twrong member\n', 1),
            ([original, original], '$0\trow\n$0\tduplicate\n', 1),
            ([original, agent.LinkError('identity_changed', 'precondition')], '$0\trow\n', 1),
        )
        for snapshots, output, attempts in cases:
            with self.subTest(snapshots=snapshots, output=output):
                operation = object.__new__(agent.Operation)
                operation.request = {'args': {'socket': 'fixture'}}
                operation.socket_rows = Mock(side_effect=snapshots)
                operation.command = Mock(return_value=output)
                with self.assertRaises(agent.LinkError) as failure:
                    operation.sessions_inspect()
                self.assertEqual(failure.exception.code, 'identity_changed')
                self.assertEqual(operation.command.call_count, attempts)

    def test_absolute_source_keeps_identity_through_inspection_and_attachment(self):
        fixture = TmuxFixture()
        helper = AgentProcess()
        viewer = None
        master = None
        try:
            with tempfile.TemporaryDirectory(prefix="holy-source-") as folder:
                path = str(Path(folder) / "custom.sock")
                original = fixture.run("display-message", "-p", "#{socket_path}").decode().strip()
                os.symlink(original, path)
                frames = helper.inventory([path], number="1")
                rows = [row for frame in frames if frame["kind"] == "snapshot_chunk" for row in frame["rows"]]
                self.assertEqual(len(rows), 1)
                row = rows[0]
                self.assertEqual(row["socket_id"], path)
                args = {"socket": path, "server_epoch": row["server_epoch"], "session_id": row["session_id"],
                        "created": row["session_created"], "uid": str(os.getuid())}
                self.assertEqual(operation_result(helper, 2, "session.probe", args)["status"], "present")
                self.assertEqual(operation_result(helper, 3, "session.inspect", args)["stdout"].split("\x1f")[0], "test")
                batch = operation_result(helper, 4, "sessions.inspect",
                    {key: args[key] for key in ("socket", "server_epoch", "uid")})
                self.assertIn(args["session_id"], json.loads(batch["sessions"]))
                # Automatic discovery collapses an alias onto the already-known source.
                collector = agent.Collector(fixture.tmux, "fixture", type("Children", (), {})())
                self.assertEqual(collector.sources([folder], known=[fixture.name])["scopes"], [fixture.name])
                attach = {key: value for key, value in args.items() if key != "uid"}
                attach["viewer_id"] = str(uuid.uuid4())
                master, slave = pty.openpty()
                viewer = subprocess.Popen([sys.executable, str(AGENT.with_name("holy_host_attach.py")), json.dumps(attach)],
                    stdin=slave, stdout=slave, stderr=slave, start_new_session=True,
                    env=dict(fixture.env, TERM="xterm-256color"))
                os.close(slave)
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    if fixture.run("list-clients", "-F", "#{client_pid}").decode().strip():
                        break
                    time.sleep(.01)
                self.assertIsNone(viewer.poll(), "the exact custom source must attach")
                self.assertTrue(fixture.run("list-clients", "-F", "#{client_pid}").decode().strip())
                refused = subprocess.run([sys.executable, str(AGENT.with_name("holy_host_attach.py")),
                    json.dumps(dict(attach, server_epoch="0" * 64))], capture_output=True, env=fixture.env, timeout=5)
                self.assertNotEqual(refused.returncode, 0)
                self.assertIn(b"server identity changed", refused.stderr)
                with self.assertRaises(agent.LinkError):
                    agent.Operation.validate_target(dict(args, socket="relative/socket"))
        finally:
            if viewer is not None:
                if viewer.poll() is None:
                    viewer.terminate()
                viewer.wait(timeout=5)
            if master is not None:
                os.close(master)
            helper.close()
            fixture.close()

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
            probe_started = time.monotonic()
            probe = operation_result(helper, 4, "session.probe", {k: v for k, v in args.items() if k != "viewer_id"})
            self.assertEqual(probe, {"status": "present"})
            self.assertLess(time.monotonic() - probe_started, 1)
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

    def test_manna_linked_worktree_infers_repository_title_and_runtime_without_options(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-manna-inspect-") as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                root = Path(folder) / "canonical-project"
                root.mkdir()
                subprocess.run(["git", "init", "-q", str(root)], check=True)
                subprocess.run(["git", "-C", str(root), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test",
                                "commit", "--allow-empty", "-qm", "fixture"], check=True)
                worktree = root / ".dev/worktrees/manna-mn-a1b2c3"
                subprocess.run(["git", "-C", str(root), "worktree", "add", "-qb", "manna/mn-a1b2c3", str(worktree)], check=True)
                executable = Path(folder) / "codex"
                subprocess.run(["/usr/bin/cc", "-x", "c", "-o", str(executable), "-"],
                               input="#include <unistd.h>\nint main(void) { sleep(600); return 0; }\n", text=True, check=True)
                name = "manna-worker-mn-a1b2c3-12345678"
                fixture.run("new-session", "-d", "-s", name, "-c", str(worktree), "exec " + shlex.quote(str(executable)) + " 600")
                fixture.wait_for_command(name, "codex")
                args = target(helper, fixture, name=name)
                result = operation_result(helper, 2, "session.inspect", args)
                fields = result["stdout"].strip("\n").split("\x1f")
                self.assertEqual(fields[3:5], ["canonical-project", "codex"])
                self.assertEqual(fields[23], "0")
            finally:
                helper.close()
                fixture.close()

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
                fixture.run("set-option", "-t", "=rich:", "@holy_parent_lead_v1", "antigravity-58fbbcdc545b4e53")
                fixture.run("set-option", "-t", "=rich:", "@holy_parent_lead_updated_at_v1", "700")
                args = target(helper, fixture, name="rich")
                result = operation_result(helper, 2, "session.inspect", args)
                fields = result["stdout"].strip("\n").split("\x1f")
                self.assertEqual(len(fields), 32)
                self.assertEqual(fields[28:], ["", "", "antigravity-58fbbcdc545b4e53", "700"])
                self.assertEqual(fields[:5], ["rich", "0", "1", "Stable project", "claude"])
                self.assertEqual(Path(fields[6]).resolve(), directory.resolve())
                self.assertEqual(Path(fields[10]).resolve(), directory.resolve())
                self.assertEqual(fields[17], "1")
                self.assertEqual(fields[19], base64.b64encode(b"note").decode())
                self.assertEqual(operation_result(helper, 3, "session.probe", args)["status"], "present")
                with self.assertRaises(agent.LinkError) as wrong:
                    operation_result(helper, 4, "session.inspect", dict(args, server_epoch="0" * 64))
                self.assertEqual(wrong.exception.code, "identity_changed")
                batch = operation_result(helper, 5, "sessions.inspect",
                    {"socket": fixture.name, "server_epoch": args["server_epoch"], "uid": args["uid"]})
                sessions_map = json.loads(batch["sessions"])
                self.assertIn(args["session_id"], sessions_map)
                self.assertEqual(sessions_map[args["session_id"]], result["stdout"])
                stats = helper.until("heartbeat")["children"]
                self.assertEqual(stats["started"], stats["reaped"])
            finally:
                helper.close()
                fixture.close()

    def test_rich_inspector_reads_only_matched_process_trees_from_a_busy_host(self):
        fixture = TmuxFixture()
        with tempfile.TemporaryDirectory(prefix="holy-busy-host-") as folder:
            try:
                fixture.run("new-session", "-d", "-s", "deep", "sleep 600")
                fixture.run("new-session", "-d", "-s", "too-deep", "sleep 600")
                panes = dict(line.split("|") for line in
                             fixture.run("list-sessions", "-F", "#{session_name}|#{pane_pid}").decode().splitlines())
                # The fourth level down is inspected and the fifth is not. The
                # nearest agent wins even when a deeper one is listed first.
                table = ["910005 910004 codex", "910004 910003 /opt/bin/claude --resume 'codex"]
                for base, pane, depth in ((910000, panes["deep"], 3), (920000, panes["too-deep"], 4)):
                    for level in range(1, depth + 1):
                        table.append("%d %s sh -c wrapper" % (base + level, pane if level == 1 else base + level - 1))
                table.append("920005 920004 claude")
                table += ["%s 1 sleep 600" % pane for pane in panes.values()]
                # 16 MB of unrelated arguments: read a byte at a time, this
                # table alone outlasts converge's five-second inspection.
                table += ["%d 1 /usr/bin/unrelated %s" % (200000 + index, "x" * 8192) for index in range(2048)]
                root = Path(folder)
                (root / "table").write_text("\n".join(table) + "\n")
                (root / "ps").write_text("#!/bin/sh\necho read >> %s\nexec cat %s\n" % (
                    shlex.quote(str(root / "reads")), shlex.quote(str(root / "table"))))
                (root / "ps").chmod(0o755)
                environment = dict(fixture.env, PATH=folder + os.pathsep + fixture.env["PATH"])
                script = AGENT.with_name("holy_host_inspect.zsh").read_text()

                def inspect(session):
                    result = subprocess.run(["/bin/zsh", "-c", script, "holy-session-inspect", fixture.name, session, "0"],
                                            capture_output=True, env=environment, timeout=5, check=True)
                    return [line.split("\x1f") for line in result.stdout.decode().splitlines()]

                self.assertEqual(inspect("absent"), [])
                self.assertFalse((root / "reads").exists(), "a request that matches nothing must not read processes")
                deep = inspect("deep")
                self.assertEqual([(len(row), row[0], row[4]) for row in deep], [(32, "deep", "claude")])
                self.assertEqual({row[0]: row[4] for row in inspect("")}, {"deep": "claude", "too-deep": "", "test": ""})
                self.assertEqual((root / "reads").read_text().splitlines(), ["read", "read"],
                                 "each inspection reads the process table once")
            finally:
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
                unlink_tmux_socket(fixture.name, fixture.env)
