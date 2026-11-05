"""session.notify and coord.wake: inbox-socket delivery and coord-wake/1 verbs through the real helper.

Fixtures are isolated: a UUID tmux server, a fixture process standing in for the
harness (it binds its own inbox socket like the runtime does), a private socket
directory and a stub agent-do. No Holy app, no live session, no real inbox.
"""
import json
import os
import subprocess
import tempfile
import time
import unittest
import uuid
from pathlib import Path

from test_agent import AGENT, AgentProcess, TmuxFixture, agent, helper_source
from test_operations import operation_result, operation_start
from test_session_operations import target

INSTRUCTION = "The ledger has entries concerning you; run `agent-do coord interrupts` and `agent-do coord drops --for-me`."
HARNESS = r'''
import os, socket, sys, time
directory, log = sys.argv[1], sys.argv[2]
bind = len(sys.argv) < 4 or sys.argv[3] != "--no-inbox"
open(log + ".pid", "w").write(str(os.getpid()))
if bind:
    path = os.path.join(directory, str(os.getpid()) + ".sock")
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(path); os.chmod(path, 0o600); server.listen(4)
    while True:
        conn, _ = server.accept()
        data = b""
        while True:
            block = conn.recv(65536)
            if not block:
                break
            data += block
        with open(log, "ab") as stream:
            stream.write(data)
        conn.close()
time.sleep(600)
'''


def now_ms():
    return int(time.time() * 1000)


class NotifyFixture:
    """A fixture process inside a tmux pane that binds `<dir>/<pid>.sock` exactly like the runtime."""
    def __init__(self, tmux, extra_args=()):
        self.tmux = tmux
        self.folder = tempfile.mkdtemp(prefix="holy-notify-")
        self.sockets = os.path.join(self.folder, "socks")
        os.mkdir(self.sockets, 0o700)
        self.log = os.path.join(self.folder, "inbox.log")
        script = os.path.join(self.folder, "harness.py")
        Path(script).write_text(HARNESS)
        tmux.run("new-session", "-d", "-s", "worker", "--", "/usr/bin/python3", script, self.sockets, self.log, *extra_args)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and not os.path.exists(self.log + ".pid"):
            time.sleep(0.01)
        self.pid = int(Path(self.log + ".pid").read_text())
        self.pid_start = subprocess.check_output(["ps", "-p", str(self.pid), "-o", "lstart="], text=True).strip()
        self.pane = tmux.run("display-message", "-p", "-t", "=worker:", "#{pane_id}").decode().strip()
        self.session = "fixture-" + uuid.uuid4().hex
        self.set_lifecycle("finished", "turn-finished")
        tmux.run("set-option", "-pq", "-t", self.pane, "@holy_harness_identity_v1",
                 "v1|claude|idle|%d|%d-identity|%s|identity" % (now_ms(), now_ms(), self.session))
        if "--no-inbox" not in extra_args:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline and not os.path.exists(os.path.join(self.sockets, "%d.sock" % self.pid)):
                time.sleep(0.01)

    def set_lifecycle(self, lifecycle, reason, source="claude"):
        self.tmux.run("set-option", "-pq", "-t", self.pane, "@holy_agent_state_v1",
                      "v1|%s|%s|%d|%d-%d|%s|%s" % (source, lifecycle, now_ms(), now_ms(), os.getpid(), self.session, reason))

    def frames(self):
        if not os.path.exists(self.log):
            return []
        return [json.loads(line) for line in Path(self.log).read_bytes().split(b"\n") if line]

    def environment(self):
        return dict(os.environ, HOME=self.folder, HOLY_NOTIFY_SOCKET_DIRECTORIES=self.sockets)

    def args(self, helper, fixture, **overrides):
        if getattr(self, "_target", None) is None:
            self._target = target(helper, fixture, name="worker")
        base = dict(self._target)
        base.update(pane=self.pane, runtime="claude", expected_pid=str(self.pid), expected_pid_start=self.pid_start,
                    expected_session=self.session, instruction=INSTRUCTION, request_id="wrq-" + uuid.uuid4().hex[:12],
                    mode="deliver", confirm_ms="0")
        base.update(overrides)
        return base


class NotifyProgramTests(unittest.TestCase):
    def test_request_grammar_and_frame_shape(self):
        request = {"pane": "%7", "runtime": "claude", "expected_pid": "4242", "expected_pid_start": "Tue Nov  3 11:05:03 2026",
                   "expected_session": "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", "instruction": INSTRUCTION,
                   "request_id": "wrq-2ace20b071f9", "mode": "deliver"}
        self.assertEqual(agent.notify_request(dict(request)), request)
        for broken in ({"pane": "7"}, {"mode": "typing"}, {"expected_pid": "0"}, {"instruction": ""},
                       {"instruction": "x\x1b[2J"}, {"request_id": "wrq 1"}, {"extra": "field"}):
            with self.subTest(broken=broken):
                with self.assertRaises(agent.NotifyError):
                    agent.notify_request(dict(request, **broken))
        frame = json.loads(agent.notify_frame(request, request["expected_session"]).decode())
        self.assertEqual(frame["type"], "user")
        self.assertEqual(frame["session_id"], request["expected_session"])
        self.assertEqual(frame["message"], {"role": "user", "content": INSTRUCTION})
        self.assertEqual(frame["uuid"], str(uuid.uuid5(uuid.NAMESPACE_URL, "holy-notify:wrq-2ace20b071f9")))
        self.assertNotIn("session_id", json.loads(agent.notify_frame(request, "").decode()))

    def test_identity_join_follows_the_shared_hex_prefix_law(self):
        full = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
        self.assertTrue(agent.notify_shares_identity(full, "fb3764c3330" + "8"))
        self.assertTrue(agent.notify_shares_identity("session-fb3764c33308", full))
        self.assertTrue(agent.notify_shares_identity(full, full.upper()))
        self.assertFalse(agent.notify_shares_identity(full, "fb3764c3330"))  # eleven hex characters: ambiguous
        self.assertFalse(agent.notify_shares_identity(full, "0123456789abcdef"))
        self.assertFalse(agent.notify_shares_identity("", full))


class SessionNotifyOperationTests(unittest.TestCase):
    def test_idle_worker_receives_exactly_one_bound_frame_and_replay_sends_nothing(self):
        tmux = TmuxFixture()
        worker = NotifyFixture(tmux)
        helper = AgentProcess(environment=worker.environment())
        try:
            args = worker.args(helper, tmux)
            identity = str(uuid.uuid4())
            result = operation_result(helper, 2, "session.notify", args, operation_id=identity, order=1)
            self.assertEqual((result["status"], result["outcome"]), ("applied", "submitted"))
            self.assertIn("inbox " + os.path.join(worker.sockets, "%d.sock" % worker.pid), result["evidence"])
            self.assertIn("identity register", result["evidence"])
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline and not worker.frames():
                time.sleep(0.02)
            frames = worker.frames()
            self.assertEqual(len(frames), 1)
            self.assertEqual(frames[0]["type"], "user")
            self.assertEqual(frames[0]["session_id"], worker.session)
            self.assertEqual(frames[0]["message"], {"role": "user", "content": INSTRUCTION})
            # The same durable operation identity replays the receipt, not the send.
            self.assertEqual(operation_result(helper, 3, "session.notify", args, operation_id=identity, order=1), result)
            time.sleep(0.2)
            self.assertEqual(len(worker.frames()), 1)
            stats = helper.until("heartbeat")["children"]
            self.assertEqual(stats["started"], stats["reaped"])
        finally:
            helper.close(); tmux.close()

    def test_every_readiness_gap_is_a_precondition_and_nothing_is_sent(self):
        tmux = TmuxFixture()
        worker = NotifyFixture(tmux)
        helper = AgentProcess(environment=worker.environment())
        try:
            my_start = subprocess.check_output(["ps", "-p", str(os.getpid()), "-o", "lstart="], text=True).strip()
            cases = [
                (lambda: worker.set_lifecycle("working", "tool-complete"), {}, ("lifecycle_working",)),
                (lambda: worker.set_lifecycle("needs-user", "permission"), {}, ("lifecycle_needs_user",)),
                (lambda: worker.set_lifecycle("ended", "session-ended"), {}, ("lifecycle_ended",)),
                (lambda: worker.set_lifecycle("finished", "turn-finished", source="codex"), {}, ("lifecycle_source_mismatch",)),
                (lambda: worker.set_lifecycle("finished", "turn-finished"), {"runtime": "codex"}, ("runtime_without_inbox",)),
                (lambda: None, {"expected_pid_start": "Mon Jan  1 00:00:00 2001"}, ("process_recycled",)),
                (lambda: None, {"expected_pid": str(os.getpid()), "expected_pid_start": my_start}, ("process_not_in_pane",)),
                (lambda: None, {"expected_session": "0123456789abcdef0123"}, ("harness_identity_mismatch",)),
                # tmux resolves an unknown pane target to another pane or to nothing; both fail closed.
                (lambda: None, {"pane": "%999999"}, ("pane_missing", "pane_identity_changed")),
            ]
            number = 1
            for prepare, overrides, expected in cases:
                number += 1
                prepare()
                with self.subTest(expected=expected):
                    with self.assertRaises(agent.LinkError) as refused:
                        operation_result(helper, number, "session.notify", worker.args(helper, tmux, **overrides),
                                         operation_id=str(uuid.uuid4()), order=number)
                    self.assertIn(refused.exception.code, expected)
                    self.assertEqual(refused.exception.stage, "precondition")
            time.sleep(0.1)
            self.assertEqual(worker.frames(), [])
        finally:
            helper.close(); tmux.close()

    def test_local_entry_point_prints_one_json_receipt(self):
        tmux = TmuxFixture()
        worker = NotifyFixture(tmux)
        try:
            request = {"pane": worker.pane, "runtime": "claude", "expected_pid": str(worker.pid), "expected_pid_start": worker.pid_start,
                       "expected_session": worker.session, "instruction": INSTRUCTION, "request_id": "wrq-local1", "mode": "deliver",
                       "tmux_prefix": [tmux.tmux, "-L", tmux.name], "budget_ms": "10000", "confirm_ms": "0"}
            program = AGENT.with_name("holy_host_notify.py").read_text() + "\nraise SystemExit(notify_main())\n"
            completed = subprocess.run(["/usr/bin/python3", "-c", program, json.dumps(request)], text=True, capture_output=True,
                                       env=dict(os.environ, HOLY_NOTIFY_SOCKET_DIRECTORIES=worker.sockets), timeout=30)
            self.assertEqual(completed.returncode, 0, completed.stderr)
            receipt = json.loads(completed.stdout)
            self.assertEqual(receipt["status"], "submitted")
            self.assertEqual(receipt["contract"], "holy-notify/1")
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline and not worker.frames():
                time.sleep(0.02)
            self.assertEqual(worker.frames()[0]["message"]["content"], INSTRUCTION)
            broken = subprocess.run(["/usr/bin/python3", "-c", program, json.dumps(dict(request, mode="typing"))], text=True,
                                    capture_output=True, timeout=30)
            self.assertEqual(broken.returncode, 1)
            self.assertEqual(json.loads(broken.stdout)["reason"], "invalid_notify_request")
        finally:
            tmux.close()

    def test_bypass_flag_and_missing_inbox_and_shell_foreground_stay_pending(self):
        tmux = TmuxFixture()
        bypass = NotifyFixture(tmux, extra_args=("--dangerously-skip-permissions",))
        helper = AgentProcess(environment=bypass.environment())
        try:
            with self.assertRaises(agent.LinkError) as refused:
                operation_result(helper, 2, "session.notify", bypass.args(helper, tmux), operation_id=str(uuid.uuid4()), order=1)
            self.assertEqual(refused.exception.code, "recipient_bypasses_permission_prompts")
            self.assertEqual(bypass.frames(), [])
        finally:
            helper.close(); tmux.close()
        tmux = TmuxFixture()
        quiet = NotifyFixture(tmux, extra_args=("--no-inbox",))
        helper = AgentProcess(environment=quiet.environment())
        try:
            with self.assertRaises(agent.LinkError) as refused:
                operation_result(helper, 2, "session.notify", quiet.args(helper, tmux), operation_id=str(uuid.uuid4()), order=1)
            self.assertEqual(refused.exception.code, "inbox_socket_missing")
            # A shell in the foreground is never a harness, whatever the registers say.
            tmux.run("new-session", "-d", "-s", "shell")
            pane = tmux.run("display-message", "-p", "-t", "=shell:", "#{pane_id}").decode().strip()
            tmux.run("set-option", "-pq", "-t", pane, "@holy_agent_state_v1", "v1|claude|finished|%d|t-1|%s|turn-finished" % (now_ms(), quiet.session))
            shell_pid = int(tmux.run("display-message", "-p", "-t", pane, "#{pane_pid}").decode().strip())
            args = dict(target(helper, tmux, number="9", name="shell"), pane=pane, runtime="claude", expected_pid=str(shell_pid),
                        expected_pid_start=subprocess.check_output(["ps", "-p", str(shell_pid), "-o", "lstart="], text=True).strip(),
                        expected_session=quiet.session, instruction=INSTRUCTION, request_id="wrq-" + uuid.uuid4().hex[:12], mode="deliver")
            with self.assertRaises(agent.LinkError) as refused:
                operation_result(helper, 10, "session.notify", args, operation_id=str(uuid.uuid4()), order=2)
            self.assertEqual(refused.exception.code, "harness_not_in_foreground")
        finally:
            helper.close(); tmux.close()

    def test_recycled_server_and_closed_inbox_never_deliver(self):
        tmux = TmuxFixture()
        worker = NotifyFixture(tmux)
        helper = AgentProcess(environment=worker.environment())
        try:
            args = worker.args(helper, tmux)
            with self.assertRaises(agent.LinkError) as changed:
                operation_result(helper, 2, "session.notify", dict(args, server_epoch="0" * 64), operation_id=str(uuid.uuid4()), order=1)
            self.assertEqual(changed.exception.code, "identity_changed")
            # The socket file exists but no process listens: a refused connection is nothing sent.
            path = os.path.join(worker.sockets, "%d.sock" % worker.pid)
            os.kill(worker.pid, 9)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline and subprocess.run(["ps", "-p", str(worker.pid)], capture_output=True).returncode == 0:
                time.sleep(0.02)
            with self.assertRaises(agent.LinkError) as gone:
                operation_result(helper, 3, "session.notify", args, operation_id=str(uuid.uuid4()), order=2)
            # The fixture process was the pane: tmux retires the session, so the exact target is gone.
            self.assertIn(gone.exception.code, ("process_gone", "pane_dead", "pane_missing", "identity_changed"))
            self.assertTrue(os.path.exists(path))
            self.assertEqual(worker.frames(), [])
        finally:
            helper.close(); tmux.close()

    def test_reconciliation_establishes_submission_only_from_the_committed_prompt_register(self):
        tmux = TmuxFixture()
        worker = NotifyFixture(tmux)
        helper = AgentProcess(environment=worker.environment())
        try:
            sent_at = now_ms()
            args = worker.args(helper, tmux, original_op="session.notify", sent_at_ms=str(sent_at))
            self.assertEqual(operation_result(helper, 2, "mutation.reconcile", args)["status"], "unknown")
            tmux.run("set-option", "-pq", "-t", worker.pane, "@holy_agent_last_used_v1",
                     "v1|claude|working|%d|%d-1|%s|user-prompt" % (sent_at + 5, sent_at + 5, worker.session))
            result = operation_result(helper, 3, "mutation.reconcile", args)
            self.assertEqual((result["status"], result["outcome"], result["reconciled"]), ("applied", "submitted", "register"))
            self.assertEqual(worker.frames(), [])
        finally:
            helper.close(); tmux.close()


class CoordWakeOperationTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="holy-coord-wake-")
        self.bin = os.path.join(self.folder, "bin")
        os.mkdir(self.bin)
        self.board = os.path.join(self.folder, "board")
        os.mkdir(self.board)
        stub = Path(self.bin, "agent-do")
        stub.write_text("#!/bin/sh\n" + 'printf \'{"argv":%s,"cwd":"%s","session":"%s","pid":"%s","start":"%s","json":true}\\n\' '
                        '"$(python3 -c \'import json,sys;print(json.dumps(sys.argv[1:]))\' "$@")" "$(pwd)" "$AGENT_DO_COORD_SESSION" '
                        '"$AGENT_DO_COORD_PID" "$AGENT_DO_COORD_PID_START"\n')
        stub.chmod(0o755)

    def test_every_verb_runs_in_the_pinned_root_as_the_consumer_identity(self):
        helper = AgentProcess(environment=dict(os.environ, PATH=self.bin + ":" + os.environ.get("PATH", ""), HOME=self.folder))
        try:
            base = {"directory": self.board, "consumer": "holy:studio:route-a"}
            cases = [
                (dict(base, verb="list"), ["coord", "drops", "--wake", "--json"]),
                (dict(base, verb="role"), ["coord", "role", "set", "overseer", "--territory", "."]),
                (dict(base, verb="request", drop_id="drp-88440f5131eb", revision="1"),
                 ["coord", "drop", "wake", "drp-88440f5131eb", "--revision", "1", "--json"]),
                (dict(base, verb="request", drop_id="drp-88440f5131eb", after="wrq-2ace20b071f9", evidence="worker idle 10m, no ack"),
                 ["coord", "drop", "wake", "drp-88440f5131eb", "--after", "wrq-2ace20b071f9", "--evidence", "worker idle 10m, no ack", "--json"]),
                (dict(base, verb="waiting", drop_id="drp-88440f5131eb", request_id="wrq-2ace20b071f9", waiting="session busy"),
                 ["coord", "drop", "wake", "drp-88440f5131eb", "--request", "wrq-2ace20b071f9", "--waiting", "session busy", "--json"]),
                (dict(base, verb="dispatching", drop_id="drp-88440f5131eb", request_id="wrq-2ace20b071f9", dispatching="inbox /tmp/x.sock; pid 1 alive"),
                 ["coord", "drop", "wake", "drp-88440f5131eb", "--request", "wrq-2ace20b071f9", "--dispatching", "inbox /tmp/x.sock; pid 1 alive", "--json"]),
                (dict(base, verb="outcome", drop_id="drp-88440f5131eb", request_id="wrq-2ace20b071f9", outcome="submitted", evidence="inbox line written"),
                 ["coord", "drop", "wake", "drp-88440f5131eb", "--request", "wrq-2ace20b071f9", "--outcome", "submitted", "--evidence", "inbox line written", "--json"]),
            ]
            number = 1
            for args, expected in cases:
                number += 1
                with self.subTest(verb=args["verb"]):
                    result = operation_result(helper, number, "coord.wake", args)
                    self.assertEqual(result["exit_code"], "0")
                    payload = json.loads(result["stdout"])
                    self.assertEqual(payload["argv"], expected)
                    self.assertEqual(os.path.realpath(payload["cwd"]), os.path.realpath(self.board))
                    self.assertEqual(payload["session"], "holy:studio:route-a")
                    self.assertEqual(payload["pid"], result["helper_pid"])
                    self.assertTrue(payload["start"])
                    self.assertEqual(result["verb"], args["verb"])
            for broken in (dict(base, verb="list", drop_id="drp-1"), dict(base, verb="request"), dict(base, verb="outcome", drop_id="drp-1", request_id="wrq-1", outcome="typed", evidence="x"),
                           dict(base, verb="dispatching", drop_id="drp-1", request_id="wrq-1", dispatching=" "), dict(base, verb="list", consumer="bad consumer")):
                number += 1
                with self.subTest(broken=broken):
                    with self.assertRaises(agent.LinkError) as refused:
                        operation_result(helper, number, "coord.wake", broken)
                    self.assertEqual(refused.exception.code, "invalid_coord_wake_request")
        finally:
            helper.close()

    @unittest.skipUnless(os.path.exists("/Users/erik/Custom-Coding/agent-do-mn-88d1ac-coord-wake/agent-do"), "coord-wake/1 checkout not present")
    def test_real_coord_wake_list_in_an_isolated_board_speaks_the_contract(self):
        real = "/Users/erik/Custom-Coding/agent-do-mn-88d1ac-coord-wake"
        os.symlink(os.path.join(real, "agent-do"), os.path.join(self.folder, "agent-do"))
        subprocess.run(["git", "init", "-q", self.board], check=True)
        helper = AgentProcess(environment=dict(os.environ, PATH=self.folder + ":" + os.environ.get("PATH", "")))
        try:
            result = operation_result(helper, 2, "coord.wake", {"directory": self.board, "verb": "list", "consumer": "holy:fixture"}, budget=30000)
            self.assertEqual(result["exit_code"], "0", result["stderr"])
            payload = json.loads(result["stdout"])
            self.assertEqual(payload["contract"], "coord-wake/1")
            self.assertEqual(payload["consumer"]["agent_id"], "session-holyfixture")
            self.assertEqual(payload["demands"], [])
        finally:
            helper.close()


if __name__ == "__main__":
    unittest.main()
