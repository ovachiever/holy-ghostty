"""session.notify, session.notifyReceipt and coord.wake: inbox-socket delivery, the host's send record and coord-wake/1 verbs.

Most tests use a stub
`tmux` answers the single pane read the delivery program makes, and a fixture
process stands in for the harness by binding its own inbox socket exactly like
the runtime does. No Holy app, no live session, no real inbox, no real board:
every store lives under a private HOME. The streaming regression alone uses
an owned, isolated tmux socket with no application or provider launch.
"""

import json
import os
import shutil
import socket
import sys
import subprocess
import tempfile
import time
import types
import unittest
import uuid
from pathlib import Path
from unittest import mock

from test_agent import AGENT, AgentProcess, agent
from test_operations import operation_result

INSTRUCTION = "The ledger has entries concerning you; run `agent-do coord interrupts` and `agent-do coord drops --for-me`."
REAL_AGENT_DO = str(
    Path(
        os.environ.get("HOLY_TEST_AGENT_DO")
        or shutil.which("agent-do")
        or "/optional-tool-unavailable/agent-do"
    )
    .resolve()
    .parent
)
HARNESS = r"""
import os, socket, subprocess, sys, time
directory, log = sys.argv[1], sys.argv[2]
if "--shell-child" in sys.argv:
    shell = subprocess.Popen(["/bin/sh", "-c", "read line"], stdin=subprocess.PIPE)
    open(log + ".shell", "w").write(str(shell.pid))
bind = "--no-inbox" not in sys.argv
if bind:
    path = os.path.join(directory, str(os.getpid()) + ".sock")
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(path); os.chmod(path, 0o600); server.listen(4)
open(log + ".ready", "w").write(str(os.getpid()))
if bind:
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
"""
# Answers `display-message -p -t <pane> <format>` from panes.json beside it and
# logs every call. It is not tmux and reaches no tmux server.
STUB_TMUX = r"""#!/usr/bin/python3
import json, os, re, sys
here = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(here, "tmux-calls.log"), "a") as log:
    log.write(json.dumps(sys.argv[1:]) + "\n")
args = sys.argv[1:]
if "capture-pane" in args:
    sys.stdout.write(open(os.path.join(here, "screen.txt")).read())
    sys.exit(0)
if "source-file" in args:
    with open(os.path.join(here, "tmux-source.log"), "a") as log:
        log.write(json.dumps(sys.stdin.read()) + "\n")
    path = os.path.join(here, "respawn-exit")
    sys.exit(int(open(path).read()) if os.path.exists(path) else 0)
if "clear-history" in args:
    sys.exit(0)
if "display-message" not in args:
    sys.exit(1)
rest = args[args.index("display-message") + 1:]
pane, fmt = rest[rest.index("-t") + 1], rest[-1]
panes = json.load(open(os.path.join(here, "panes.json")))
if pane not in panes:
    sys.exit(1)
sys.stdout.write("\x1f".join(str(panes[pane].get(field, "")) for field in re.findall(r"#\{([^}]+)\}", fmt)) + "\n")
"""


def now_ms():
    return int(time.time() * 1000)


def lstart(pid):
    return subprocess.check_output(
        ["ps", "-p", str(pid), "-o", "lstart="], text=True
    ).strip()


def wait_for(predicate, what):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.01)
    raise AssertionError("timed out waiting for " + what)


class Worker:
    """A fixture process that binds `<dir>/<pid>.sock` like the runtime, and the stub pane row that describes it."""

    def __init__(self, extra_args=(), wrapper=False):
        self.folder = tempfile.mkdtemp(prefix="holy-notify-")
        self.home = os.path.join(self.folder, "home")
        self.sockets = os.path.join(self.folder, "socks")
        for path in (self.home, self.sockets):
            os.mkdir(path, 0o700)
        self.log = os.path.join(self.folder, "inbox.log")
        script = os.path.join(self.folder, "harness.py")
        Path(script).write_text(HARNESS)
        self.tmux = os.path.join(self.folder, "tmux")
        Path(self.tmux).write_text(STUB_TMUX)
        os.chmod(self.tmux, 0o755)
        command = ["/usr/bin/python3", script, self.sockets, self.log, *extra_args]
        self.wrapper = wrapper
        if wrapper:
            command = [
                "/bin/sh",
                "-c",
                '"$@"; exit "$?"',
                "holy-notify-wrapper",
                *command,
            ]
        self.process = subprocess.Popen(
            command, stdin=subprocess.DEVNULL, start_new_session=wrapper
        )
        ready = Path(self.log + ".ready")
        wait_for(
            lambda: ready.exists() and ready.read_text().isdigit(),
            "the fixture harness",
        )
        self.pid = int(ready.read_text())
        self.pid_start = lstart(self.pid)
        self.pane = "%5"
        self.session = "fixture-" + uuid.uuid4().hex
        self.row()

    def row(
        self, lifecycle="finished", reason="turn-finished", source="claude", **overrides
    ):
        """Writes the pane the stub tmux reports. Overrides replace whole fields."""
        pane = {
            "pane_id": self.pane,
            "pane_dead": "0",
            "pane_in_mode": "0",
            "cursor_x": "2",
            "cursor_y": "0",
            "pane_pid": str(self.pid),
            "pane_current_command": "python3.9",
            "session_id": "$1",
            "session_name": "worker",
            "@holy_runtime": "claude",
            "@holy_agent_state_v1": "v1|%s|%s|%d|%d-1|%s|%s"
            % (source, lifecycle, now_ms(), now_ms(), self.session, reason),
            "@holy_harness_identity_v1": "v1|claude|idle|%d|%d-identity|%s|identity"
            % (now_ms(), now_ms(), self.session),
        }
        pane.update(overrides)
        Path(self.folder, "panes.json").write_text(json.dumps({self.pane: pane}))

    def request(self, **overrides):
        base = dict(
            pane=self.pane,
            runtime="claude",
            expected_pid=str(self.pid),
            expected_pid_start=self.pid_start,
            expected_session=self.session,
            instruction=INSTRUCTION,
            request_id="wrq-" + uuid.uuid4().hex[:12],
            mode="deliver",
        )
        base.update(overrides)
        return base

    def environment(self):
        return dict(
            os.environ, HOME=self.home, HOLY_NOTIFY_SOCKET_DIRECTORIES=self.sockets
        )

    def execute(self, request, dispatching=lambda: None):
        """The shared program, in process, against this fixture's private HOME and socket directory."""
        with mock.patch.dict(
            os.environ,
            {"HOME": self.home, "HOLY_NOTIFY_SOCKET_DIRECTORIES": self.sockets},
        ):
            return agent.notify_execute(
                dict(request), [self.tmux], {}, time.monotonic() + 30, dispatching
            )

    def store(self):
        with mock.patch.dict(os.environ, {"HOME": self.home}):
            return agent.NotifyStore()

    def record_path(self, request_id):
        return os.path.join(
            self.home, ".holy-host-link", "notify", request_id + ".json"
        )

    def record(self, request_id):
        path = self.record_path(request_id)
        return json.loads(Path(path).read_text()) if os.path.exists(path) else None

    def frames(self):
        if not os.path.exists(self.log):
            return []
        return [
            json.loads(line)
            for line in Path(self.log).read_bytes().split(b"\n")
            if line
        ]

    def settle(self, count):
        """Frames arrive asynchronously; wait for the expected count, then confirm nothing further arrives."""
        wait_for(lambda: len(self.frames()) >= count, "%d inbox frame(s)" % count)
        time.sleep(0.2)
        return self.frames()

    def tmux_calls(self):
        path = os.path.join(self.folder, "tmux-calls.log")
        return (
            [json.loads(line) for line in Path(path).read_text().splitlines()]
            if os.path.exists(path)
            else []
        )

    def close(self):
        # The fixture's own child process; nothing here is a tmux command.
        if self.process.poll() is None:
            if self.wrapper:
                os.killpg(self.process.pid, 9)
            else:
                self.process.kill()
        self.process.wait()
        shutil.rmtree(self.folder, ignore_errors=True)


class NotifyGrammarTests(unittest.TestCase):
    def test_request_grammar_by_mode_and_frame_shape(self):
        request = {
            "pane": "%7",
            "runtime": "claude",
            "expected_pid": "4242",
            "expected_pid_start": "Tue Nov  3 11:05:03 2026",
            "expected_session": "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6",
            "instruction": INSTRUCTION,
            "request_id": "wrq-2ace20b071f9",
            "mode": "deliver",
        }
        self.assertEqual(agent.notify_request(dict(request)), request)
        store = "0123456789abcdef0123456789abcdef"
        self.assertEqual(
            agent.notify_request(dict(request, expected_store=store))["expected_store"],
            store,
        )
        self.assertEqual(
            agent.notify_request(
                {
                    "mode": "receipt",
                    "request_id": "wrq-2ace20b071f9",
                    "expected_store": store,
                }
            )["mode"],
            "receipt",
        )
        self.assertEqual(agent.notify_request({"mode": "store"}), {"mode": "store"})
        broken = [
            dict(request, pane="7"),
            dict(request, mode="typing"),
            dict(request, mode="reconcile"),
            dict(request, expected_pid="0"),
            dict(request, instruction=""),
            dict(request, instruction="x\x1b[2J"),
            dict(request, extra="field"),
            # The dispatch receipt's whole recipient is required: no part may be absent or blank.
            dict(request, expected_session=""),
            dict(request, expected_pid_start=" "),
            {key: value for key, value in request.items() if key != "expected_session"},
            {key: value for key, value in request.items() if key != "pane"},
            # A request id is coord's own grammar and a safe file name: no separators, no traversal.
            dict(request, request_id="wrq 1"),
            dict(request, request_id="../wrq-1"),
            dict(request, request_id="wrq-1/x"),
            dict(request, request_id="wrq-ZZ"),
            dict(request, request_id="request-1"),
            dict(request, expected_store="not-a-store"),
            dict(request, sent_at_ms="1"),
            dict(request, confirm_ms="1000"),
            {"mode": "receipt"},
            {"mode": "receipt", "request_id": "wrq-1", "pane": "%1"},
            {"mode": "store", "request_id": "wrq-1"},
            {"request_id": "wrq-1"},
            "deliver",
            None,
        ]
        for value in broken:
            with self.subTest(broken=value):
                with self.assertRaises(agent.NotifyError) as refused:
                    agent.notify_request(value)
                self.assertEqual(refused.exception.stage, "admission")
        frame = json.loads(agent.notify_frame(request).decode())
        self.assertEqual(frame["type"], "user")
        self.assertEqual(frame["session_id"], request["expected_session"])
        self.assertEqual(frame["message"], {"role": "user", "content": INSTRUCTION})
        self.assertEqual(
            frame["uuid"],
            str(uuid.uuid5(uuid.NAMESPACE_URL, "holy-notify:wrq-2ace20b071f9")),
        )
        self.assertEqual(frame["uuid"], agent.notify_frame_uuid("wrq-2ace20b071f9"))

    def test_identity_join_follows_the_shared_hex_prefix_law(self):
        full = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
        self.assertTrue(agent.notify_shares_identity(full, "fb3764c3330" + "8"))
        self.assertTrue(agent.notify_shares_identity("session-fb3764c33308", full))
        self.assertTrue(agent.notify_shares_identity(full, full.upper()))
        self.assertFalse(
            agent.notify_shares_identity(full, "fb3764c3330")
        )  # eleven hex characters: ambiguous
        self.assertFalse(agent.notify_shares_identity(full, "0123456789abcdef"))
        self.assertFalse(agent.notify_shares_identity("", full))

    def test_a_connection_that_never_opens_wrote_nothing(self):
        folder = tempfile.mkdtemp(prefix="holy-notify-send-")
        try:
            deadline = time.monotonic() + 5
            self.assertEqual(
                agent.notify_send(
                    os.path.join(folder, "absent.sock"), b"x\n", deadline
                ),
                ("not_written", "inbox_connect_refused:FileNotFoundError"),
            )
            unlistened = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            unlistened.bind(os.path.join(folder, "bound.sock"))
            try:
                self.assertEqual(
                    agent.notify_send(
                        os.path.join(folder, "bound.sock"), b"x\n", deadline
                    ),
                    ("not_written", "inbox_connect_refused:ConnectionRefusedError"),
                )
            finally:
                unlistened.close()
            self.assertEqual(
                agent.notify_send(
                    os.path.join(folder, "absent.sock"), b"x\n", time.monotonic() - 1
                ),
                ("not_written", "deadline_before_connect"),
            )
        finally:
            shutil.rmtree(folder, ignore_errors=True)


class DeliveryProgramTests(unittest.TestCase):
    def setUp(self):
        self.worker = Worker()
        self.addCleanup(self.worker.close)

    def test_one_frame_is_written_and_recorded_under_its_own_request(self):
        worker = self.worker
        request = worker.request()
        opened = []
        result = worker.execute(request, dispatching=lambda: opened.append(True))
        self.assertEqual(result["status"], "submitted")
        self.assertEqual(
            (result["contract"], result["record"]), ("holy-notify/2", "written")
        )
        frames = worker.settle(1)
        self.assertEqual(len(frames), 1)
        self.assertEqual(frames[0]["type"], "user")
        self.assertEqual(frames[0]["session_id"], worker.session)
        self.assertEqual(frames[0]["message"], {"role": "user", "content": INSTRUCTION})
        self.assertEqual(opened, [True])
        # The send record is the evidence, and it is this request's: its id, its frame, the socket and process written to.
        record = worker.record(request["request_id"])
        self.assertEqual(record["state"], "written")
        self.assertEqual(record["request_id"], request["request_id"])
        self.assertEqual(record["frame_uuid"], frames[0]["uuid"])
        self.assertEqual(record["frame_uuid"], result["frame_uuid"])
        self.assertEqual(
            (record["pid"], record["pid_start"], record["session"], record["pane"]),
            (str(worker.pid), worker.pid_start, worker.session, worker.pane),
        )
        self.assertEqual(
            record["socket"], os.path.join(worker.sockets, "%d.sock" % worker.pid)
        )
        self.assertEqual(int(record["bytes"]), len(agent.notify_frame(request)))
        self.assertEqual(record["store"], result["store"])
        for part in (
            request["request_id"],
            record["frame_uuid"],
            record["socket"],
            "a socket write, not a runtime receipt",
        ):
            self.assertIn(part, result["evidence"])
        # Nothing in the receipt claims the runtime or the agent read it.
        self.assertFalse({"delivered", "reconciled"} & set(result))
        self.assertEqual(
            os.stat(worker.record_path(request["request_id"])).st_mode & 0o777, 0o600
        )
        self.assertEqual(
            os.stat(os.path.dirname(worker.record_path(request["request_id"]))).st_mode
            & 0o777,
            0o700,
        )

    def test_a_request_id_is_sent_at_most_once(self):
        worker = self.worker
        request = worker.request()
        first = worker.execute(request)
        self.assertEqual(first["status"], "submitted")
        worker.settle(1)
        opened = []
        replay = worker.execute(request, dispatching=lambda: opened.append(True))
        self.assertEqual(
            (replay["status"], replay["replayed"], replay["record"]),
            ("submitted", "send record", "written"),
        )
        self.assertEqual(replay["frame_uuid"], first["frame_uuid"])
        self.assertEqual(opened, [], "a replay never reaches the socket")
        # A different request is a different delivery.
        self.assertEqual(worker.execute(worker.request())["status"], "submitted")
        self.assertEqual(len(worker.settle(2)), 2)

    def test_every_readiness_gap_is_refused_before_the_socket_and_claims_nothing(self):
        worker = self.worker
        bystander = subprocess.Popen(["sleep", "300"])
        self.addCleanup(lambda: (bystander.kill(), bystander.wait()))
        identity = "v1|claude|idle|%d|%d-identity|%s|identity"
        cases = [
            (
                dict(lifecycle="working", reason="tool-complete"),
                {},
                "lifecycle_working",
            ),
            (
                dict(lifecycle="needs-user", reason="permission"),
                {},
                "lifecycle_needs_user",
            ),
            (dict(lifecycle="ended", reason="session-ended"), {}, "lifecycle_ended"),
            (dict(source="codex"), {}, "lifecycle_source_mismatch"),
            ({}, {"runtime": "shoggoth"}, "runtime_without_inbox"),
            ({"@holy_agent_state_v1": ""}, {}, "no_lifecycle_register"),
            # The pinned recipient, part by part: process start, process, harness session, pane.
            (
                {},
                {"expected_pid_start": "Mon Jan  1 00:00:00 2001"},
                "process_recycled",
            ),
            (
                {},
                {
                    "expected_pid": str(bystander.pid),
                    "expected_pid_start": lstart(bystander.pid),
                },
                "process_not_in_pane",
            ),
            ({}, {"expected_pid": "999999"}, "process_gone"),
            (
                {},
                {"expected_session": "0123456789abcdef0123"},
                "harness_identity_mismatch",
            ),
            (
                {
                    "@holy_harness_identity_v1": identity
                    % (now_ms(), now_ms(), "0123456789abcdef0123")
                },
                {},
                "harness_identity_mismatch",
            ),
            # A pane that publishes no identity proves nothing about who is in it.
            ({"@holy_harness_identity_v1": ""}, {}, "harness_identity_unpublished"),
            ({}, {"pane": "%999999"}, "pane_missing"),
            ({"pane_id": "%6"}, {}, "pane_identity_changed"),
            ({"pane_dead": "1"}, {}, "pane_dead"),
            ({"session_id": "$9"}, {"tmux_session_id": "$1"}, "pane_moved"),
            # A shell in the foreground is never a harness, whatever the registers say.
            ({"pane_current_command": "zsh"}, {}, "harness_not_in_foreground"),
        ]
        for row, overrides, expected in cases:
            with self.subTest(expected=expected):
                worker.row(**row)
                request = worker.request(**overrides)
                opened = []
                result = worker.execute(
                    request, dispatching=lambda: opened.append(True)
                )
                self.assertEqual(
                    (result["status"], result["reason"]), ("not_sent", expected)
                )
                self.assertEqual(opened, [])
                self.assertIsNone(
                    worker.record(request["request_id"]),
                    "a refusal claims no send record",
                )
        time.sleep(0.2)
        self.assertEqual(worker.frames(), [])

    def test_a_receipt_reads_the_send_record_and_nothing_else(self):
        worker = self.worker
        delivered = worker.request()
        self.assertEqual(worker.execute(delivered)["status"], "submitted")
        worker.settle(1)
        calls = len(worker.tmux_calls())
        # The worker is gone and its pane with it. What was written is still on record.
        worker.process.kill()
        worker.process.wait()
        os.remove(os.path.join(worker.folder, "panes.json"))
        receipt = worker.execute(
            {"mode": "receipt", "request_id": delivered["request_id"]}
        )
        self.assertEqual(
            (receipt["status"], receipt["record"]), ("submitted", "written")
        )
        self.assertIn(delivered["request_id"], receipt["evidence"])
        self.assertEqual(
            receipt["frame_uuid"], agent.notify_frame_uuid(delivered["request_id"])
        )
        self.assertEqual(
            len(worker.tmux_calls()), calls, "a receipt never reads a pane"
        )

    def test_unrelated_terminal_activity_is_never_a_wake_receipt(self):
        worker = self.worker
        # No wake was ever sent for this request. A human then typed in the pane: the committed
        # prompt register is brand new and the lifecycle moved. None of it concerns this request.
        stamp = now_ms() + 500
        worker.row(
            lifecycle="working",
            reason="user-prompt",
            **{
                "@holy_agent_last_used_v1": "v1|claude|working|%d|unrelated-human-input|%s|user-prompt"
                % (stamp, worker.session)
            },
        )
        never_sent = "wrq-" + uuid.uuid4().hex[:12]
        receipt = worker.execute({"mode": "receipt", "request_id": never_sent})
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertIn("absence proves nothing", receipt["evidence"])
        self.assertEqual(
            worker.tmux_calls(), [], "the receipt has no pane input at all"
        )
        self.assertEqual(worker.frames(), [])
        self.assertIsNone(worker.record(never_sent))
        # The register is not even among the fields the program can read.
        self.assertNotIn("@holy_agent_last_used_v1", agent.NOTIFY_PANE_FIELDS)

    def test_absence_is_sealed_only_by_the_store_that_existed_before_dispatch(self):
        worker = self.worker
        store = worker.execute({"mode": "store"})
        self.assertEqual(store["status"], "ready")
        self.assertRegex(store["store"], r"^[0-9a-f]{32}$")
        self.assertEqual(
            worker.execute({"mode": "store"})["store"],
            store["store"],
            "one identity per store",
        )

        # The store pinned before dispatch holds no record: nothing was written. The request is sealed.
        sealed = worker.request()
        receipt = worker.execute(
            {
                "mode": "receipt",
                "request_id": sealed["request_id"],
                "expected_store": store["store"],
            }
        )
        self.assertEqual(
            (receipt["status"], receipt["reason"], receipt["record"]),
            ("not_sent", "request_sealed_unsent", "void"),
        )
        self.assertEqual(worker.record(sealed["request_id"])["state"], "void")
        # The seal is enforced, not inferred: a delivery that arrives late for that request cannot send.
        opened = []
        late = worker.execute(sealed, dispatching=lambda: opened.append(True))
        self.assertEqual(
            (late["status"], late["reason"], late["replayed"]),
            ("not_sent", "request_sealed_unsent", "send record"),
        )
        self.assertEqual(opened, [])
        again = worker.execute({"mode": "receipt", "request_id": sealed["request_id"]})
        self.assertEqual((again["status"], again["record"]), ("not_sent", "void"))

        # No store was pinned: absence proves nothing, nothing is sealed, and the delivery can still happen.
        open_request = worker.request()
        receipt = worker.execute(
            {"mode": "receipt", "request_id": open_request["request_id"]}
        )
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertIn("no store was pinned before dispatch", receipt["evidence"])
        self.assertIsNone(worker.record(open_request["request_id"]))
        self.assertEqual(worker.execute(open_request)["status"], "submitted")

        # Another store's identity vouches for nothing here.
        stranger = "f" * 32
        other = "wrq-" + uuid.uuid4().hex[:12]
        receipt = worker.execute(
            {"mode": "receipt", "request_id": other, "expected_store": stranger}
        )
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertIn(
            "is not the store %s pinned before dispatch" % stranger, receipt["evidence"]
        )
        self.assertIsNone(worker.record(other))

        # The store is deleted after a send and recreated: it has a new identity and cannot say
        # what happened before it existed. The old identity seals nothing.
        vanished = worker.request()
        self.assertEqual(worker.execute(vanished)["status"], "submitted")
        shutil.rmtree(os.path.dirname(worker.record_path(vanished["request_id"])))
        receipt = worker.execute(
            {
                "mode": "receipt",
                "request_id": vanished["request_id"],
                "expected_store": store["store"],
            }
        )
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertNotEqual(receipt["store"], store["store"])
        self.assertIsNone(worker.record(vanished["request_id"]))
        self.assertEqual(len(worker.settle(2)), 2)

    def test_a_delivery_that_claimed_and_never_completed_is_unknown_and_is_not_repeated(
        self,
    ):
        worker = self.worker
        store = worker.store()
        for state, expected in (
            ("sending", "recorded no completion"),
            ("interrupted", "the write was interrupted"),
        ):
            with self.subTest(state=state):
                # A delivery process claimed the request and died before it recorded how the write ended.
                request = worker.request()
                self.assertTrue(
                    store.claim(
                        request["request_id"],
                        {
                            "state": state,
                            "request_id": request["request_id"],
                            "claimed_at_ms": str(now_ms()),
                            "detail": "inbox_send_interrupted:timeout",
                        },
                    )
                )
                receipt = worker.execute(
                    {
                        "mode": "receipt",
                        "request_id": request["request_id"],
                        "expected_store": store.identity,
                    }
                )
                self.assertEqual(
                    (receipt["status"], receipt["record"]), ("unknown", state)
                )
                self.assertIn(expected, receipt["evidence"])
                # Never a failure, never a second send: the frame may have been written.
                opened = []
                again = worker.execute(request, dispatching=lambda: opened.append(True))
                self.assertEqual(
                    (again["status"], again["replayed"]), ("unknown", "send record")
                )
                self.assertEqual(opened, [])
                self.assertEqual(worker.record(request["request_id"])["state"], state)
        # A record that is present and unreadable settles nothing either.
        broken = worker.request()
        Path(worker.record_path(broken["request_id"])).write_text("{not json")
        self.assertEqual(
            worker.execute(
                {
                    "mode": "receipt",
                    "request_id": broken["request_id"],
                    "expected_store": store.identity,
                }
            )["status"],
            "unknown",
        )
        self.assertEqual(worker.execute(broken)["status"], "unknown")
        time.sleep(0.2)
        self.assertEqual(worker.frames(), [])

    def test_the_claim_is_exclusive(self):
        store = self.worker.store()
        request_id = "wrq-" + uuid.uuid4().hex[:12]
        self.assertTrue(
            store.claim(request_id, {"state": "sending", "request_id": request_id})
        )
        self.assertFalse(
            store.claim(request_id, {"state": "void", "request_id": request_id})
        )
        self.assertEqual(store.read(request_id)["state"], "sending")
        self.assertTrue(
            store.complete(request_id, {"state": "written", "request_id": request_id})
        )
        self.assertEqual(store.read(request_id)["state"], "written")
        self.assertIsNone(store.read("wrq-" + uuid.uuid4().hex[:12]))
        leftovers = [
            name for name in os.listdir(store.directory) if name.endswith(".tmp")
        ]
        self.assertEqual(leftovers, [])

    def test_an_unsafe_record_directory_sends_nothing(self):
        worker = self.worker
        root = os.path.join(worker.home, ".holy-host-link")
        os.mkdir(root, 0o755)
        request = worker.request()
        result = worker.execute(request)
        self.assertEqual(
            (result["status"], result["reason"]),
            ("not_sent", "unsafe_send_record_directory"),
        )
        self.assertEqual(
            worker.execute({"mode": "receipt", "request_id": request["request_id"]})[
                "status"
            ],
            "unknown",
        )
        time.sleep(0.2)
        self.assertEqual(worker.frames(), [])

    def test_local_entry_point_prints_one_json_receipt(self):
        worker = self.worker
        program = (
            AGENT.with_name("holy_host_notify.py").read_text()
            + "\nraise SystemExit(notify_main())\n"
        )

        def run(request):
            return subprocess.run(
                ["/usr/bin/python3", "-c", program, json.dumps(request)],
                text=True,
                capture_output=True,
                env=worker.environment(),
                timeout=30,
            )

        request = worker.request(tmux_prefix=[worker.tmux], budget_ms="10000")
        completed = run(request)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        receipt = json.loads(completed.stdout)
        self.assertEqual(
            (receipt["status"], receipt["contract"], receipt["record"]),
            ("submitted", "holy-notify/2", "written"),
        )
        self.assertEqual(worker.settle(1)[0]["message"]["content"], INSTRUCTION)
        store = json.loads(run({"mode": "store", "budget_ms": "10000"}).stdout)
        self.assertEqual((store["status"], store["store"]), ("ready", receipt["store"]))
        looked_up = json.loads(
            run(
                {
                    "mode": "receipt",
                    "request_id": request["request_id"],
                    "budget_ms": "10000",
                }
            ).stdout
        )
        self.assertEqual(
            (looked_up["status"], looked_up["frame_uuid"]),
            ("submitted", receipt["frame_uuid"]),
        )
        # Exit 1 with `error` is the program refusing a request before anything ran.
        for broken in (
            dict(request, mode="typing"),
            {key: value for key, value in request.items() if key != "budget_ms"},
        ):
            with self.subTest(broken=broken.get("mode")):
                refused = run(broken)
                self.assertEqual(refused.returncode, 1)
                self.assertEqual(
                    json.loads(refused.stdout),
                    {
                        "status": "error",
                        "reason": "invalid_notify_request",
                        "contract": "holy-notify/2",
                    },
                )
        self.assertEqual(len(worker.settle(1)), 1)


class DeliveryRefusalFixtureTests(unittest.TestCase):
    def test_bypass_flag_and_missing_inbox_stay_pending(self):
        bypass = Worker(extra_args=("--dangerously-skip-permissions",))
        self.addCleanup(bypass.close)
        result = bypass.execute(bypass.request())
        self.assertEqual(
            (result["status"], result["reason"]),
            ("not_sent", "recipient_bypasses_permission_prompts"),
        )
        time.sleep(0.2)
        self.assertEqual(bypass.frames(), [])
        quiet = Worker(extra_args=("--no-inbox",))
        self.addCleanup(quiet.close)
        result = quiet.execute(quiet.request())
        self.assertEqual(
            (result["status"], result["reason"]), ("not_sent", "inbox_socket_missing")
        )


class SessionNotifyOperationTests(unittest.TestCase):
    """The helper's glue around the shared program. The pane row comes from the stub; no tmux server exists."""

    def setUp(self):
        self.worker = Worker()
        self.addCleanup(self.worker.close)

    def target(self):
        # Coordinates of a tmux session that does not exist: syntactically a target, reachable by nothing.
        return {
            "socket": "holy-absent-" + uuid.uuid4().hex[:8],
            "server_epoch": "0" * 64,
            "session_id": "$1",
            "created": "1700000000",
            "uid": str(os.getuid()),
        }

    def operation(self, args, op="session.notify"):
        """One Operation built in process around the stub pane read, without the helper's census."""
        worker = self.worker
        operation = agent.Operation.__new__(agent.Operation)
        operation.request = {"op": op, "args": args, "request_id": "1"}
        operation.deadline = time.monotonic() + 30
        operation.dispatched = False
        operation.mutations = []
        operation.collector = types.SimpleNamespace(
            tmux=worker.tmux,
            environment={},
            children=types.SimpleNamespace(
                require_mutation=lambda scope: operation.mutations.append(scope)
            ),
        )
        operation.target_row = lambda: {"session_id": "$1"}
        return operation

    def run_notify(self, operation, reconcile=False):
        with mock.patch.dict(
            os.environ,
            {
                "HOME": self.worker.home,
                "HOLY_NOTIFY_SOCKET_DIRECTORIES": self.worker.sockets,
            },
        ):
            return operation.session_notify(reconcile=reconcile)

    def test_delivery_maps_the_programs_three_statuses(self):
        worker = self.worker
        args = dict(self.target(), **worker.request())
        agent.Operation.validate(
            {
                "op": "session.notify",
                "args": args,
                "budget_ms": 5000,
                "operation_id": str(uuid.uuid4()),
                "operation_order": "1",
            }
        )
        operation = self.operation(args)
        result = self.run_notify(operation)
        self.assertEqual(
            (result["status"], result["outcome"], result["record"]),
            ("applied", "submitted", "written"),
        )
        self.assertTrue(
            all(isinstance(value, str) for value in result.values()),
            "the wire carries strings",
        )
        self.assertEqual(
            (operation.mutations, operation.dispatched), ([args["socket"]], True)
        )
        self.assertEqual(len(worker.settle(1)), 1)
        # The same request again: the send record answers and the socket stays untouched.
        replay = self.operation(args)
        self.assertEqual(self.run_notify(replay)["replayed"], "send record")
        self.assertEqual((replay.mutations, replay.dispatched), ([], False))
        # A refused precondition is a precondition, never an unknown outcome.
        worker.row(lifecycle="working", reason="tool-complete")
        busy = self.operation(dict(self.target(), **worker.request()))
        with self.assertRaises(agent.LinkError) as refused:
            self.run_notify(busy)
        self.assertEqual(
            (refused.exception.code, refused.exception.stage),
            ("lifecycle_working", "precondition"),
        )
        self.assertEqual(busy.mutations, [])
        # A claim with no completion is unknown, never a precondition.
        worker.row()
        claimed = worker.request()
        worker.store().claim(
            claimed["request_id"],
            {"state": "sending", "request_id": claimed["request_id"]},
        )
        with self.assertRaises(agent.LinkError) as unknown:
            self.run_notify(self.operation(dict(self.target(), **claimed)))
        self.assertEqual(
            (unknown.exception.code, unknown.exception.stage),
            ("outcome_unknown", "operation"),
        )
        self.assertEqual(len(worker.settle(1)), 1)

    def test_the_mutation_delivers_only_and_names_the_whole_recipient(self):
        worker = self.worker
        base = dict(self.target(), **worker.request())
        identity = {
            "budget_ms": 5000,
            "operation_id": str(uuid.uuid4()),
            "operation_order": "1",
        }
        for broken in (
            dict(base, mode="receipt"),
            dict(base, mode="store"),
            dict(base, sent_at_ms="1"),
            dict(base, confirm_ms="750"),
            {key: value for key, value in base.items() if key != "expected_session"},
            {key: value for key, value in base.items() if key != "pane"},
            dict(base, expected_session=""),
        ):
            with self.subTest(
                broken=sorted(set(broken) ^ set(base))
                or broken.get("mode")
                or "blank session"
            ):
                with self.assertRaises(agent.LinkError) as refused:
                    agent.Operation.validate(
                        dict(identity, op="session.notify", args=broken)
                    )
                self.assertEqual(refused.exception.stage, "admission")
        agent.Operation.validate(
            dict(
                identity, op="session.notify", args=dict(base, expected_store="0" * 32)
            )
        )

    def test_reconciliation_answers_from_the_send_record_through_the_real_helper_with_no_session_left(
        self,
    ):
        worker = self.worker
        delivered = worker.request()
        self.assertEqual(worker.execute(delivered)["status"], "submitted")
        worker.settle(1)
        store = worker.store().identity
        # The worker and its terminal are gone. No tmux server exists for these coordinates.
        worker.process.kill()
        worker.process.wait()
        os.remove(os.path.join(worker.folder, "panes.json"))
        pane_reads = len(worker.tmux_calls())
        helper = AgentProcess(environment=worker.environment())
        try:

            def reconcile(number, request):
                return operation_result(
                    helper,
                    number,
                    "mutation.reconcile",
                    dict(self.target(), original_op="session.notify", **request),
                )

            written = reconcile(2, delivered)
            self.assertEqual(
                (written["status"], written["outcome"], written["record"]),
                ("applied", "submitted", "written"),
            )
            self.assertIn(delivered["request_id"], written["evidence"])
            # Never sent, and the store pinned before dispatch says so: not applied, and sealed.
            unsent = worker.request(expected_store=store)
            sealed = reconcile(3, unsent)
            self.assertEqual(
                (sealed["status"], sealed["outcome"], sealed["reason"]),
                ("not_applied", "not_sent", "request_sealed_unsent"),
            )
            self.assertEqual(worker.record(unsent["request_id"])["state"], "void")
            # Never sent, and no store was pinned: unknown. Nothing here decides for it.
            unpinned = worker.request()
            self.assertEqual(reconcile(4, unpinned)["status"], "unknown")
            self.assertIsNone(worker.record(unpinned["request_id"]))
            # A claim with no completion: unknown.
            hanging = worker.request(expected_store=store)
            worker.store().claim(
                hanging["request_id"],
                {"state": "sending", "request_id": hanging["request_id"]},
            )
            self.assertEqual(reconcile(5, hanging)["status"], "unknown")
        finally:
            helper.close()
        time.sleep(0.2)
        self.assertEqual(len(worker.frames()), 1)
        self.assertEqual(
            len(worker.tmux_calls()), pane_reads, "reconciliation never reads a pane"
        )

    def test_the_receipt_operation_reads_and_seals_through_the_real_helper(self):
        worker = self.worker
        helper = AgentProcess(environment=worker.environment())
        try:
            store = operation_result(
                helper, 2, "session.notifyReceipt", {"mode": "store"}
            )
            self.assertEqual(store["status"], "ready")
            self.assertEqual(store["store"], worker.store().identity)
            unsent = "wrq-" + uuid.uuid4().hex[:12]
            unknown = operation_result(
                helper,
                3,
                "session.notifyReceipt",
                {"mode": "receipt", "request_id": unsent},
            )
            self.assertEqual(
                (unknown["status"], unknown["record"]), ("unknown", "absent")
            )
            sealed = operation_result(
                helper,
                4,
                "session.notifyReceipt",
                {
                    "mode": "receipt",
                    "request_id": unsent,
                    "expected_store": store["store"],
                },
            )
            self.assertEqual((sealed["status"], sealed["record"]), ("not_sent", "void"))
            delivered = worker.request()
            self.assertEqual(worker.execute(delivered)["status"], "submitted")
            written = operation_result(
                helper,
                5,
                "session.notifyReceipt",
                {"mode": "receipt", "request_id": delivered["request_id"]},
            )
            self.assertEqual(
                (written["status"], written["frame_uuid"]),
                ("submitted", agent.notify_frame_uuid(delivered["request_id"])),
            )
            number = 5
            for broken in (
                {"mode": "deliver"},
                {"mode": "receipt"},
                {"mode": "receipt", "request_id": "../x"},
                {"mode": "store", "pane": "%1"},
                {"mode": "receipt", "request_id": unsent, "socket": "holy"},
                {},
            ):
                number += 1
                with self.subTest(broken=broken):
                    with self.assertRaises(agent.LinkError) as refused:
                        operation_result(
                            helper, number, "session.notifyReceipt", broken
                        )
                    self.assertEqual(refused.exception.stage, "admission")
        finally:
            helper.close()
        self.assertEqual(len(worker.settle(1)), 1)


def opencode_screen(
    *inputs,
    meta="Build · GPT-6 Astra Pro OpenAI · xhigh",
    footer="~/repo:main      3.9K (2%)  ctrl+p commands",
    above=("     Build · GPT-6 Astra Pro · 2.9s", ""),
    sidebar="",
    bar=2,
    below=(),
):
    """OpenCode 2.5.1's composer as `capture-pane` returns it (captured live 2026-12-15), and the cursor of an empty one."""
    pad, width = " " * bar, 80

    def row(text):
        return (pad + "┃" + (("  " + text) if text else "")).ljust(
            bar + width
        ) + sidebar

    rows = [
        *above,
        row(""),
        *(row(text) for text in (inputs or ("",))),
        row(""),
        row(meta),
        pad + "╹" + "▀" * (width - 1) + sidebar,
        pad + footer,
        *below,
    ]
    return "\n".join(rows) + "\n", bar + 3, len(above) + 1


class NotifyReloadTests(unittest.TestCase):
    RUNTIMES = ("antigravity", "codex", "opencode")

    def setUp(self):
        self.worker = Worker(
            extra_args=("--no-inbox", "--dangerously-skip-permissions")
        )
        self.addCleanup(self.worker.close)

    def screen(self, runtime, draft="", footer="", cursor="2"):
        worker = self.worker
        if runtime == "opencode":
            text, x, y = opencode_screen(
                *draft.split("\n"),
                **({"footer": footer + "  ctrl+p commands"} if footer else {}),
            )
            worker.row(
                source=runtime,
                cursor_x=cursor if cursor != "2" else str(x),
                cursor_y=str(y),
            )
            Path(worker.folder, "screen.txt").write_text(text)
            return
        worker.row(
            source=runtime,
            cursor_x=cursor,
            **({"cursor_y": "1"} if runtime == "antigravity" else {}),
        )
        text = (
            ("─" * 20 + "\n> " + draft + "\n" + "─" * 20 + "\n" + footer)
            if runtime == "antigravity"
            else (
                "Done.\n\n› "
                + draft
                + "\n\n"
                + (footer or "? for shortcuts  95% context left")
            )
        )
        Path(worker.folder, "screen.txt").write_text(text)

    def request(self, runtime, **extra):
        return self.worker.request(
            runtime=runtime,
            working_directory=self.worker.folder,
            bootstrap_command="exec fixture-runtime 'resume prompt'",
            **extra,
        )

    def test_failed_reload_requires_capacity_or_explicit_continue_and_empty_composer(self):
        for runtime in self.RUNTIMES:
            for reason, allow in [("turn-failed-capacity", None), ("turn-failed", "1")]:
                for draft in ["", "my unsent draft"]:
                    with self.subTest(runtime=runtime, reason=reason, draft=draft):
                        self.screen(runtime, draft=draft)
                        pane = json.loads(Path(self.worker.folder, "panes.json").read_text())[self.worker.pane]
                        self.worker.row(source=runtime, lifecycle="failed", reason=reason,
                                        cursor_x=pane["cursor_x"], cursor_y=pane["cursor_y"])
                        if runtime == "codex":
                            path = Path(self.worker.folder, "screen.txt")
                            path.write_text(path.read_text().replace("Done.", "Selected model is at capacity")
                                            .replace("› \n", "› Ask Codex to do anything\n"))
                        request = self.request(runtime, **({"allow_failed_reload": allow} if allow else {}))
                        result = self.worker.execute(request)
                        if draft:
                            self.assertEqual(result["reason"], "unsent_draft_or_not_idle")
                        else:
                            self.assertEqual(result["status"], "submitted", result)

    def test_failed_reload_flag_is_typed_and_does_not_admit_working(self):
        for value in ["", "true", "2", 1, True]:
            with self.assertRaises(agent.NotifyError):
                agent.notify_request(self.request("codex", allow_failed_reload=value))
        self.screen("codex")
        self.worker.row(source="codex", lifecycle="working")
        self.assertEqual(self.worker.execute(self.request("codex", allow_failed_reload="1"))["reason"], "lifecycle_working")

    def test_reload_and_exclusive_replay_and_receipt_for_every_runtime(self):
        worker = self.worker
        for runtime in self.RUNTIMES:
            with self.subTest(runtime=runtime):
                self.screen(runtime)
                request = self.request(runtime)
                dispatched = []
                result = worker.execute(request, lambda: dispatched.append(True))
                self.assertEqual(result["status"], "submitted")
                self.assertIn(
                    "conversation reload respawned pane %5", result["evidence"]
                )
                self.assertEqual(dispatched, [True])
                record = worker.record(request["request_id"])
                self.assertEqual(
                    (
                        record["delivery"],
                        record["runtime"],
                        record["state"],
                        record["detail"],
                    ),
                    ("reload", runtime, "written", "pane_respawned"),
                )
                self.assertNotIn("socket", record)
                self.assertIn(["source-file", "-"], worker.tmux_calls())
                sources = Path(worker.folder, "tmux-source.log").read_text().splitlines()
                expected = " ".join(agent.notify_tmux_source_word(word) for word in [
                    "respawn-pane", "-k", "-t", "%5", "-c", worker.folder, request["bootstrap_command"],
                ]) + "\n"
                self.assertIn(expected, [json.loads(line) for line in sources])
                calls = len(worker.tmux_calls())
                self.assertEqual(worker.execute(request)["replayed"], "send record")
                self.assertEqual(
                    worker.execute(
                        dict(mode="receipt", request_id=request["request_id"])
                    )["status"],
                    "submitted",
                )
                self.assertEqual(len(worker.tmux_calls()), calls)

    def test_refusals_do_not_claim_or_dispatch_and_can_retry(self):
        worker = self.worker
        cases = [
            ("pane_in_scroll_mode", {"pane_in_mode": "1"}, {}, None),
            ("lifecycle_working", {"lifecycle": "working"}, {}, None),
            ("lifecycle_failed", {"lifecycle": "failed"}, {}, None),
            (
                "harness_identity_mismatch",
                {},
                {"expected_session": "other-session"},
                None,
            ),
            ("process_recycled", {}, {"expected_pid_start": "old start"}, None),
            (
                "working_directory_missing",
                {},
                {"working_directory": "/nonexistent/holy-test-directory"},
                None,
            ),
            ("unsent_draft_or_not_idle", {}, {}, "my unsent draft"),
            ("unsent_draft_or_not_idle", {}, {}, "\nmultiline draft"),
        ]
        for runtime in self.RUNTIMES:
            for reason, row, overrides, draft in cases:
                with self.subTest(runtime=runtime, reason=reason, draft=draft):
                    self.screen(runtime, draft=draft or "")
                    cursor = json.loads(Path(worker.folder, "panes.json").read_text())[
                        worker.pane
                    ]
                    worker.row(
                        **dict(
                            {
                                "source": runtime,
                                "cursor_x": cursor["cursor_x"],
                                "cursor_y": cursor["cursor_y"],
                            },
                            **row,
                        )
                    )
                    request = dict(self.request(runtime), **overrides)
                    result = worker.execute(
                        request, lambda: self.fail("refusal dispatched")
                    )
                    self.assertEqual(
                        (result["status"], result["reason"]), ("not_sent", reason)
                    )
                    self.assertIsNone(worker.record(request["request_id"]))
            for footer in {
                "antigravity": ("esc to cancel", "2 tasks", "/tasks"),
                "codex": ("esc to interrupt",),
                "opencode": (
                    "■■■⬝⬝⬝⬝⬝ esc interrupt",
                    "■■■⬝⬝⬝⬝⬝ esc again to interrupt",
                    "esc to interrupt",
                    "esc to cancel",
                ),
            }[runtime]:
                self.screen(runtime, footer=footer)
                self.assertEqual(
                    worker.execute(self.request(runtime))["reason"],
                    "unsent_draft_or_not_idle",
                )
        self.assertFalse(any("source-file" in call for call in worker.tmux_calls()))

    def test_codex_01571_two_line_footer_is_idle_and_delivers(self):
        status = "  GPT-6-Astra high · ~/Custom-Coding/holy-ghostty · Claim and build mn-f4b3a7"
        for hint in (
            "  ? for shortcuts",
            "  ? for shortcuts  95% context left",
            "  95% context left",
            "  ← for agents · ? for shortcuts   ⚠ 2 warnings · f2 to view",
            "  ? for shortcuts   ⚠ 1 warning · f2 to view",
            "  ← for agents · ? for shortcuts  95% context left",
        ):
            with self.subTest(hint=hint):
                self.screen(
                    "codex",
                    draft="Ask Codex to do anything",
                    footer=status + "\n" + hint,
                )
                self.assertEqual(
                    self.worker.execute(self.request("codex"))["status"], "submitted"
                )

    def test_codex_two_line_footer_does_not_admit_multiline_drafts(self):
        footer = "  GPT-6-Astra high · ~/Custom-Coding/holy-ghostty · Claim and build mn-f4b3a7\n  ← for agents · ? for shortcuts   ⚠ 2 warnings · f2 to view"
        for draft in (
            "Ask Codex to do anything\nunsent continuation",
            "\nunsent continuation",
            "Ask Codex to do anything\n  my draft · still unsent",
        ):
            with self.subTest(draft=draft):
                self.screen("codex", draft=draft, footer=footer)
                request = self.request("codex")
                result = self.worker.execute(
                    request, lambda: self.fail("draft dispatched")
                )
                self.assertEqual(
                    (result["status"], result["reason"]),
                    ("not_sent", "unsent_draft_or_not_idle"),
                )
                self.assertIsNone(self.worker.record(request["request_id"]))
        # A blank separator alone does not admit an arbitrary two-line footer.
        for invalid in (
            "  unsent continuation\n  ? for shortcuts",
            footer + "\nextra draft text",
            "  › my draft · still unsent\n  ? for shortcuts",
            "  > my draft · still unsent\n  ? for shortcuts",
        ):
            with self.subTest(footer=invalid):
                self.screen("codex", draft="Ask Codex to do anything", footer=invalid)
                self.assertEqual(
                    self.worker.execute(self.request("codex"))["reason"],
                    "unsent_draft_or_not_idle",
                )
        self.assertFalse(
            any("source-file" in call for call in self.worker.tmux_calls())
        )

    def test_placeholder_cursor_and_multiline_draft_guards(self):
        for runtime, hint in (
            ("antigravity", "Try something (shift+tab to cycle)"),
            ("codex", "Explain this codebase"),
            ("opencode", 'Ask anything… "Fix a TODO in the codebase"'),
        ):
            self.screen(runtime, draft=hint)
            self.assertEqual(
                self.worker.execute(self.request(runtime))["status"], "submitted"
            )
            self.screen(runtime, draft=hint, cursor="15")
            self.assertEqual(
                self.worker.execute(self.request(runtime))["reason"],
                "unsent_draft_or_not_idle",
            )
            self.screen(runtime, draft=hint + "\nunsent continuation")
            self.assertEqual(
                self.worker.execute(self.request(runtime))["reason"],
                "unsent_draft_or_not_idle",
            )
        self.screen("antigravity")
        self.worker.row(source="gemini", cursor_y="1")
        self.assertEqual(
            self.worker.execute(self.request("antigravity"))["status"], "submitted"
        )

    def test_antigravity_passive_status_trays_and_cursor_focus_physics(
        self,
    ):
        bar = "─" * 40
        footer = (
            "? for shortcuts                                  Gemini 4 Carbon · medium"
        )
        idle = agent.notify_reload_prompt_idle
        above = ["transcript line %d" % i for i in range(36)]
        # Any passive/completed status bullet(s) in the tray pass when the composer is empty/placeholder and holds cursor_y.
        for tray_rows in (
            (
                "  ● Swarm($30M production scrub & first-principles remediation)  Done · 139 posts · alt+s board · alt+x dismiss",
            ),
            ("  ● Workflow(release-audit)  Done · 6 steps · alt+x dismiss",),
            (
                "  ✓ MCP workspace bridge ready",
                "  ● [19:20:00] test suite exited 0 · completed",
            ),
        ):
            full = "\n".join((*above, bar, ">", bar, *tray_rows, bar, footer))
            composer_y = len(above) + 1
            self.assertTrue(idle("antigravity", full, 2, composer_y), tray_rows)
            # Moving cursor_y outside the composer (scrollback, border, tray/board overlay, footer) fails closed.
            for unfocused_y in (
                0,
                len(above),
                len(above) + 2,
                len(above) + 3,
                len(above) + 5,
            ):
                self.assertFalse(idle("antigravity", full, 2, unfocused_y), unfocused_y)
        placeholder_screen = "\n".join(
            (
                bar,
                "> Try something (shift+tab to cycle)",
                bar,
                "  ● Workflow(sync)  Done",
                bar,
                footer,
            )
        )
        self.assertTrue(idle("antigravity", placeholder_screen, 2, 1))
        for refused in (
            "\n".join(
                (bar, "> it still looks idle", bar, "  ● Swarm(x)  Done", bar, footer)
            ),
            "\n".join(
                (
                    bar,
                    ">",
                    bar,
                    "  ● Swarm(build)  Working · 12 posts · alt+s board",
                    bar,
                    footer,
                )
            ),
            "\n".join(
                (
                    bar,
                    ">",
                    bar,
                    "  ● [19:23:03] set -e TMP_GLASS=... running",
                    bar,
                    footer,
                )
            ),
            "\n".join(
                (bar, ">", bar, "  Allow once   Always allow   Reject", bar, footer)
            ),
            "\n".join(
                (
                    bar,
                    ">",
                    bar,
                    "  ● Agent(self: Contracts Builder) · Gemini 4 Carbon  Editing files · 27m",
                    bar,
                    "esc to cancel                                Gemini 4 Carbon · medium · 3 subagent(s)",
                )
            ),
            "\n".join(
                (
                    bar,
                    ">",
                    bar,
                    "  ● Workflow(x)  Done",
                    bar,
                    "? for shortcuts · 1 subagent(s)",
                )
            ),
        ):
            self.assertFalse(idle("antigravity", refused, 2, 1), refused)

    def test_opencode_reload_pins_the_exact_session(self):
        worker, session = self.worker, "ses_d8613e73effe43hu5aPKhDjRe5"
        self.screen("opencode")
        pane = json.loads(Path(worker.folder, "panes.json").read_text())[worker.pane]
        identity = {
            "@holy_harness_identity_v1": "v1|opencode|idle|%d|1-identity|%s|identity"
            % (now_ms(), session)
        }
        worker.row(
            **dict(
                {
                    "source": "opencode",
                    "cursor_x": pane["cursor_x"],
                    "cursor_y": pane["cursor_y"],
                },
                **identity,
            )
        )
        # A `ses_` id carries no shared hex key: a sibling id, a prefix and a coord label are all strangers.
        for other in (
            "ses_d8613e73effe43hu5aPKhDjRe6",
            "ses_d8613e73effe",
            "opencode-d8613e73effe",
            "session-d8613e73effe",
        ):
            result = worker.execute(
                dict(self.request("opencode"), expected_session=other)
            )
            self.assertEqual(
                (result["status"], result["reason"]),
                ("not_sent", "harness_identity_mismatch"),
                other,
            )
        self.assertEqual(
            worker.execute(dict(self.request("opencode"), expected_session=session))[
                "status"
            ],
            "submitted",
        )

    def test_opencode_idle_screens(self):
        idle = agent.notify_reload_prompt_idle
        placeholder = 'Ask anything… "Fix a TODO in the codebase"'
        home = dict(
            bar=18,
            footer="~/repo:main      shift+tab agents  ctrl+p commands",
            above=("",) * 30,
        )
        sidebar = "    Claude, GPT, Gemini etc"
        for name, (screen, x, y) in {
            "session": opencode_screen(),
            "home": opencode_screen(
                placeholder, below=("",) * 25 + (" " * 100 + "2.5.1",), **home
            ),
            "ascii placeholder": opencode_screen(
                'Ask anything... "Fix a TODO in the co', **home
            ),
            "plan agent with auto approval": opencode_screen(
                meta="Plan auto · Big Pickle OpenCode"
            ),
            "sidebar": opencode_screen(sidebar=sidebar),
        }.items():
            with self.subTest(accepted=name):
                self.assertTrue(idle("opencode", screen, x, y))
                # The same picture without the cursor in the composer is a dialog drawn over it.
                for cursor in (
                    (None, None),
                    (x, None),
                    (x + 24, y),
                    (x, y - 8),
                    (x, y + 1),
                    (110, 29),
                ):
                    self.assertFalse(idle("opencode", screen, *cursor), cursor)

    def test_opencode_refuses_everything_but_an_empty_focused_composer(self):
        idle = agent.notify_reload_prompt_idle
        screen, x, y = opencode_screen()
        for name, refused in {
            "draft": opencode_screen("my draft")[0],
            "draft beside a sidebar": opencode_screen(
                "my draft", sidebar="    Claude, GPT, Gemini etc"
            )[0],
            "draft that starts like the placeholder": opencode_screen(
                "Ask anything about the build"
            )[0],
            "multiline draft": opencode_screen("", "second line")[0],
            "blank newline draft": opencode_screen("", "")[0],
            "slash menu": opencode_screen("/")[0],
            "shell mode": opencode_screen(
                meta="Shell", footer="~/repo:main      esc exit shell mode"
            )[0],
            "model still loading": opencode_screen(meta="")[0],
            "active turn": opencode_screen(
                footer="⬝⬝■■■■■■ esc interrupt    3.9K (2%)  ctrl+p commands"
            )[0],
            "no idle footer": opencode_screen(footer="~/repo:main  3.9K (2%)")[0],
            "overlay below the footer": opencode_screen(below=("  Switch session",))[0],
            "no bottom border": screen.replace("╹", " "),
            "no composer": "     hello\n\n  ~/repo:main      3.9K (2%)  ctrl+p commands\n",
            "permission prompt": "\n".join(
                (
                    "  ┃  △ Permission required",
                    "  ┃",
                    "  ┃  $ date",
                    "  ┃",
                    "  ┃",
                    "  ┃   Allow once   Always allow   Reject      ⇆ select  enter confirm",
                    "  ┃",
                )
            ),
            "empty": "",
        }.items():
            with self.subTest(refused=name):
                self.assertFalse(idle("opencode", refused, x, y))

    def test_respawn_failure_and_timeout_remain_unknown_and_never_resend(self):
        worker = self.worker
        for runtime in self.RUNTIMES:
            self.screen(runtime)
            Path(worker.folder, "respawn-exit").write_text("1")
            request = self.request(runtime)
            self.assertEqual(worker.execute(request)["status"], "unknown")
            self.assertEqual(
                worker.record(request["request_id"])["state"], "interrupted"
            )
            self.assertEqual(
                worker.execute(dict(mode="receipt", request_id=request["request_id"]))[
                    "status"
                ],
                "unknown",
            )
            calls = len(worker.tmux_calls())
            self.assertEqual(worker.execute(request)["status"], "unknown")
            self.assertEqual(len(worker.tmux_calls()), calls)
            original = agent.notify_probe

            def timeout(argv, *args, **kwargs):
                if "source-file" in argv:
                    raise agent.NotifyError("verification_timed_out")
                return original(argv, *args, **kwargs)

            with mock.patch.object(agent, "notify_probe", side_effect=timeout):
                request = self.request(runtime)
                self.assertEqual(worker.execute(request)["status"], "unknown")
                self.assertEqual(
                    worker.record(request["request_id"])["state"], "interrupted"
                )

    def test_host_link_reload_uses_same_journal_and_reconciles_without_pane(self):
        worker = self.worker
        for runtime in self.RUNTIMES:
            self.screen(runtime)
            pane = json.loads(Path(worker.folder, "panes.json").read_text())[worker.pane]
            worker.row(source=runtime, lifecycle="failed", reason="turn-failed",
                       cursor_x=pane["cursor_x"], cursor_y=pane["cursor_y"])
            request = self.request(runtime, allow_failed_reload="1")
            operation = agent.Operation.__new__(agent.Operation)
            operation.request = {
                "op": "session.notify",
                "args": dict(request, socket="holy-fixture"),
            }
            operation.deadline = time.monotonic() + 30
            operation.dispatched = False
            mutations = []
            operation.collector = types.SimpleNamespace(
                tmux=worker.tmux,
                environment={},
                children=types.SimpleNamespace(
                    require_mutation=lambda scope: mutations.append(scope)
                ),
            )
            operation.target_row = lambda: {"session_id": "$1"}
            with mock.patch.dict(os.environ, {"HOME": worker.home}):
                result = operation.session_notify()
                self.assertEqual(
                    (result["status"], result["outcome"]), ("applied", "submitted")
                )
                self.assertEqual(mutations, ["holy-fixture"])
                self.assertTrue(operation.dispatched)
                calls = len(worker.tmux_calls())
                operation.target_row = lambda: self.fail(
                    "reconciliation consulted pane"
                )
                self.assertEqual(
                    operation.session_notify(reconcile=True)["outcome"], "submitted"
                )
                self.assertEqual(len(worker.tmux_calls()), calls)

    def test_host_source_reload_uses_stdin_and_preserves_failure_receipts(self):
        request = self.request("antigravity")
        source = 'respawn-pane -k -t "%5" "' + "x" * 20000 + '"\n'
        for status, expected in ((0, "written"), (1, "interrupted")):
            with mock.patch.object(agent, "notify_probe", return_value=subprocess.CompletedProcess([], status, "", "")) as probe:
                result = agent.notify_reload(request, ["/fixture/tmux", "-N", "-L", "private"], {}, time.monotonic() + 5, source)
                self.assertEqual(result[0], expected)
                self.assertEqual(probe.call_args_list[0].args[0], ["/fixture/tmux", "-N", "-L", "private", "source-file", "-"])
                self.assertEqual(probe.call_args_list[0].kwargs["input_data"], source)
                self.assertEqual(len(probe.call_args_list), 2 if status == 0 else 1)

    def test_host_native_command_admission_is_antigravity_only_and_bounded(self):
        request = self.request("antigravity")
        request.pop("bootstrap_command")
        args = dict(request, antigravity_command="agy --conversation " + request["expected_session"],
                    socket="holy-fixture", server_epoch="0" * 64, session_id="$1", created="1700000000", uid=str(os.getuid()))
        operation = dict(op="session.notify", args=args, budget_ms=5000,
                         operation_id=str(uuid.uuid4()), operation_order="1")
        agent.Operation.validate(operation)
        for override in (dict(runtime="codex"), dict(antigravity_command=""), dict(antigravity_command=" "),
                         dict(antigravity_command="x" * 32769), dict(antigravity_command="a\0b")):
            with self.assertRaises(agent.LinkError):
                agent.Operation.validate(dict(operation, args=dict(args, **override)))

    def test_reload_request_requires_bounded_bootstrap_and_absolute_directory(self):
        for runtime in self.RUNTIMES:
            request = self.request(runtime)
            agent.notify_request(dict(request, bootstrap_command="é" * 65536))
            for invalid in (
                {k: v for k, v in request.items() if k != "working_directory"},
                {k: v for k, v in request.items() if k != "bootstrap_command"},
                dict(request, working_directory="relative"),
                dict(request, bootstrap_command=""),
                dict(request, bootstrap_command="x" * 131073),
                dict(request, bootstrap_command="é" * 65537),
                dict(request, bootstrap_command="x\0y"),
            ):
                with self.assertRaises(agent.NotifyError):
                    agent.notify_request(invalid)
            args = dict(
                request,
                socket="holy-fixture",
                server_epoch="0" * 64,
                session_id="$1",
                created="1700000000",
                uid=str(os.getuid()),
            )
            agent.Operation.validate(
                dict(
                    op="session.notify",
                    args=args,
                    budget_ms=5000,
                    operation_id=str(uuid.uuid4()),
                    operation_order="1",
                )
            )


class CoordWakeOperationTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="holy-coord-wake-")
        self.addCleanup(lambda: shutil.rmtree(self.folder, ignore_errors=True))
        self.bin = os.path.join(self.folder, "bin")
        os.mkdir(self.bin)
        self.board = os.path.join(self.folder, "board")
        os.mkdir(self.board)
        self.home = os.path.join(self.folder, "home")
        os.mkdir(self.home)
        stub = Path(self.bin, "agent-do")
        stub.write_text(
            "#!/bin/sh\nexec /usr/bin/python3 -c '"
            + (
                "import json, os, sys; "
                'print(json.dumps({"argv": sys.argv[1:], "cwd": os.getcwd(), "json": True, "env": dict(os.environ)}))'
            )
            + '\' "$@"\n'
        )
        stub.chmod(0o755)

    def environment(self, **extra):
        clean = {
            key: value
            for key, value in os.environ.items()
            if not key.startswith(
                (
                    "MANNA_",
                    "AGENT_DO_",
                    "CLAUDE",
                    "CODEX_",
                    "OPENCODE_",
                    "ANTIGRAVITY_",
                    "AGY_",
                    "DROID_",
                    "FACTORY_",
                    "CURSOR_",
                    "AMP_",
                    "TMUX",
                )
            )
        }
        return dict(
            clean, PATH=self.bin + ":" + clean.get("PATH", ""), HOME=self.home, **extra
        )

    def test_every_verb_runs_in_the_pinned_root_as_the_consumer_identity(self):
        helper = AgentProcess(environment=self.environment())
        try:
            base = {"directory": self.board, "consumer": "holy1a2b3c4d"}
            cases = [
                (dict(base, verb="list"), ["coord", "drops", "--wake", "--json"]),
                (
                    dict(base, verb="role"),
                    ["coord", "role", "set", "overseer", "--territory", "."],
                ),
                (
                    dict(
                        base, verb="request", drop_id="drp-88440f5131eb", revision="1"
                    ),
                    [
                        "coord",
                        "drop",
                        "wake",
                        "drp-88440f5131eb",
                        "--revision",
                        "1",
                        "--json",
                    ],
                ),
                (
                    dict(
                        base,
                        verb="request",
                        drop_id="drp-88440f5131eb",
                        after="wrq-2ace20b071f9",
                        evidence="worker idle 10m, no ack",
                    ),
                    [
                        "coord",
                        "drop",
                        "wake",
                        "drp-88440f5131eb",
                        "--after",
                        "wrq-2ace20b071f9",
                        "--evidence",
                        "worker idle 10m, no ack",
                        "--json",
                    ],
                ),
                (
                    dict(
                        base,
                        verb="waiting",
                        drop_id="drp-88440f5131eb",
                        request_id="wrq-2ace20b071f9",
                        waiting="session busy",
                    ),
                    [
                        "coord",
                        "drop",
                        "wake",
                        "drp-88440f5131eb",
                        "--request",
                        "wrq-2ace20b071f9",
                        "--waiting",
                        "session busy",
                        "--json",
                    ],
                ),
                (
                    dict(
                        base,
                        verb="dispatching",
                        drop_id="drp-88440f5131eb",
                        request_id="wrq-2ace20b071f9",
                        dispatching="inbox /tmp/x.sock; pid 1 alive",
                    ),
                    [
                        "coord",
                        "drop",
                        "wake",
                        "drp-88440f5131eb",
                        "--request",
                        "wrq-2ace20b071f9",
                        "--dispatching",
                        "inbox /tmp/x.sock; pid 1 alive",
                        "--json",
                    ],
                ),
                (
                    dict(
                        base,
                        verb="outcome",
                        drop_id="drp-88440f5131eb",
                        request_id="wrq-2ace20b071f9",
                        outcome="submitted",
                        evidence="inbox line written",
                    ),
                    [
                        "coord",
                        "drop",
                        "wake",
                        "drp-88440f5131eb",
                        "--request",
                        "wrq-2ace20b071f9",
                        "--outcome",
                        "submitted",
                        "--evidence",
                        "inbox line written",
                        "--json",
                    ],
                ),
            ]
            number = 1
            for args, expected in cases:
                number += 1
                with self.subTest(verb=args["verb"]):
                    result = operation_result(helper, number, "coord.wake", args)
                    self.assertEqual(result["exit_code"], "0")
                    payload = json.loads(result["stdout"])
                    self.assertEqual(payload["argv"], expected)
                    self.assertEqual(
                        os.path.realpath(payload["cwd"]), os.path.realpath(self.board)
                    )
                    self.assertEqual(
                        payload["env"]["AGENT_DO_COORD_SESSION"], "holy1a2b3c4d"
                    )
                    self.assertEqual(
                        payload["env"]["AGENT_DO_COORD_PID"], result["helper_pid"]
                    )
                    self.assertTrue(payload["env"]["AGENT_DO_COORD_PID_START"])
                    self.assertEqual(result["verb"], args["verb"])
            for broken in (
                dict(base, verb="list", drop_id="drp-1"),
                dict(base, verb="request"),
                dict(
                    base,
                    verb="outcome",
                    drop_id="drp-1",
                    request_id="wrq-1",
                    outcome="typed",
                    evidence="x",
                ),
                dict(
                    base,
                    verb="dispatching",
                    drop_id="drp-1",
                    request_id="wrq-1",
                    dispatching=" ",
                ),
                dict(base, verb="list", consumer="bad consumer"),
            ):
                number += 1
                with self.subTest(broken=broken):
                    with self.assertRaises(agent.LinkError) as refused:
                        operation_result(helper, number, "coord.wake", broken)
                    self.assertEqual(
                        refused.exception.code, "invalid_coord_wake_request"
                    )
        finally:
            helper.close()

    def test_the_consumer_never_inherits_the_harness_identity_of_whatever_started_the_helper(
        self,
    ):
        # The helper's own environment belongs to some agent session: its pane, its session ids,
        # its manna pins, its coord identity. None of it may reach the consumer's coord call.
        leaked = {
            "TMUX_PANE": "%185",
            "TMUX": "/tmp/tmux-501/default,1,0",
            "CLAUDE_SESSION_ID": "leaked-session",
            "CLAUDE_CODE_SESSION_ID": "leaked-session",
            "CLAUDE_THREAD_ID": "leaked-thread",
            "CLAUDE_AGENT_ID": "leaked-agent",
            "DROID_SESSION_ID": "leaked-droid",
            "FACTORY_SESSION_ID": "leaked-factory",
            "CURSOR_SESSION_ID": "leaked-cursor",
            "AMP_THREAD_ID": "leaked-amp",
            "AMP_CURRENT_THREAD_ID": "leaked-current-amp",
            "CLAUDECODE": "1",
            "CODEX_THREAD_ID": "leaked-codex",
            "OPENCODE_SESSION_ID": "leaked-opencode",
            "OPENCODE": "1",
            "OPENCODE_CLIENT": "leaked",
            "ANTIGRAVITY_CONVERSATION_ID": "leaked-antigravity",
            "AGY_SESSION_ID": "leaked-agy",
            "MANNA_SESSION_ID": "claude-leaked",
            "MANNA_SESSION_TOKEN": "secret",
            "MANNA_OPERATOR": "1",
            "AGENT_DO_COORD_SESSION": "leaked-session",
            "AGENT_DO_COORD_PID": "1",
            "AGENT_DO_COORD_PID_START": "never",
            "AGENT_DO_COORD_RUNTIME": "claude",
            "AGENT_DO_COORD_MODEL": "leaked-model",
            "AGENT_DO_COORD_WAKE_RUNTIMES": "leaked",
        }
        self.assertEqual(set(leaked), set(agent.Operation.COORD_CONSUMER_STRIP))
        helper = AgentProcess(environment=self.environment(**leaked))
        try:
            result = operation_result(
                helper,
                2,
                "coord.wake",
                {"directory": self.board, "verb": "list", "consumer": "holy1a2b3c4d"},
            )
            seen = json.loads(result["stdout"])["env"]
            self.assertEqual(seen["AGENT_DO_COORD_SESSION"], "holy1a2b3c4d")
            self.assertEqual(seen["AGENT_DO_COORD_PID"], result["helper_pid"])
            self.assertNotEqual(seen["AGENT_DO_COORD_PID_START"], "never")
            self.assertEqual(seen["AGENT_DO_COORD_RUNTIME"], "other")
            self.assertEqual(
                seen["AGENT_DO_COORD_WAKE_RUNTIMES"],
                "claude,antigravity,codex,opencode",
            )
            for name in set(leaked) - {
                "AGENT_DO_COORD_SESSION",
                "AGENT_DO_COORD_PID",
                "AGENT_DO_COORD_PID_START",
                "AGENT_DO_COORD_RUNTIME",
                "AGENT_DO_COORD_WAKE_RUNTIMES",
            }:
                self.assertNotIn(name, seen, name)
        finally:
            helper.close()


@unittest.skipUnless(
    os.path.exists(os.path.join(REAL_AGENT_DO, "agent-do")),
    "coord-wake/1 checkout not present",
)
class RealCoordWakeTests(unittest.TestCase):
    """The real agent-do coord CLI (882291a) on a private board, reached through the real helper."""

    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="holy-coord-real-")
        self.addCleanup(lambda: shutil.rmtree(self.folder, ignore_errors=True))
        self.board = os.path.join(self.folder, "board")
        self.home = os.path.join(self.folder, "home")
        self.bin = os.path.join(self.folder, "bin")
        for path in (self.board, self.home, self.bin):
            os.mkdir(path)
        os.symlink(
            os.path.join(REAL_AGENT_DO, "agent-do"), os.path.join(self.bin, "agent-do")
        )
        subprocess.run(["git", "init", "-q", self.board], check=True)

    def helper(self, **leaked):
        clean = {
            key: value
            for key, value in os.environ.items()
            if not key.startswith(
                (
                    "MANNA_",
                    "AGENT_DO_",
                    "CLAUDE",
                    "CODEX_",
                    "OPENCODE_",
                    "ANTIGRAVITY_",
                    "AGY_",
                    "DROID_",
                    "FACTORY_",
                    "CURSOR_",
                    "AMP_",
                    "TMUX",
                )
            )
        }
        return AgentProcess(
            environment=dict(
                clean,
                PATH=self.bin + ":" + clean.get("PATH", ""),
                HOME=self.home,
                AGENT_DO_HOME=os.path.join(self.home, "agent-do"),
                AGENT_DO_TELEMETRY_SUPPRESS="1",
                AGENT_DO_HOOK_AI="off",
                **leaked,
            )
        )

    def listed(self, helper, number, consumer):
        result = operation_result(
            helper,
            number,
            "coord.wake",
            {"directory": self.board, "verb": "list", "consumer": consumer},
            budget=30000,
        )
        self.assertEqual(result["exit_code"], "0", result["stderr"])
        return json.loads(result["stdout"])

    def test_two_installs_are_two_consumers_and_the_host_name_scheme_was_one(self):
        helper = self.helper()
        try:
            studio = self.listed(helper, 2, "holy1a2b3c4d")
            macbook = self.listed(helper, 3, "holy9z8y7x6w")
            self.assertEqual(studio["contract"], "coord-wake/1")
            self.assertEqual(studio["consumer"]["agent_id"], "session-holy1a2b3c4d")
            self.assertEqual(macbook["consumer"]["agent_id"], "session-holy9z8y7x6w")
            self.assertEqual(studio["demands"], [])
            # What the first build pinned: one name per host. Coord keeps twelve characters, and
            # these two differ only after them. This is the collision, read from the real CLI.
            legacy = [
                self.listed(helper, number, name)["consumer"]["agent_id"]
                for number, name in (
                    (4, "holy:alpha-mac-studio.local"),
                    (5, "holy:alpha-macbook-pro-1.local"),
                )
            ]
            self.assertEqual(legacy, ["session-holyalphamac", "session-holyalphamac"])
        finally:
            helper.close()

    def test_the_consumer_record_is_clean_when_the_helper_was_started_from_an_agents_shell(
        self,
    ):
        helper = self.helper(
            TMUX_PANE="%185",
            CLAUDE_SESSION_ID=str(uuid.uuid4()),
            CLAUDECODE="1",
            MANNA_SESSION_ID="claude-leaked",
            ANTIGRAVITY_CONVERSATION_ID=str(uuid.uuid4()),
            AGY_SESSION_ID="leaked-agy",
            AGENT_DO_COORD_SESSION="leaked-session",
            AGENT_DO_COORD_RUNTIME="claude",
        )
        try:
            self.assertEqual(
                self.listed(helper, 2, "holy1a2b3c4d")["consumer"]["agent_id"],
                "session-holy1a2b3c4d",
            )
        finally:
            helper.close()
        agents = json.loads(
            Path(self.board, ".git", "agent-do", "coord", "agents.json").read_text()
        )
        agents = agents.get("agents", agents)
        self.assertEqual(
            list(agents),
            ["session-holy1a2b3c4d"],
            "the leaked session registered nothing",
        )
        record = agents["session-holy1a2b3c4d"]
        self.assertEqual(record["identity_raw"], "holy1a2b3c4d")
        self.assertEqual(record["runtime"], "other")
        self.assertIsNone(
            record.get("pane"),
            "no pane: a consumer must never tombstone or stand in for a pane's worker",
        )
        self.assertIsNone(
            record.get("manna"),
            "no claim proof: a consumer must never resolve as an item's recipient",
        )


class WrapperProcessSnapshotTests(unittest.TestCase):
    def check(self, snapshot, returncode=0):
        deadline = time.monotonic() + 5
        with mock.patch.object(
            agent,
            "notify_probe",
            return_value=types.SimpleNamespace(returncode=returncode, stdout=snapshot),
        ) as probe:
            result = agent.notify_harness_foreground_under_wrapper(30, 10, deadline)
        probe.assert_called_once_with(
            ["ps", "-ax", "-o", "pid=,ppid=,state=,comm="], deadline
        )
        return result

    def test_only_a_complete_active_chain_is_admitted(self):
        chain = "10 1 S /bin/sh\n20 10 S /bin/sh\n30 20 S harness\n"
        self.assertTrue(self.check(chain))
        for snapshot in (
            "",
            chain.replace("30 20 S harness\n", ""),
            chain.replace("20 10 S /bin/sh\n", ""),
            chain.replace("20 10", "20 99"),
            chain.replace("20 10", "20 30"),
            chain + "unparseable\n",
            chain + "30 20 S harness\n",
        ):
            with self.subTest(snapshot=snapshot):
                self.assertFalse(self.check(snapshot))
        self.assertFalse(self.check(chain, returncode=1))
        for pid, parent in ((10, 1), (20, 10), (30, 20)):
            for state in ("T", "T+", "Z", "Z+"):
                with self.subTest(pid=pid, state=state):
                    self.assertFalse(
                        self.check(
                            chain.replace(
                                "%d %d S" % (pid, parent),
                                "%d %d %s" % (pid, parent, state),
                            )
                        )
                    )

    def test_live_shell_descendants_are_refused_at_any_depth(self):
        chain = "10 1 S /bin/sh\n30 10 S harness\n40 30 S worker\n"
        for shell in agent.NOTIFY_SHELLS:
            for command in (
                shell,
                "-" + shell.upper(),
                "/bin/" + shell,
                "/bin/-" + shell,
            ):
                for state in ("S", "R", "T"):
                    with self.subTest(command=command, state=state):
                        self.assertFalse(
                            self.check(chain + "50 40 %s %s\n" % (state, command))
                        )
        self.assertTrue(self.check(chain + "50 40 Z /bin/sh\n60 1 S /bin/bash\n"))
        self.assertTrue(self.check(chain + "50 40 S /opt/a path/worker\n"))

    def test_the_shell_itself_is_never_admitted(self):
        with mock.patch.object(agent, "notify_probe") as probe:
            self.assertFalse(
                agent.notify_harness_foreground_under_wrapper(
                    10, 10, time.monotonic() + 5
                )
            )
        probe.assert_not_called()


class WrapperDeliveryTests(unittest.TestCase):
    def setUp(self):
        self.worker = Worker(wrapper=True)
        self.addCleanup(self.worker.close)
        self.assertNotEqual(self.worker.pid, self.worker.process.pid)
        self.assertTrue(
            agent.notify_process_in_pane(
                self.worker.pid, self.worker.process.pid, time.monotonic() + 5
            )
        )

    def request(self, runtime="claude", shell="sh", **row):
        worker = self.worker
        extra, (opencode, x, y) = {}, opencode_screen()
        if runtime == "opencode":
            row = dict({"cursor_x": str(x), "cursor_y": str(y)}, **row)
        elif runtime == "antigravity":
            row = dict({"cursor_y": "1"}, **row)
        worker.row(
            source=runtime,
            pane_pid=str(worker.process.pid),
            pane_current_command=shell,
            **row,
        )
        if runtime in agent.NOTIFY_RELOAD_RUNTIMES:
            screen = {
                "antigravity": "────────────────────\n> \n────────────────────\n",
                "codex": "Done.\n\n› \n",
                "opencode": opencode,
            }[runtime]
            Path(worker.folder, "screen.txt").write_text(screen)
            extra = dict(
                working_directory=worker.folder,
                bootstrap_command="exec fixture-runtime 'resume prompt'",
            )
        return worker.request(runtime=runtime, **extra)

    def assert_refused(self, request, reason="harness_not_in_foreground"):
        worker = self.worker
        result = worker.execute(request, lambda: self.fail("refusal dispatched"))
        self.assertEqual((result["status"], result["reason"]), ("not_sent", reason))
        self.assertIsNone(worker.record(request["request_id"]))
        self.assertEqual(worker.frames(), [])
        self.assertFalse(any("source-file" in call for call in worker.tmux_calls()))

    def test_active_wrapper_delivers_to_the_owned_inbox(self):
        for count, shell in enumerate(("sh", "bash"), 1):
            with self.subTest(shell=shell):
                request = self.request(shell=shell)
                self.assertEqual(self.worker.execute(request)["status"], "submitted")
                self.assertEqual(len(self.worker.settle(count)), count)
                self.assertEqual(
                    self.worker.record(request["request_id"])["state"], "written"
                )

    def test_active_wrapper_reloads_every_idle_runtime(self):
        for runtime in agent.NOTIFY_RELOAD_RUNTIMES:
            for shell in ("sh", "bash"):
                with self.subTest(runtime=runtime, shell=shell):
                    request = self.request(runtime, shell)
                    self.assertEqual(
                        self.worker.execute(request)["status"], "submitted"
                    )
                    record = self.worker.record(request["request_id"])
                    self.assertEqual(
                        (record["delivery"], record["state"], record["detail"]),
                        ("reload", "written", "pane_respawned"),
                    )
                    self.assertIn(["source-file", "-"], self.worker.tmux_calls())
                    sources = Path(self.worker.folder, "tmux-source.log").read_text().splitlines()
                    expected = " ".join(agent.notify_tmux_source_word(word) for word in [
                        "respawn-pane", "-k", "-t", "%5", "-c", self.worker.folder, request["bootstrap_command"],
                    ]) + "\n"
                    self.assertIn(expected, [json.loads(line) for line in sources])

    def test_stopped_harness_and_wrapper_are_refused_before_dispatch(self):
        import signal

        for pid in (self.worker.pid, self.worker.process.pid):
            with self.subTest(stopped_pid=pid):
                os.kill(pid, signal.SIGSTOP)
                try:
                    wait_for(
                        lambda: agent.notify_ps(
                            pid, "state", time.monotonic() + 5
                        ).startswith("T"),
                        "stopped fixture",
                    )
                    for runtime in ("claude", *agent.NOTIFY_RELOAD_RUNTIMES):
                        for shell in ("sh", "bash"):
                            self.assert_refused(self.request(runtime, shell))
                finally:
                    os.kill(pid, signal.SIGCONT)

    def test_live_shell_beneath_harness_is_refused_before_dispatch(self):
        worker = Worker(wrapper=True, extra_args=("--shell-child",))
        self.addCleanup(worker.close)
        self.worker = worker
        shell_pid = int(Path(worker.log + ".shell").read_text())
        self.assertTrue(
            agent.notify_process_in_pane(shell_pid, worker.pid, time.monotonic() + 5)
        )
        self.assertEqual(
            os.path.basename(agent.notify_ps(shell_pid, "comm", time.monotonic() + 5)),
            "sh",
        )
        for runtime in ("claude", *agent.NOTIFY_RELOAD_RUNTIMES):
            for shell in ("sh", "bash"):
                self.assert_refused(self.request(runtime, shell))

    def test_wrapper_admission_keeps_remaining_readiness_gates(self):
        for runtime in ("claude", *agent.NOTIFY_RELOAD_RUNTIMES):
            self.assert_refused(self.request(runtime, shell=""))
            self.assert_refused(
                self.request(runtime, lifecycle="working"), "lifecycle_working"
            )
            self.assert_refused(
                self.request(runtime, **{"@holy_harness_identity_v1": ""}),
                "harness_identity_unpublished",
            )
        for runtime in agent.NOTIFY_RELOAD_RUNTIMES:
            request = self.request(runtime)
            Path(self.worker.folder, "screen.txt").write_text("draft in progress")
            self.assert_refused(request, "unsent_draft_or_not_idle")
        os.rename(self.worker.sockets, self.worker.sockets + "-unavailable")
        self.assert_refused(self.request(), "inbox_socket_missing")


class CodexPreviousNotifyTests(unittest.TestCase):
    def test_generated_adapter_publishes_before_failing_notifier_and_forwards_exact_payload(
        self,
    ):
        import textwrap

        source = (
            Path(__file__).resolve().parents[2]
            / "Sources/HolyGhostty/AgentState/HolyAgentStateBridge.swift"
        )
        template = source.read_text().split(
            "static func codexNotifyAdapter(helperURL: URL) -> String {", 1
        )[1]
        template = textwrap.dedent(
            template.split('return #"""\n', 1)[1].split('\n        """#', 1)[0]
        )
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            helper, previous, log, adapter = [
                home / name for name in ("helper", "previous", "order", "adapter.py")
            ]
            helper.write_text('#!/bin/sh\nprintf "holy\\n" >> ' + str(log) + "\n")
            helper.chmod(0o700)
            previous.write_text(
                'import sys\nfrom pathlib import Path\np=Path(sys.argv[1])\nassert p.read_text()=="holy\\n"\np.write_text(p.read_text()+sys.argv[-1])\nraise SystemExit(9)\n'
            )
            adapter.write_text(
                template.replace(r"\#(helperLiteral)", json.dumps(str(helper))).replace(
                    r"\#(codexNotifyAdapterOwnershipMarker)", "# fixture generation 20"
                )
            )
            payload = json.dumps(
                {
                    "type": "agent-turn-complete",
                    "thread-id": "root",
                    "turn-id": "turn1",
                    "message": "exact payload",
                }
            )
            result = subprocess.run(
                [
                    sys.executable,
                    str(adapter),
                    "--previous-notify",
                    json.dumps([sys.executable, str(previous), str(log)]),
                    payload,
                ],
                capture_output=True,
                timeout=10,
            )
            self.assertEqual(
                (result.returncode, result.stdout, result.stderr), (0, b"", b"")
            )
            self.assertEqual(log.read_text(), "holy\n" + payload)
            result = subprocess.run(
                [
                    sys.executable,
                    str(adapter),
                    "--previous-notify",
                    json.dumps([str(home / "missing")]),
                    payload,
                ],
                capture_output=True,
                timeout=10,
            )
            self.assertEqual(
                (result.returncode, result.stdout, result.stderr), (0, b"", b"")
            )


if __name__ == "__main__":
    unittest.main()


class NotifySourceStreamingTests(unittest.TestCase):
    def test_encoder_matches_creation_for_every_control_byte_and_unicode(self):
        values = [chr(c) for c in range(128)] + ["café λ 🐚", "\n    indented\n\tblock", ""]
        for value in values:
            self.assertEqual(agent.notify_tmux_source_word(value), agent.tmux_source_word(value))
            self.assertEqual(agent.restore_tmux_source_word(value), agent.tmux_source_word(value))
            self.assertNotIn("\n", agent.notify_tmux_source_word(value))

    def test_standalone_large_reload_executes_on_owned_socket(self):
        from test_restore import OwnedRecoveryFixture
        module = types.ModuleType("standalone_notify")
        exec(compile(AGENT.with_name("holy_host_notify.py").read_text(), "holy_host_notify.py", "exec"), module.__dict__)
        fixture = OwnedRecoveryFixture()
        try:
            marker = fixture.home / "large-notify.txt"
            payload = "literal ' \" $HOME ~ \\ café λ\n    indentation\tkept"
            program = "#" + "padding" * 8000 + "\nif True:\n    from pathlib import Path\n    Path(%r).write_text(%r)\n" % (str(marker), payload)
            bootstrap = "python3 -c " + agent.hook_quote(program) + " && exec /bin/sleep 300"
            self.assertGreater(len(bootstrap.encode()), 32768)
            pane = fixture.identity.split("|")[-1]
            request = {"pane": pane, "working_directory": str(fixture.home), "bootstrap_command": bootstrap}
            calls = []
            original = module.notify_probe
            def probe(argv, *args, **kwargs):
                result = original(argv, *args, **kwargs)
                calls.append((argv, kwargs, result))
                return result
            with mock.patch.object(module, "notify_probe", side_effect=probe):
                self.assertEqual(module.notify_reload(request, [fixture.tmux, "-L", fixture.socket],
                    fixture.env, time.monotonic() + 10), ("written", "pane_respawned"))
            argv, kwargs, result = calls[0]
            self.assertEqual(argv[-2:], ["source-file", "-"])
            self.assertEqual(result.returncode, 0)
            self.assertNotIn("command too long", str(result.stderr))
            self.assertEqual(kwargs["input_data"].count("\n"), 1)
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(.01)
            self.assertEqual(marker.read_text(), payload)
            self.assertEqual(fixture.command("display-message", "-p", "-t", pane, "#{pane_dead}").strip(), "0")
        finally:
            fixture.close()
