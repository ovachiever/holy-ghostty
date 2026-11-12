"""session.notify, session.notifyReceipt and coord.wake: inbox-socket delivery, the host's send record and coord-wake/1 verbs.

No tmux server is started, killed or contacted anywhere in this file. A stub
`tmux` answers the single pane read the delivery program makes, and a fixture
process stands in for the harness by binding its own inbox socket exactly like
the runtime does. No Holy app, no live session, no real inbox, no real board:
every store lives under a private HOME.
"""
import json
import os
import shutil
import socket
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
REAL_AGENT_DO = "/Users/erik/Custom-Coding/agent-do-mn-88d1ac-coord-wake"
HARNESS = r'''
import os, socket, sys, time
directory, log = sys.argv[1], sys.argv[2]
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
'''
# Answers `display-message -p -t <pane> <format>` from panes.json beside it and
# logs every call. It is not tmux and reaches no tmux server.
STUB_TMUX = r'''#!/usr/bin/python3
import json, os, re, sys
here = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(here, "tmux-calls.log"), "a") as log:
    log.write(json.dumps(sys.argv[1:]) + "\n")
args = sys.argv[1:]
if "display-message" not in args:
    sys.exit(1)
rest = args[args.index("display-message") + 1:]
pane, fmt = rest[rest.index("-t") + 1], rest[-1]
panes = json.load(open(os.path.join(here, "panes.json")))
if pane not in panes:
    sys.exit(1)
sys.stdout.write("\x1f".join(str(panes[pane].get(field, "")) for field in re.findall(r"#\{([^}]+)\}", fmt)) + "\n")
'''


def now_ms():
    return int(time.time() * 1000)


def lstart(pid):
    return subprocess.check_output(["ps", "-p", str(pid), "-o", "lstart="], text=True).strip()


def wait_for(predicate, what):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.01)
    raise AssertionError("timed out waiting for " + what)


class Worker:
    """A fixture process that binds `<dir>/<pid>.sock` like the runtime, and the stub pane row that describes it."""
    def __init__(self, extra_args=()):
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
        self.process = subprocess.Popen(["/usr/bin/python3", script, self.sockets, self.log, *extra_args], stdin=subprocess.DEVNULL)
        wait_for(lambda: os.path.exists(self.log + ".ready"), "the fixture harness")
        self.pid = self.process.pid
        self.pid_start = lstart(self.pid)
        self.pane = "%5"
        self.session = "fixture-" + uuid.uuid4().hex
        self.row()

    def row(self, lifecycle="finished", reason="turn-finished", source="claude", **overrides):
        """Writes the pane the stub tmux reports. Overrides replace whole fields."""
        pane = {
            "pane_id": self.pane, "pane_dead": "0", "pane_pid": str(self.pid), "pane_current_command": "python3.9",
            "session_id": "$1", "session_name": "worker", "@holy_runtime": "claude",
            "@holy_agent_state_v1": "v1|%s|%s|%d|%d-1|%s|%s" % (source, lifecycle, now_ms(), now_ms(), self.session, reason),
            "@holy_harness_identity_v1": "v1|claude|idle|%d|%d-identity|%s|identity" % (now_ms(), now_ms(), self.session),
        }
        pane.update(overrides)
        Path(self.folder, "panes.json").write_text(json.dumps({self.pane: pane}))

    def request(self, **overrides):
        base = dict(pane=self.pane, runtime="claude", expected_pid=str(self.pid), expected_pid_start=self.pid_start,
                    expected_session=self.session, instruction=INSTRUCTION, request_id="wrq-" + uuid.uuid4().hex[:12], mode="deliver")
        base.update(overrides)
        return base

    def environment(self):
        return dict(os.environ, HOME=self.home, HOLY_NOTIFY_SOCKET_DIRECTORIES=self.sockets)

    def execute(self, request, dispatching=lambda: None):
        """The shared program, in process, against this fixture's private HOME and socket directory."""
        with mock.patch.dict(os.environ, {"HOME": self.home, "HOLY_NOTIFY_SOCKET_DIRECTORIES": self.sockets}):
            return agent.notify_execute(dict(request), [self.tmux], {}, time.monotonic() + 30, dispatching)

    def store(self):
        with mock.patch.dict(os.environ, {"HOME": self.home}):
            return agent.NotifyStore()

    def record_path(self, request_id):
        return os.path.join(self.home, ".holy-host-link", "notify", request_id + ".json")

    def record(self, request_id):
        path = self.record_path(request_id)
        return json.loads(Path(path).read_text()) if os.path.exists(path) else None

    def frames(self):
        if not os.path.exists(self.log):
            return []
        return [json.loads(line) for line in Path(self.log).read_bytes().split(b"\n") if line]

    def settle(self, count):
        """Frames arrive asynchronously; wait for the expected count, then confirm nothing further arrives."""
        wait_for(lambda: len(self.frames()) >= count, "%d inbox frame(s)" % count)
        time.sleep(0.2)
        return self.frames()

    def tmux_calls(self):
        path = os.path.join(self.folder, "tmux-calls.log")
        return [json.loads(line) for line in Path(path).read_text().splitlines()] if os.path.exists(path) else []

    def close(self):
        # The fixture's own child process; nothing here is a tmux command.
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()
        shutil.rmtree(self.folder, ignore_errors=True)


class NotifyGrammarTests(unittest.TestCase):
    def test_request_grammar_by_mode_and_frame_shape(self):
        request = {"pane": "%7", "runtime": "claude", "expected_pid": "4242", "expected_pid_start": "Tue Nov  3 11:05:03 2026",
                   "expected_session": "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", "instruction": INSTRUCTION,
                   "request_id": "wrq-2ace20b071f9", "mode": "deliver"}
        self.assertEqual(agent.notify_request(dict(request)), request)
        store = "0123456789abcdef0123456789abcdef"
        self.assertEqual(agent.notify_request(dict(request, expected_store=store))["expected_store"], store)
        self.assertEqual(agent.notify_request({"mode": "receipt", "request_id": "wrq-2ace20b071f9", "expected_store": store})["mode"], "receipt")
        self.assertEqual(agent.notify_request({"mode": "store"}), {"mode": "store"})
        broken = [
            dict(request, pane="7"), dict(request, mode="typing"), dict(request, mode="reconcile"), dict(request, expected_pid="0"),
            dict(request, instruction=""), dict(request, instruction="x\x1b[2J"), dict(request, extra="field"),
            # The dispatch receipt's whole recipient is required: no part may be absent or blank.
            dict(request, expected_session=""), dict(request, expected_pid_start=" "),
            {key: value for key, value in request.items() if key != "expected_session"},
            {key: value for key, value in request.items() if key != "pane"},
            # A request id is coord's own grammar and a safe file name: no separators, no traversal.
            dict(request, request_id="wrq 1"), dict(request, request_id="../wrq-1"), dict(request, request_id="wrq-1/x"),
            dict(request, request_id="wrq-ZZ"), dict(request, request_id="request-1"),
            dict(request, expected_store="not-a-store"), dict(request, sent_at_ms="1"), dict(request, confirm_ms="1000"),
            {"mode": "receipt"}, {"mode": "receipt", "request_id": "wrq-1", "pane": "%1"}, {"mode": "store", "request_id": "wrq-1"},
            {"request_id": "wrq-1"}, "deliver", None,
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
        self.assertEqual(frame["uuid"], str(uuid.uuid5(uuid.NAMESPACE_URL, "holy-notify:wrq-2ace20b071f9")))
        self.assertEqual(frame["uuid"], agent.notify_frame_uuid("wrq-2ace20b071f9"))

    def test_identity_join_follows_the_shared_hex_prefix_law(self):
        full = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
        self.assertTrue(agent.notify_shares_identity(full, "fb3764c3330" + "8"))
        self.assertTrue(agent.notify_shares_identity("session-fb3764c33308", full))
        self.assertTrue(agent.notify_shares_identity(full, full.upper()))
        self.assertFalse(agent.notify_shares_identity(full, "fb3764c3330"))  # eleven hex characters: ambiguous
        self.assertFalse(agent.notify_shares_identity(full, "0123456789abcdef"))
        self.assertFalse(agent.notify_shares_identity("", full))

    def test_a_connection_that_never_opens_wrote_nothing(self):
        folder = tempfile.mkdtemp(prefix="holy-notify-send-")
        try:
            deadline = time.monotonic() + 5
            self.assertEqual(agent.notify_send(os.path.join(folder, "absent.sock"), b"x\n", deadline),
                             ("not_written", "inbox_connect_refused:FileNotFoundError"))
            unlistened = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            unlistened.bind(os.path.join(folder, "bound.sock"))
            try:
                self.assertEqual(agent.notify_send(os.path.join(folder, "bound.sock"), b"x\n", deadline),
                                 ("not_written", "inbox_connect_refused:ConnectionRefusedError"))
            finally:
                unlistened.close()
            self.assertEqual(agent.notify_send(os.path.join(folder, "absent.sock"), b"x\n", time.monotonic() - 1),
                             ("not_written", "deadline_before_connect"))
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
        self.assertEqual((result["contract"], result["record"]), ("holy-notify/2", "written"))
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
        self.assertEqual((record["pid"], record["pid_start"], record["session"], record["pane"]),
                         (str(worker.pid), worker.pid_start, worker.session, worker.pane))
        self.assertEqual(record["socket"], os.path.join(worker.sockets, "%d.sock" % worker.pid))
        self.assertEqual(int(record["bytes"]), len(agent.notify_frame(request)))
        self.assertEqual(record["store"], result["store"])
        for part in (request["request_id"], record["frame_uuid"], record["socket"], "a socket write, not a runtime receipt"):
            self.assertIn(part, result["evidence"])
        # Nothing in the receipt claims the runtime or the agent read it.
        self.assertFalse({"delivered", "reconciled"} & set(result))
        self.assertEqual(os.stat(worker.record_path(request["request_id"])).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(os.path.dirname(worker.record_path(request["request_id"]))).st_mode & 0o777, 0o700)

    def test_a_request_id_is_sent_at_most_once(self):
        worker = self.worker
        request = worker.request()
        first = worker.execute(request)
        self.assertEqual(first["status"], "submitted")
        worker.settle(1)
        opened = []
        replay = worker.execute(request, dispatching=lambda: opened.append(True))
        self.assertEqual((replay["status"], replay["replayed"], replay["record"]), ("submitted", "send record", "written"))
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
            (dict(lifecycle="working", reason="tool-complete"), {}, "lifecycle_working"),
            (dict(lifecycle="needs-user", reason="permission"), {}, "lifecycle_needs_user"),
            (dict(lifecycle="ended", reason="session-ended"), {}, "lifecycle_ended"),
            (dict(source="codex"), {}, "lifecycle_source_mismatch"),
            ({}, {"runtime": "codex"}, "runtime_without_inbox"),
            ({"@holy_agent_state_v1": ""}, {}, "no_lifecycle_register"),
            # The pinned recipient, part by part: process start, process, harness session, pane.
            ({}, {"expected_pid_start": "Mon Jan  1 00:00:00 2001"}, "process_recycled"),
            ({}, {"expected_pid": str(bystander.pid), "expected_pid_start": lstart(bystander.pid)}, "process_not_in_pane"),
            ({}, {"expected_pid": "999999"}, "process_gone"),
            ({}, {"expected_session": "0123456789abcdef0123"}, "harness_identity_mismatch"),
            ({"@holy_harness_identity_v1": identity % (now_ms(), now_ms(), "0123456789abcdef0123")}, {}, "harness_identity_mismatch"),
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
                result = worker.execute(request, dispatching=lambda: opened.append(True))
                self.assertEqual((result["status"], result["reason"]), ("not_sent", expected))
                self.assertEqual(opened, [])
                self.assertIsNone(worker.record(request["request_id"]), "a refusal claims no send record")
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
        receipt = worker.execute({"mode": "receipt", "request_id": delivered["request_id"]})
        self.assertEqual((receipt["status"], receipt["record"]), ("submitted", "written"))
        self.assertIn(delivered["request_id"], receipt["evidence"])
        self.assertEqual(receipt["frame_uuid"], agent.notify_frame_uuid(delivered["request_id"]))
        self.assertEqual(len(worker.tmux_calls()), calls, "a receipt never reads a pane")

    def test_unrelated_terminal_activity_is_never_a_wake_receipt(self):
        worker = self.worker
        # No wake was ever sent for this request. A human then typed in the pane: the committed
        # prompt register is brand new and the lifecycle moved. None of it concerns this request.
        stamp = now_ms() + 500
        worker.row(lifecycle="working", reason="user-prompt",
                   **{"@holy_agent_last_used_v1": "v1|claude|working|%d|unrelated-human-input|%s|user-prompt" % (stamp, worker.session)})
        never_sent = "wrq-" + uuid.uuid4().hex[:12]
        receipt = worker.execute({"mode": "receipt", "request_id": never_sent})
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertIn("absence proves nothing", receipt["evidence"])
        self.assertEqual(worker.tmux_calls(), [], "the receipt has no pane input at all")
        self.assertEqual(worker.frames(), [])
        self.assertIsNone(worker.record(never_sent))
        # The register is not even among the fields the program can read.
        self.assertNotIn("@holy_agent_last_used_v1", agent.NOTIFY_PANE_FIELDS)

    def test_absence_is_sealed_only_by_the_store_that_existed_before_dispatch(self):
        worker = self.worker
        store = worker.execute({"mode": "store"})
        self.assertEqual(store["status"], "ready")
        self.assertRegex(store["store"], r"^[0-9a-f]{32}$")
        self.assertEqual(worker.execute({"mode": "store"})["store"], store["store"], "one identity per store")

        # The store pinned before dispatch holds no record: nothing was written. The request is sealed.
        sealed = worker.request()
        receipt = worker.execute({"mode": "receipt", "request_id": sealed["request_id"], "expected_store": store["store"]})
        self.assertEqual((receipt["status"], receipt["reason"], receipt["record"]), ("not_sent", "request_sealed_unsent", "void"))
        self.assertEqual(worker.record(sealed["request_id"])["state"], "void")
        # The seal is enforced, not inferred: a delivery that arrives late for that request cannot send.
        opened = []
        late = worker.execute(sealed, dispatching=lambda: opened.append(True))
        self.assertEqual((late["status"], late["reason"], late["replayed"]), ("not_sent", "request_sealed_unsent", "send record"))
        self.assertEqual(opened, [])
        again = worker.execute({"mode": "receipt", "request_id": sealed["request_id"]})
        self.assertEqual((again["status"], again["record"]), ("not_sent", "void"))

        # No store was pinned: absence proves nothing, nothing is sealed, and the delivery can still happen.
        open_request = worker.request()
        receipt = worker.execute({"mode": "receipt", "request_id": open_request["request_id"]})
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertIn("no store was pinned before dispatch", receipt["evidence"])
        self.assertIsNone(worker.record(open_request["request_id"]))
        self.assertEqual(worker.execute(open_request)["status"], "submitted")

        # Another store's identity vouches for nothing here.
        stranger = "f" * 32
        other = "wrq-" + uuid.uuid4().hex[:12]
        receipt = worker.execute({"mode": "receipt", "request_id": other, "expected_store": stranger})
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertIn("is not the store %s pinned before dispatch" % stranger, receipt["evidence"])
        self.assertIsNone(worker.record(other))

        # The store is deleted after a send and recreated: it has a new identity and cannot say
        # what happened before it existed. The old identity seals nothing.
        vanished = worker.request()
        self.assertEqual(worker.execute(vanished)["status"], "submitted")
        shutil.rmtree(os.path.dirname(worker.record_path(vanished["request_id"])))
        receipt = worker.execute({"mode": "receipt", "request_id": vanished["request_id"], "expected_store": store["store"]})
        self.assertEqual((receipt["status"], receipt["record"]), ("unknown", "absent"))
        self.assertNotEqual(receipt["store"], store["store"])
        self.assertIsNone(worker.record(vanished["request_id"]))
        self.assertEqual(len(worker.settle(2)), 2)

    def test_a_delivery_that_claimed_and_never_completed_is_unknown_and_is_not_repeated(self):
        worker = self.worker
        store = worker.store()
        for state, expected in (("sending", "recorded no completion"), ("interrupted", "the write was interrupted")):
            with self.subTest(state=state):
                # A delivery process claimed the request and died before it recorded how the write ended.
                request = worker.request()
                self.assertTrue(store.claim(request["request_id"], {"state": state, "request_id": request["request_id"],
                                                                    "claimed_at_ms": str(now_ms()), "detail": "inbox_send_interrupted:timeout"}))
                receipt = worker.execute({"mode": "receipt", "request_id": request["request_id"], "expected_store": store.identity})
                self.assertEqual((receipt["status"], receipt["record"]), ("unknown", state))
                self.assertIn(expected, receipt["evidence"])
                # Never a failure, never a second send: the frame may have been written.
                opened = []
                again = worker.execute(request, dispatching=lambda: opened.append(True))
                self.assertEqual((again["status"], again["replayed"]), ("unknown", "send record"))
                self.assertEqual(opened, [])
                self.assertEqual(worker.record(request["request_id"])["state"], state)
        # A record that is present and unreadable settles nothing either.
        broken = worker.request()
        Path(worker.record_path(broken["request_id"])).write_text("{not json")
        self.assertEqual(worker.execute({"mode": "receipt", "request_id": broken["request_id"], "expected_store": store.identity})["status"], "unknown")
        self.assertEqual(worker.execute(broken)["status"], "unknown")
        time.sleep(0.2)
        self.assertEqual(worker.frames(), [])

    def test_the_claim_is_exclusive(self):
        store = self.worker.store()
        request_id = "wrq-" + uuid.uuid4().hex[:12]
        self.assertTrue(store.claim(request_id, {"state": "sending", "request_id": request_id}))
        self.assertFalse(store.claim(request_id, {"state": "void", "request_id": request_id}))
        self.assertEqual(store.read(request_id)["state"], "sending")
        self.assertTrue(store.complete(request_id, {"state": "written", "request_id": request_id}))
        self.assertEqual(store.read(request_id)["state"], "written")
        self.assertIsNone(store.read("wrq-" + uuid.uuid4().hex[:12]))
        leftovers = [name for name in os.listdir(store.directory) if name.endswith(".tmp")]
        self.assertEqual(leftovers, [])

    def test_an_unsafe_record_directory_sends_nothing(self):
        worker = self.worker
        root = os.path.join(worker.home, ".holy-host-link")
        os.mkdir(root, 0o755)
        request = worker.request()
        result = worker.execute(request)
        self.assertEqual((result["status"], result["reason"]), ("not_sent", "unsafe_send_record_directory"))
        self.assertEqual(worker.execute({"mode": "receipt", "request_id": request["request_id"]})["status"], "unknown")
        time.sleep(0.2)
        self.assertEqual(worker.frames(), [])

    def test_local_entry_point_prints_one_json_receipt(self):
        worker = self.worker
        program = AGENT.with_name("holy_host_notify.py").read_text() + "\nraise SystemExit(notify_main())\n"

        def run(request):
            return subprocess.run(["/usr/bin/python3", "-c", program, json.dumps(request)], text=True, capture_output=True,
                                  env=worker.environment(), timeout=30)
        request = worker.request(tmux_prefix=[worker.tmux], budget_ms="10000")
        completed = run(request)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        receipt = json.loads(completed.stdout)
        self.assertEqual((receipt["status"], receipt["contract"], receipt["record"]), ("submitted", "holy-notify/2", "written"))
        self.assertEqual(worker.settle(1)[0]["message"]["content"], INSTRUCTION)
        store = json.loads(run({"mode": "store", "budget_ms": "10000"}).stdout)
        self.assertEqual((store["status"], store["store"]), ("ready", receipt["store"]))
        looked_up = json.loads(run({"mode": "receipt", "request_id": request["request_id"], "budget_ms": "10000"}).stdout)
        self.assertEqual((looked_up["status"], looked_up["frame_uuid"]), ("submitted", receipt["frame_uuid"]))
        # Exit 1 with `error` is the program refusing a request before anything ran.
        for broken in (dict(request, mode="typing"), {key: value for key, value in request.items() if key != "budget_ms"}):
            with self.subTest(broken=broken.get("mode")):
                refused = run(broken)
                self.assertEqual(refused.returncode, 1)
                self.assertEqual(json.loads(refused.stdout), {"status": "error", "reason": "invalid_notify_request", "contract": "holy-notify/2"})
        self.assertEqual(len(worker.settle(1)), 1)


class DeliveryRefusalFixtureTests(unittest.TestCase):
    def test_bypass_flag_and_missing_inbox_stay_pending(self):
        bypass = Worker(extra_args=("--dangerously-skip-permissions",))
        self.addCleanup(bypass.close)
        result = bypass.execute(bypass.request())
        self.assertEqual((result["status"], result["reason"]), ("not_sent", "recipient_bypasses_permission_prompts"))
        time.sleep(0.2)
        self.assertEqual(bypass.frames(), [])
        quiet = Worker(extra_args=("--no-inbox",))
        self.addCleanup(quiet.close)
        result = quiet.execute(quiet.request())
        self.assertEqual((result["status"], result["reason"]), ("not_sent", "inbox_socket_missing"))


class SessionNotifyOperationTests(unittest.TestCase):
    """The helper's glue around the shared program. The pane row comes from the stub; no tmux server exists."""
    def setUp(self):
        self.worker = Worker()
        self.addCleanup(self.worker.close)

    def target(self):
        # Coordinates of a tmux session that does not exist: syntactically a target, reachable by nothing.
        return {"socket": "holy-absent-" + uuid.uuid4().hex[:8], "server_epoch": "0" * 64, "session_id": "$1",
                "created": "1700000000", "uid": str(os.getuid())}

    def operation(self, args, op="session.notify"):
        """One Operation built in process around the stub pane read, without the helper's census."""
        worker = self.worker
        operation = agent.Operation.__new__(agent.Operation)
        operation.request = {"op": op, "args": args, "request_id": "1"}
        operation.deadline = time.monotonic() + 30
        operation.dispatched = False
        operation.mutations = []
        operation.collector = types.SimpleNamespace(
            tmux=worker.tmux, environment={},
            children=types.SimpleNamespace(require_mutation=lambda scope: operation.mutations.append(scope)))
        operation.target_row = lambda: {"session_id": "$1"}
        return operation

    def run_notify(self, operation, reconcile=False):
        with mock.patch.dict(os.environ, {"HOME": self.worker.home, "HOLY_NOTIFY_SOCKET_DIRECTORIES": self.worker.sockets}):
            return operation.session_notify(reconcile=reconcile)

    def test_delivery_maps_the_programs_three_statuses(self):
        worker = self.worker
        args = dict(self.target(), **worker.request())
        agent.Operation.validate({"op": "session.notify", "args": args, "budget_ms": 5000, "operation_id": str(uuid.uuid4()), "operation_order": "1"})
        operation = self.operation(args)
        result = self.run_notify(operation)
        self.assertEqual((result["status"], result["outcome"], result["record"]), ("applied", "submitted", "written"))
        self.assertTrue(all(isinstance(value, str) for value in result.values()), "the wire carries strings")
        self.assertEqual((operation.mutations, operation.dispatched), ([args["socket"]], True))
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
        self.assertEqual((refused.exception.code, refused.exception.stage), ("lifecycle_working", "precondition"))
        self.assertEqual(busy.mutations, [])
        # A claim with no completion is unknown, never a precondition.
        worker.row()
        claimed = worker.request()
        worker.store().claim(claimed["request_id"], {"state": "sending", "request_id": claimed["request_id"]})
        with self.assertRaises(agent.LinkError) as unknown:
            self.run_notify(self.operation(dict(self.target(), **claimed)))
        self.assertEqual((unknown.exception.code, unknown.exception.stage), ("outcome_unknown", "operation"))
        self.assertEqual(len(worker.settle(1)), 1)

    def test_the_mutation_delivers_only_and_names_the_whole_recipient(self):
        worker = self.worker
        base = dict(self.target(), **worker.request())
        identity = {"budget_ms": 5000, "operation_id": str(uuid.uuid4()), "operation_order": "1"}
        for broken in (dict(base, mode="receipt"), dict(base, mode="store"), dict(base, sent_at_ms="1"), dict(base, confirm_ms="750"),
                       {key: value for key, value in base.items() if key != "expected_session"},
                       {key: value for key, value in base.items() if key != "pane"}, dict(base, expected_session="")):
            with self.subTest(broken=sorted(set(broken) ^ set(base)) or broken.get("mode") or "blank session"):
                with self.assertRaises(agent.LinkError) as refused:
                    agent.Operation.validate(dict(identity, op="session.notify", args=broken))
                self.assertEqual(refused.exception.stage, "admission")
        agent.Operation.validate(dict(identity, op="session.notify", args=dict(base, expected_store="0" * 32)))

    def test_reconciliation_answers_from_the_send_record_through_the_real_helper_with_no_session_left(self):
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
                return operation_result(helper, number, "mutation.reconcile", dict(self.target(), original_op="session.notify", **request))
            written = reconcile(2, delivered)
            self.assertEqual((written["status"], written["outcome"], written["record"]), ("applied", "submitted", "written"))
            self.assertIn(delivered["request_id"], written["evidence"])
            # Never sent, and the store pinned before dispatch says so: not applied, and sealed.
            unsent = worker.request(expected_store=store)
            sealed = reconcile(3, unsent)
            self.assertEqual((sealed["status"], sealed["outcome"], sealed["reason"]), ("not_applied", "not_sent", "request_sealed_unsent"))
            self.assertEqual(worker.record(unsent["request_id"])["state"], "void")
            # Never sent, and no store was pinned: unknown. Nothing here decides for it.
            unpinned = worker.request()
            self.assertEqual(reconcile(4, unpinned)["status"], "unknown")
            self.assertIsNone(worker.record(unpinned["request_id"]))
            # A claim with no completion: unknown.
            hanging = worker.request(expected_store=store)
            worker.store().claim(hanging["request_id"], {"state": "sending", "request_id": hanging["request_id"]})
            self.assertEqual(reconcile(5, hanging)["status"], "unknown")
        finally:
            helper.close()
        time.sleep(0.2)
        self.assertEqual(len(worker.frames()), 1)
        self.assertEqual(len(worker.tmux_calls()), pane_reads, "reconciliation never reads a pane")

    def test_the_receipt_operation_reads_and_seals_through_the_real_helper(self):
        worker = self.worker
        helper = AgentProcess(environment=worker.environment())
        try:
            store = operation_result(helper, 2, "session.notifyReceipt", {"mode": "store"})
            self.assertEqual(store["status"], "ready")
            self.assertEqual(store["store"], worker.store().identity)
            unsent = "wrq-" + uuid.uuid4().hex[:12]
            unknown = operation_result(helper, 3, "session.notifyReceipt", {"mode": "receipt", "request_id": unsent})
            self.assertEqual((unknown["status"], unknown["record"]), ("unknown", "absent"))
            sealed = operation_result(helper, 4, "session.notifyReceipt", {"mode": "receipt", "request_id": unsent, "expected_store": store["store"]})
            self.assertEqual((sealed["status"], sealed["record"]), ("not_sent", "void"))
            delivered = worker.request()
            self.assertEqual(worker.execute(delivered)["status"], "submitted")
            written = operation_result(helper, 5, "session.notifyReceipt", {"mode": "receipt", "request_id": delivered["request_id"]})
            self.assertEqual((written["status"], written["frame_uuid"]), ("submitted", agent.notify_frame_uuid(delivered["request_id"])))
            number = 5
            for broken in ({"mode": "deliver"}, {"mode": "receipt"}, {"mode": "receipt", "request_id": "../x"}, {"mode": "store", "pane": "%1"},
                           {"mode": "receipt", "request_id": unsent, "socket": "holy"}, {}):
                number += 1
                with self.subTest(broken=broken):
                    with self.assertRaises(agent.LinkError) as refused:
                        operation_result(helper, number, "session.notifyReceipt", broken)
                    self.assertEqual(refused.exception.stage, "admission")
        finally:
            helper.close()
        self.assertEqual(len(worker.settle(1)), 1)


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
        stub.write_text("#!/bin/sh\nexec /usr/bin/python3 -c '" + (
            "import json, os, sys; "
            "print(json.dumps({\"argv\": sys.argv[1:], \"cwd\": os.getcwd(), \"json\": True, \"env\": dict(os.environ)}))"
        ) + "' \"$@\"\n")
        stub.chmod(0o755)

    def environment(self, **extra):
        clean = {key: value for key, value in os.environ.items() if not key.startswith(("MANNA_", "AGENT_DO_", "CLAUDE", "CODEX_", "TMUX"))}
        return dict(clean, PATH=self.bin + ":" + clean.get("PATH", ""), HOME=self.home, **extra)

    def test_every_verb_runs_in_the_pinned_root_as_the_consumer_identity(self):
        helper = AgentProcess(environment=self.environment())
        try:
            base = {"directory": self.board, "consumer": "holy1a2b3c4d"}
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
                    self.assertEqual(payload["env"]["AGENT_DO_COORD_SESSION"], "holy1a2b3c4d")
                    self.assertEqual(payload["env"]["AGENT_DO_COORD_PID"], result["helper_pid"])
                    self.assertTrue(payload["env"]["AGENT_DO_COORD_PID_START"])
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

    def test_the_consumer_never_inherits_the_harness_identity_of_whatever_started_the_helper(self):
        # The helper's own environment belongs to some agent session: its pane, its session ids,
        # its manna pins, its coord identity. None of it may reach the consumer's coord call.
        leaked = {"TMUX_PANE": "%185", "TMUX": "/tmp/tmux-501/default,1,0", "CLAUDE_SESSION_ID": "leaked-session",
                  "CLAUDE_CODE_SESSION_ID": "leaked-session", "CLAUDE_THREAD_ID": "leaked-thread", "CLAUDE_AGENT_ID": "leaked-agent",
                  "CLAUDECODE": "1", "CODEX_THREAD_ID": "leaked-codex", "MANNA_SESSION_ID": "claude-leaked", "MANNA_SESSION_TOKEN": "secret",
                  "MANNA_OPERATOR": "1", "AGENT_DO_COORD_SESSION": "leaked-session", "AGENT_DO_COORD_PID": "1", "AGENT_DO_COORD_PID_START": "never",
                  "AGENT_DO_COORD_RUNTIME": "claude", "AGENT_DO_COORD_MODEL": "leaked-model"}
        self.assertEqual(set(leaked), set(agent.Operation.COORD_CONSUMER_STRIP))
        helper = AgentProcess(environment=self.environment(**leaked))
        try:
            result = operation_result(helper, 2, "coord.wake", {"directory": self.board, "verb": "list", "consumer": "holy1a2b3c4d"})
            seen = json.loads(result["stdout"])["env"]
            self.assertEqual(seen["AGENT_DO_COORD_SESSION"], "holy1a2b3c4d")
            self.assertEqual(seen["AGENT_DO_COORD_PID"], result["helper_pid"])
            self.assertNotEqual(seen["AGENT_DO_COORD_PID_START"], "never")
            self.assertEqual(seen["AGENT_DO_COORD_RUNTIME"], "other")
            for name in set(leaked) - {"AGENT_DO_COORD_SESSION", "AGENT_DO_COORD_PID", "AGENT_DO_COORD_PID_START", "AGENT_DO_COORD_RUNTIME"}:
                self.assertNotIn(name, seen, name)
        finally:
            helper.close()


@unittest.skipUnless(os.path.exists(os.path.join(REAL_AGENT_DO, "agent-do")), "coord-wake/1 checkout not present")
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
        os.symlink(os.path.join(REAL_AGENT_DO, "agent-do"), os.path.join(self.bin, "agent-do"))
        subprocess.run(["git", "init", "-q", self.board], check=True)

    def helper(self, **leaked):
        clean = {key: value for key, value in os.environ.items() if not key.startswith(("MANNA_", "AGENT_DO_", "CLAUDE", "CODEX_", "TMUX"))}
        return AgentProcess(environment=dict(clean, PATH=self.bin + ":" + clean.get("PATH", ""), HOME=self.home,
                                             AGENT_DO_HOME=os.path.join(self.home, "agent-do"), AGENT_DO_TELEMETRY_SUPPRESS="1",
                                             AGENT_DO_HOOK_AI="off", **leaked))

    def listed(self, helper, number, consumer):
        result = operation_result(helper, number, "coord.wake", {"directory": self.board, "verb": "list", "consumer": consumer}, budget=30000)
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
            legacy = [self.listed(helper, number, name)["consumer"]["agent_id"]
                      for number, name in ((4, "holy:eriks-mac-studio.local"), (5, "holy:eriks-macbook-pro-1.local"))]
            self.assertEqual(legacy, ["session-holyeriksmac", "session-holyeriksmac"])
        finally:
            helper.close()

    def test_the_consumer_record_is_clean_when_the_helper_was_started_from_an_agents_shell(self):
        helper = self.helper(TMUX_PANE="%185", CLAUDE_SESSION_ID=str(uuid.uuid4()), CLAUDECODE="1", MANNA_SESSION_ID="claude-leaked",
                             AGENT_DO_COORD_SESSION="leaked-session", AGENT_DO_COORD_RUNTIME="claude")
        try:
            self.assertEqual(self.listed(helper, 2, "holy1a2b3c4d")["consumer"]["agent_id"], "session-holy1a2b3c4d")
        finally:
            helper.close()
        agents = json.loads(Path(self.board, ".git", "agent-do", "coord", "agents.json").read_text())
        agents = agents.get("agents", agents)
        self.assertEqual(list(agents), ["session-holy1a2b3c4d"], "the leaked session registered nothing")
        record = agents["session-holy1a2b3c4d"]
        self.assertEqual(record["identity_raw"], "holy1a2b3c4d")
        self.assertEqual(record["runtime"], "other")
        self.assertIsNone(record.get("pane"), "no pane: a consumer must never tombstone or stand in for a pane's worker")
        self.assertIsNone(record.get("manna"), "no claim proof: a consumer must never resolve as an item's recipient")


if __name__ == "__main__":
    unittest.main()
