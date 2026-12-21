import hashlib
import base64
import types
import json
import os
from pathlib import Path
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from unittest import mock

from private_home import BASE, PROCESS_HOME, tmux_socket_path, unlink_tmux_socket

ROOT = Path(__file__).resolve().parents[3]
AGENT = ROOT / "macos/Sources/HolyGhostty/Remote/HostLink/holy_host_agent.py"
BOOTSTRAP = AGENT.with_name("holy_host_bootstrap.py")
def reap_program():
    embedded = {name: AGENT.with_name(name).read_text() for name in ("holy_host_roster.py", "holy_host_journal.py", "holy_worker_reap_policy.json", "holy_host_agent.py", "holy_host_identity.py")}
    return "HOLY_REAP_EMBEDDED = " + repr(embedded) + "\n" + AGENT.with_name("holy_host_reap.py").read_text()


def helper_source():
    source = AGENT.with_name("holy_host_journal.py").read_bytes() + b"\n"
    source += b"REAP_PROGRAM = __import__('base64').b64decode('" + base64.b64encode(reap_program().encode()) + b"').decode('utf-8')\n"
    source += b"JOURNAL_PROGRAM = " + repr(AGENT.with_name("holy_host_journal.py").read_text()).encode() + b"\n"
    for name, symbol in (("holy_host_archive.py", "ARCHIVE_PROGRAM"), ("holy_host_bridge.py", "BRIDGE_PROGRAM"), ("holy_host_inspect.zsh", "INSPECT_PROGRAM"), ("holy_managed_tmux.conf", "CREATE_MANAGED_CONFIG"), ("holy_host_antigravity.py", "ANTIGRAVITY_PROGRAM")):
        source += symbol.encode() + b" = " + repr(AGENT.with_name(name).read_text()).encode() + b"\n"
    return source + AGENT.with_name("holy_host_roster.py").read_bytes() + b"\n" + AGENT.with_name("holy_host_identity.py").read_bytes() + b"\n" + AGENT.with_name("holy_host_create.py").read_bytes() + b"\n" \
        + AGENT.with_name("holy_host_notify.py").read_bytes() + b"\n" \
        + AGENT.with_name("holy_host_hook.py").read_bytes() + b"\n" \
        + AGENT.with_name("holy_host_restore.py").read_bytes() + b"\n" + AGENT.read_bytes()


agent = types.ModuleType("holy_host_agent")
exec(compile(helper_source(), str(AGENT), "exec"), agent.__dict__)


class SourceDiscoveryTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix="holy-sources-")
        self.root = Path(self.folder.name)
        self.sockets = []
        self.collector = agent.Collector("unused", "fixture", types.SimpleNamespace())

    def tearDown(self):
        for item in self.sockets:
            item.close()
        self.folder.cleanup()

    def bind(self, name):
        item = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sockets.append(item)
        previous = os.getcwd()
        try:
            os.chdir(self.root)
            item.bind(name)
            item.listen(4)
        finally:
            os.chdir(previous)
        return str(self.root / name)

    def test_named_sources_and_aliases_are_discovered_without_tmux_commands(self):
        path = self.bind("research")
        (self.root / "z-alias").symlink_to(path)
        (self.root / "ordinary-file").write_text("not a socket")
        result = self.collector.sources([str(self.root), str(self.root)])
        self.assertEqual(result, {"scopes": [os.path.realpath(path)], "issues": {}})

    def test_unused_locations_are_normal_empty(self):
        self.assertEqual(self.collector.sources([str(self.root / "unused")]), {"scopes": [], "issues": {}})

    def test_unused_socket_is_quiet_but_lost_known_source_remains_required(self):
        path = self.bind("unused")
        self.sockets[-1].close()
        self.assertEqual(self.collector.sources([str(self.root)]), {"scopes": [], "issues": {}})
        self.assertEqual(self.collector.sources([str(self.root)], known=[path])["scopes"], [path])

    def test_directory_denial_is_not_empty(self):
        with mock.patch.object(agent.os, "listdir", side_effect=PermissionError("denied")):
            result = self.collector.sources([str(self.root)])
        self.assertEqual(result["scopes"], [])
        self.assertIn("denied", result["issues"][str(self.root)])

    def test_source_operation_is_read_only_and_rejects_arguments(self):
        request = {"op": "sources.discover", "args": {}, "budget_ms": 1000}
        agent.Operation.validate(request)
        self.assertIn("sources.discover", agent.Operation.READS)
        self.assertNotIn("sources.discover", agent.Operation.WRITES)
        with self.assertRaises(agent.LinkError):
            agent.Operation.validate(dict(request, args={"root": "/"}))
        with self.assertRaises(agent.LinkError):
            agent.Operation.validate(dict(request, args={"known": '["relative/socket"]'}))
        agent.Operation.validate(dict(request, args={"known": '["/custom/socket"]'}))


class TmuxFixture:
    def __init__(self):
        self.name = "holy-p1-test-" + uuid.uuid4().hex[:12]
        self.tmux = shutil.which("tmux")
        if not self.tmux:
            raise RuntimeError("tmux is required for the isolated P1 gate")
        self.home = Path(tempfile.mkdtemp(prefix="tmux-", dir=BASE))
        self.env = dict(agent.clean_environment(), HOME=str(self.home), ZDOTDIR=str(self.home))
        self.run("-f", "/dev/null", "new-session", "-d", "-s", "test", "sleep 600")
        self.wait_for_command("test", "sleep")

    def wait_for_command(self, session, command):
        # new-session returns before exec. A shell-to-sleep transition is a
        # real inventory change, not a failure of unchanged-delta suppression.
        deadline = time.monotonic() + 5
        while self.run("display-message", "-p", "-t", session, "#{pane_current_command}").decode().strip() != command:
            if time.monotonic() >= deadline:
                raise AssertionError("private pane did not reach its expected command")
            time.sleep(0.01)

    def run(self, *args):
        return subprocess.check_output([self.tmux, "-L", self.name, *args], env=self.env, timeout=5)

    def close(self):
        try:
            self.run("kill-server")  # Only this UUID-named, test-created server.
        finally:
            unlink_tmux_socket(self.name, self.env)


class AntigravityRemoteReloadTests(unittest.TestCase):
    """Execute streamed launch source in private tmux with a stand-in provider."""

    def test_both_remote_reload_paths_launch_without_a_bundle_and_preserve_settings(self):
        from test_antigravity import AntigravityAdmissionTests
        import shlex

        for kind in ("session.antigravityReload", "session.notify"):
            with self.subTest(kind=kind):
                admission = AntigravityAdmissionTests()
                admission.setUp()
                os.environ["LC_ALL"] = "en_US.UTF-8"
                admission.env["LC_ALL"] = "en_US.UTF-8"
                fixture = None
                try:
                    fixture = TmuxFixture()
                    environment = dict(admission.env, SHELL="/bin/sh", ZDOTDIR=str(admission.root),
                                       HOLY_HOST_STATE_DATABASE=str(admission.root / "host state.sqlite"))
                    for key, value in environment.items():
                        fixture.run("set-environment", "-g", key, value)
                    for key in agent.CREATION_SESSION_IDENTITY_KEYS:
                        fixture.run("set-environment", "-g", key, "parent-identity")
                    saved = admission.root / ".gemini/antigravity-cli/settings.json"
                    admission.write(saved, '{"altScreenMode":"default","copyOnSelect":false,"toolPermission":"request-review"}\n')
                    before = saved.read_bytes()
                    pane, pid = fixture.run("display-message", "-p", "-t", "=test:", "#{pane_id}|#{pane_pid}").decode().strip().split("|")
                    conversation = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
                    admission.write(admission.root / ".gemini/antigravity-cli/conversations" / (conversation + ".db"), "fixture")
                    fixture.run("set-option", "-p", "-t", pane, "@holy_agent_state_v1", "v1|antigravity|idle|1|1|" + conversation + "|turn-finished")
                    prompt = "literal $HOME ; #{pid} 'quoted' Ω\nsecond line"
                    command = shlex.join([str(admission.binary), "--conversation", conversation, "--prompt-interactive", prompt])
                    args = dict(socket=fixture.name, working_directory=str(admission.project),
                                expected_session=conversation, request_id="wrq-" + uuid.uuid4().hex,
                                antigravity_command=command)
                    operation = agent.Operation.__new__(agent.Operation)
                    operation.deadline = time.monotonic() + 20
                    operation.dispatched = False
                    operation.collector = types.SimpleNamespace(tmux=fixture.tmux, environment=environment,
                        children=types.SimpleNamespace(require_mutation=lambda scope: self.assertEqual(scope, fixture.name)))
                    calls = []

                    def run(argv, mutation=False, input_data=None):
                        calls.append((argv, input_data))
                        if "capture-pane" in argv:
                            return "────────────\n> \n────────────\n"
                        return subprocess.check_output(argv, input=input_data, env=environment, timeout=10).decode()

                    operation.command = run
                    if kind == "session.antigravityReload":
                        args.update(session_name="test", round="2")
                        operation.request = dict(op=kind, args=args, budget_ms=20000)
                        agent.Operation.validate(operation.request)
                        result = operation.session_antigravity_reload()
                    else:
                        args.update(pane=pane, runtime="antigravity", expected_pid=pid,
                                    expected_pid_start="fixture-start", instruction="read the ledger", mode="deliver")
                        operation.request = dict(op=kind, args=args, budget_ms=20000)
                        operation.target_row = lambda: {"session_id": "$0"}
                        # Readiness itself is exhaustively exercised in test_notify.
                        # Here execute its journal and real respawn transport.
                        facts = dict(pid=int(pid), pid_start="fixture-start", lifecycle="idle")
                        with mock.patch.object(agent, "notify_verify", return_value=facts):
                            result = operation.session_notify()
                    self.assertEqual(result["outcome"], "submitted", result)
                    output = admission.root / "executed.json"
                    deadline = time.monotonic() + 8
                    while not output.exists() and time.monotonic() < deadline:
                        time.sleep(.02)
                    self.assertTrue(output.exists(), fixture.run("capture-pane", "-p", "-t", pane).decode())
                    launched = json.loads(output.read_text())
                    self.assertEqual(launched["argv"][1], "--settings")
                    self.assertEqual(json.loads(launched["argv"][2]), {
                        "agentMode": "", "enableTerminalSandbox": False, "altScreenMode": "always", "copyOnSelect": True})
                    self.assertEqual(launched["argv"][3:], ["--conversation", conversation, "--prompt-interactive", prompt])
                    self.assertFalse(set(agent.CREATION_SESSION_IDENTITY_KEYS) & set(launched["environment"]))
                    self.assertEqual(saved.read_bytes(), before)
                    for key, value in (("@holy_agent_state_owner_v1", "holy"), ("@holy_runtime", "antigravity"),
                                       ("@holy_host_state_db_v1", environment["HOLY_HOST_STATE_DATABASE"])):
                        self.assertEqual(fixture.run("show-option", "-pv", "-t", pane, key).decode().strip(), value)
                    self.assertNotIn("/Applications/Holy Ghostty.app", str(calls))
                finally:
                    if fixture:
                        fixture.close()
                    admission.tearDown()

    def test_fresh_reload_admits_native_command_or_legacy_bootstrap_but_not_empty_commands(self):
        args = dict(socket="holy", session_name="test", working_directory="/repo", expected_session=str(uuid.uuid4()),
                    request_id="wrq-a", round="2", antigravity_command="agy --conversation fixture")
        request = dict(op="session.antigravityReload", args=args, budget_ms=1000)
        agent.Operation.validate(request)
        legacy = dict(args)
        legacy["bootstrap_command"] = legacy.pop("antigravity_command")
        agent.Operation.validate(dict(request, args=legacy))
        for command in ("", " ", "x" * 32769):
            with self.assertRaises(agent.LinkError):
                agent.Operation.validate(dict(request, args=dict(args, antigravity_command=command, bootstrap_command="legacy")))


class TmuxFixtureTests(unittest.TestCase):
    def test_close_leaves_no_socket_file(self):
        fixture = TmuxFixture()
        path = tmux_socket_path(fixture.name, fixture.env)
        self.assertTrue(path.is_socket())
        fixture.close()
        self.assertFalse(path.exists())


class AgentProcess:
    def __init__(self, environment=None, source=None):
        self.home = Path(tempfile.mkdtemp(prefix="helper-", dir=BASE)) if environment is None else None
        if environment is None:
            environment = dict(os.environ, HOME=str(self.home), ZDOTDIR=str(self.home))
        source = source if source is not None else helper_source()
        self.digest = hashlib.sha256(source).hexdigest()
        self.process = subprocess.Popen([sys.executable, "-u", str(BOOTSTRAP), str(len(source))],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                        env=environment)
        self.pending = bytearray()
        self.process.stdin.write(("HL1 %d %s\n" % (len(source), self.digest)).encode() + source)
        self.send("hello", helper_sha256=self.digest, limits={"frame_bytes": agent.FRAME_BYTES, "json_depth": agent.JSON_DEPTH})
        self.welcome = self.until("welcome")

    def send(self, kind, **values):
        value = dict(v=1, kind=kind, connection_id="test-connection", generation="1")
        value.update(values)
        self.process.stdin.write(agent.encode(value) + b"\n")
        self.process.stdin.flush()

    def frame(self, timeout=5):
        end = time.monotonic() + timeout
        while b"\n" not in self.pending:
            remaining = end - time.monotonic()
            if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
                raise AssertionError("helper frame timeout")
            block = os.read(self.process.stdout.fileno(), 65536)
            if not block:
                raise AssertionError("helper EOF: " + self.process.stderr.read().decode())
            self.pending.extend(block)
        raw, _, rest = self.pending.partition(b"\n")
        self.pending = bytearray(rest)
        return json.loads(raw), bytes(raw) + b"\n"

    def until(self, kind):
        while True:
            value, _ = self.frame()
            if value["kind"] == kind:
                return value

    def inventory(self, scopes, number="1", budget=30000, journal_timeout=None, base_snapshot_id=None):
        args = {"scopes": scopes}
        if journal_timeout is not None:
            args["journal_timeout_ms"] = journal_timeout
        if base_snapshot_id is not None:
            args["base_snapshot_id"] = base_snapshot_id
        self.send("request", request_id=number, op="inventory.read", args=args, budget_ms=budget)
        frames, digest = [], hashlib.sha256()
        while True:
            value, raw = self.frame()
            if value["kind"].startswith("snapshot_"):
                frames.append(value)
            if value["kind"] in ("snapshot_chunk", "snapshot_row_part", "snapshot_removed"):
                digest.update(raw)
            if value["kind"] == "snapshot_end":
                assert value["sha256"] == digest.hexdigest()
                return frames

    def close(self):
        if self.process.poll() is None:
            self.send("shutdown")
            # The parent deliberately keeps stdin open. Shutdown must not
            # depend on EOF or leave a buffered reader alive at finalization.
            code = self.process.wait(timeout=8)
            if code != 0:
                raise AssertionError("helper shutdown exit %d: %s" % (code, self.process.stderr.read().decode()))
        for stream in (self.process.stdin, self.process.stdout, self.process.stderr):
            stream.close()


class CodecAndChildrenTests(unittest.TestCase):
    def test_default_helper_and_tmux_have_private_homes(self):
        self.assertEqual(Path(os.environ["HOME"]), PROCESS_HOME)
        fixture = TmuxFixture()
        helper = AgentProcess()
        try:
            home = fixture.run("show-environment", "-g", "HOME").decode().strip()
            self.assertEqual(home, "HOME=" + str(fixture.home))
            self.assertNotEqual(fixture.home, helper.home)
            self.assertTrue(fixture.home.is_relative_to(BASE))
            self.assertTrue(helper.home.is_relative_to(BASE))
        finally:
            helper.close()
            fixture.close()

    def test_bad_handshakes_are_blocked_and_missing_tmux_is_explicit(self):
        source = helper_source()
        digest = hashlib.sha256(source).hexdigest()
        hello = dict(v=1, kind="hello", connection_id="test", generation="1", helper_sha256=digest,
                     limits={"frame_bytes": agent.FRAME_BYTES, "json_depth": agent.JSON_DEPTH})
        for override, expected in [({"v": 2}, b"unsupported_version"),
                                   ({"helper_sha256": "0" * 64}, b"incompatible_limits_or_digest")]:
            with self.subTest(override=override):
                payload = ("HL1 %d %s\n" % (len(source), digest)).encode() + source + agent.encode(dict(hello, **override)) + b"\n"
                result = subprocess.run([sys.executable, "-u", str(BOOTSTRAP), str(len(source))],
                                        input=payload, capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 1)
                self.assertIn(expected, result.stderr)
        payload = ("HL1 %d %s\n" % (len(source), digest)).encode() + source + agent.encode(hello) + b"\n"
        result = subprocess.run([sys.executable, "-u", str(BOOTSTRAP), str(len(source))], input=payload,
                                capture_output=True, timeout=5, env=dict(os.environ, PATH=""))
        error = json.loads(result.stdout.splitlines()[0])
        self.assertEqual((error["code"], error["component"], error["retry"]), ("dependency_missing", "tmux", "blocked"))

    def test_slow_reader_overload_and_cancel_remain_bounded(self):
        # Only the collector is synthetic. Production admission, queueing,
        # encoding, input/output and cancellation all execute unchanged.
        prefix = helper_source().decode().rsplit('if __name__ == "__main__":', 1)[0]
        source = prefix + '''
class OutputFixture(Collector):
    def collect(self, scope, cancel, budget, consume):
        count = 1000000 if scope == 'slow' else 1
        for i in range(count):
            consume(dict(socket_id=scope, server_epoch='e'*64, session_id='$'+str(i), pane_id='%'+str(i), text='x'*100000))
        return 'e'*64
Collector = OutputFixture
sys.exit(main())
'''
        helper = AgentProcess(source=source.encode())
        try:
            helper.send("request", request_id="1", op="inventory.read", args={"scopes": ["slow"]}, budget_ms=30000)
            helper.until("accepted")
            time.sleep(0.1)  # Let stdout and the one-part producer queue fill.
            helper.send("request", request_id="2", op="inventory.read", args={"scopes": ["slow"]}, budget_ms=30000)
            helper.send("cancel", request_id="1")
            errors = []
            while True:
                value, _ = helper.frame()
                if value["kind"] == "error":
                    errors.append(value["code"])
                if value["kind"] == "cancel_result":
                    self.assertTrue(value["canceled"])
                    break
            self.assertEqual(errors, ["overloaded", "canceled"])
            frames = helper.inventory(["fast"], "3")
            self.assertEqual(frames[-1]["rows"], "1")
            self.assertEqual(frames[-1]["coverage"][0]["status"], "complete")
        finally:
            helper.close()

    def test_one_blocked_scope_does_not_block_healthy_scope(self):
        class CollectorFixture:
            def collect(self, scope, cancel, budget, consume):
                if scope == "holy":
                    cancel.wait(0.25)
                    raise agent.LinkError("read_timed_out")
                consume(dict(socket_id=scope, server_epoch="e" * 64))
                return "e" * 64
        work = agent.Inventory(dict(request_id="1", args={"scopes": ["default", "holy"]}, budget_ms=30000),
                               CollectorFixture(), lambda: None, agent.FRAME_BYTES)
        try:
            self.assertEqual(work.queues["default"].get(timeout=0.1)[0], "row")
            self.assertEqual(work.queues["default"].get(timeout=0.1)[1]["status"], "complete")
            failed = work.queues["holy"].get(timeout=1)[1]
            self.assertEqual((failed["status"], failed["reason"]), ("unavailable", "read_timed_out"))
        finally:
            work.close()

    def test_real_tmux_codec_at_every_byte_boundary(self):
        fixture = TmuxFixture()
        try:
            text = "TAB\tLF\nCR\r\\quote'\"雪🙂\x1f #($(never-run))"
            fixture.run("set-option", "-t", "test", "@holy_test", text)
            raw = fixture.run("list-panes", "-a", "-F", "#{q:@holy_test}\t#{q:session_id}\t#{q:pane_id}")
            decoder, rows = agent.TmuxDecoder(), []
            for byte in raw:
                rows.extend(decoder.feed(bytes([byte])))
            decoder.finish()
            self.assertEqual(rows, [[text, "$0", "%0"]])
        finally:
            fixture.close()

    def test_json_rejects_duplicate_depth_nonfinite_invalid_unicode(self):
        for raw in [b'{"x":1,"x":2}', b'{"x":1e400}', b'{"x":NaN}', b'{"x":"\\uD800"}',
                    b'[]', b'{"x":"\xff"}', b'{"x":' + b'[' * 30 + b'0' + b']' * 30 + b'}']:
            with self.subTest(raw=raw), self.assertRaises(agent.LinkError):
                agent.decode(raw)

    def test_worker_stdin_is_devnull_and_stderr_is_drained(self):
        children, output = agent.Children(), bytearray()
        children.run([sys.executable, "-c", "import sys; assert sys.stdin.read() == ''; sys.stderr.write('e'*200000); print('ok')"],
                     threading.Event(), 5, output.extend)
        self.assertEqual(output, b"ok\n")
        self.assertEqual(children.counts(), {"started": "1", "reaped": "1", "live": "0"})

    def test_exited_parent_inherited_pipe_and_term_ignoring_descendant_are_reaped(self):
        children, output = agent.Children(), bytearray()
        program = "import os,signal,time; pid=os.fork(); print(pid,flush=True) if pid else None; os._exit(0) if pid else None; signal.signal(signal.SIGTERM,signal.SIG_IGN); time.sleep(30)"
        started = time.monotonic()
        with self.assertRaisesRegex(agent.LinkError, "read_timed_out"):
            children.run([sys.executable, "-c", program], threading.Event(), 0.2, output.extend)
        self.assertLess(time.monotonic() - started, 2)
        pid = int(output.strip())
        # A grandchild may be briefly reaped by launchd, never by this process.
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.02)
        else:
            self.fail("test descendant survived cleanup: " + str(pid))
        self.assertEqual(children.counts()["live"], "0")

    def test_pre_canceled_worker_does_not_leave_child(self):
        cancel = threading.Event()
        cancel.set()
        children = agent.Children()
        with self.assertRaisesRegex(agent.LinkError, "canceled"):
            children.run([sys.executable, "-c", "import time; time.sleep(60)"], cancel, 5, lambda _: None)
        self.assertEqual(children.counts()["started"], children.counts()["reaped"])

    def test_cancel_fast_child_reaps_zombie_without_poisoning_next_request(self):
        children = agent.Children()
        for _ in range(10):
            cancel = threading.Event()
            def received(_):
                cancel.set()
            with self.assertRaisesRegex(agent.LinkError, "canceled"):
                children.run([sys.executable, "-u", "-c", "import time; print('ready'); time.sleep(30)"],
                             cancel, 5, received)
            self.assertFalse(children.cleanup_failed)
            self.assertEqual(children.counts()["live"], "0")
        self.assertEqual(children.counts(), {"started": "10", "reaped": "10", "live": "0"})


class DefaultSocketMetadataTests(unittest.TestCase):
    def test_default_socket_writes_all_metadata_with_exact_identity(self):
        # Inject only the tmux namespace at the collector boundary. The real
        # default socket, census, identity fence, CAS and journal all execute.
        # No command can reach the operator's default tmux server.
        tmux = shutil.which("tmux")
        self.assertIsNotNone(tmux)
        with tempfile.TemporaryDirectory(prefix="hg-d-") as folder:
            environment = dict(agent.clean_environment(), TMUX_TMPDIR=folder)
            def run(*args):
                return subprocess.check_output([tmux, "-L", "default", *args], env=environment, timeout=5)
            run("-f", "/dev/null", "new-session", "-d", "-s", "manna-worker-mn-123456", "sleep 60")
            try:
                children = agent.Children()
                collector = agent.Collector(tmux, agent.boot_identity(children), children)
                collector.environment = environment
                rows = []
                collector.collect("default", threading.Event(), 5, rows.append)
                row = rows[0]
                self.assertEqual(row["socket_id"], "default")
                args = dict(socket="default", server_epoch=row["server_epoch"], session_id=row["session_id"],
                            created=row["session_created"], uid=row["socket_owner"],
                            title=base64.b64encode(b"Worker title").decode(), title_stamp="100",
                            note=base64.b64encode(b"mn-123456").decode(), note_stamp="101",
                            pin="1", pin_stamp="102", lead="1", lead_stamp="103",
                            parent_lead="antigravity-58fbbcdc545b4e53", parent_lead_stamp="106",
                            seen="v1|seen|104|105", journal_timeout_ms="5000")
                def mutate(arguments):
                    operation = agent.Operation(dict(request_id="1", op="metadata.compareAndSet",
                        args=arguments, budget_ms=5000), collector, lambda: None, agent.FRAME_BYTES)
                    raw = bytearray()
                    try:
                        while True:
                            kind, value = operation.output.get(timeout=6)
                            if kind == "error":
                                return value
                            if kind == "result_part":
                                raw.extend(base64.b64decode(value["data"]))
                            if kind == "result_end":
                                return json.loads(raw)
                    finally:
                        operation.close()
                self.assertEqual(mutate(args)["status"], "applied")
                for key, field in (("title", "title"), ("note", "note"), ("today_pin", "pin"),
                                   ("lead", "lead"), ("parent_lead", "parent_lead"), ("seen", "seen")):
                    self.assertEqual(run("show-option", "-v", "-t", row["session_id"],
                                         "@holy_" + key + "_v1").decode().strip(), args[field])
                refused = mutate(dict(args, server_epoch="0" * 64))
                self.assertEqual(refused["code"], "identity_changed")
            finally:
                run("kill-server")


class AgentTests(unittest.TestCase):
    def setUp(self):
        self.fixture = TmuxFixture()
        self.helper = AgentProcess()

    def tearDown(self):
        self.helper.close()
        self.fixture.close()

    def test_twenty_collections_one_helper_fixed_calls_and_exact_membership(self):
        self.fixture.run("new-session", "-d", "-s", "two", "sleep 600")
        self.fixture.run("split-window", "-d", "-t", "two", "sleep 600")
        previous = None
        start = time.monotonic()
        for index in range(20):
            frames = self.helper.inventory([self.fixture.name], str(index + 1))
            rows = [row for frame in frames if frame["kind"] == "snapshot_chunk" for row in frame["rows"]]
            end = frames[-1]
            self.assertEqual(len(rows), 3)
            self.assertEqual(len({(row["session_id"], row["pane_id"]) for row in rows}), 3)
            self.assertEqual(end["coverage"][0]["status"], "complete")
            self.assertEqual(end["children"]["started"], end["children"]["reaped"])
            self.assertEqual(end["children"]["live"], "0")
            current = int(end["children"]["started"])
            if previous is not None:
                self.assertEqual(current - previous, 2)
            previous = current
        print("P1 real tmux: 20 collections, 3 panes, 40 inventory CLI calls, seconds=%.3f" % (time.monotonic() - start))

    def test_unavailable_scope_never_becomes_empty_complete(self):
        frames = self.helper.inventory(["holy-p1-missing-" + uuid.uuid4().hex[:12]])
        self.assertEqual(frames[-1]["rows"], "0")
        self.assertEqual(frames[-1]["coverage"][0]["status"], "unavailable")
        self.assertIn("tmux_exit_1", frames[-1]["coverage"][0]["reason"])

    def test_literal_shell_text_and_versioned_metadata_survive(self):
        value = "line one\nline two\t\\雪 #($(touch SHOULD_NOT_EXIST))"
        self.fixture.run("set-option", "-t", "test", "@holy_title", value)
        self.fixture.run("set-option", "-t", "test", "@holy_note_v1", "v1:bm90ZQ==")
        self.fixture.run("set-option", "-p", "-t", "test", "@holy_model_label", "gemini-4-carbon-high")
        self.fixture.run("set-option", "-p", "-t", "test", "@holy_model_source", "gemini")
        frames = self.helper.inventory([self.fixture.name])
        row = next(frame["rows"][0] for frame in frames if "rows" in frame and isinstance(frame["rows"], list))
        self.assertEqual(row["@holy_title"], value)
        self.assertEqual(row["@holy_note_v1"], "v1:bm90ZQ==")
        self.assertEqual(row["@holy_model_label"], "gemini-4-carbon-high")
        self.assertEqual(row["@holy_model_source"], "gemini")

    def test_rename_during_census_invalidates_coverage(self):
        fixture = self.fixture
        class RenameCollector(agent.Collector):
            def rows(self, scope, fields, cancel, budget, consume):
                super().rows(scope, fields, cancel, budget, consume)
                if fields == agent.FIELDS:
                    fixture.run("rename-session", "-t", "test", "renamed")
        children = agent.Children()
        collector = RenameCollector(fixture.tmux, "test-boot", children)
        with self.assertRaisesRegex(agent.LinkError, "identity_changed"):
            collector.collect(fixture.name, threading.Event(), 5, lambda _: None)
        self.assertEqual(children.counts()["started"], children.counts()["reaped"])

    def test_restarted_tmux_reuses_ids_but_never_epoch(self):
        first = self.helper.inventory([self.fixture.name], "1")
        before = next(frame["rows"][0] for frame in first if frame["kind"] == "snapshot_chunk")
        self.fixture.close()
        self.fixture.run("-f", "/dev/null", "new-session", "-d", "-s", "test", "sleep 600")
        second = self.helper.inventory([self.fixture.name], "2")
        after = next(frame["rows"][0] for frame in second if frame["kind"] == "snapshot_chunk")
        self.assertEqual((before["session_id"], before["pane_id"]), (after["session_id"], after["pane_id"]))
        self.assertNotEqual(before["server_epoch"], after["server_epoch"])

    def test_unknown_write_operation_rejected_without_spawn(self):
        self.helper.send("request", request_id="1", op="session.kill", args={"scopes": [self.fixture.name]}, budget_ms=5000)
        error = self.helper.until("error")
        self.assertEqual(error["code"], "invalid_request")
        self.assertIn(b"test", self.fixture.run("list-sessions", "-F", "#{session_name}"))

    def test_cancel_during_output_keeps_helper_and_tmux_usable(self):
        self.helper.send("request", request_id="1", op="inventory.read", args={"scopes": [self.fixture.name]}, budget_ms=30000)
        self.helper.until("accepted")
        self.helper.send("cancel", request_id="1")
        self.helper.until("cancel_result")
        frames = self.helper.inventory([self.fixture.name], "2")
        self.assertEqual(frames[-1]["coverage"][0]["status"], "complete")

    def test_delta_inventory_skips_unchanged_rows_and_emits_updates_and_removals(self):
        self.fixture.run("new-session", "-d", "-s", "second", "sleep 600")
        self.fixture.wait_for_command("second", "sleep")
        first = self.helper.inventory([self.fixture.name, "holy-p1-missing-delta"], "1")
        self.assertNotIn("mode", first[0])
        self.assertEqual(int(first[-1]["rows"]), 2)

        # Unchanged poll sends zero row chunks even alongside an unavailable socket.
        second = self.helper.inventory([self.fixture.name, "holy-p1-missing-delta"], "2", base_snapshot_id="1")
        self.assertEqual(second[0].get("mode"), "delta")
        self.assertEqual(second[0].get("base_snapshot_id"), "1")
        self.assertEqual(second[-1]["chunks"], "0")
        self.assertEqual(second[-1]["rows"], "0")
        self.assertEqual(second[-1]["removed"], "0")

        # Updating one session emits only that session's changed row.
        self.fixture.run("set-option", "-t", "second", "@holy_title", "Updated Title")
        third = self.helper.inventory([self.fixture.name, "holy-p1-missing-delta"], "3", base_snapshot_id="2")
        self.assertEqual(third[0].get("mode"), "delta")
        self.assertEqual(third[-1]["rows"], "1")
        self.assertEqual(third[-1]["removed"], "0")
        changed_rows = [row for frame in third if frame["kind"] == "snapshot_chunk" for row in frame["rows"]]
        self.assertEqual(len(changed_rows), 1)
        self.assertEqual(changed_rows[0]["session_name"], "second")
        self.assertEqual(changed_rows[0]["@holy_title"], "Updated Title")

        # Killing one session emits one removed key and zero row chunks.
        self.fixture.run("kill-session", "-t", "second")
        fourth = self.helper.inventory([self.fixture.name, "holy-p1-missing-delta"], "4", base_snapshot_id="3")
        self.assertEqual(fourth[0].get("mode"), "delta")
        self.assertEqual(fourth[-1]["rows"], "0")
        self.assertEqual(fourth[-1]["removed"], "1")
        removed = [item for frame in fourth if frame["kind"] == "snapshot_removed" for item in frame["removed"]]
        self.assertEqual(len(removed), 1)

    def test_eof_exits_helper_and_preserves_session(self):
        self.helper.process.stdin.close()
        self.assertEqual(self.helper.process.wait(timeout=8), 0)
        self.assertIn(b"test", self.fixture.run("list-sessions", "-F", "#{session_name}"))

    def test_shutdown_with_open_stdin_exits_normally(self):
        self.helper.send("shutdown")
        self.assertEqual(self.helper.process.wait(timeout=8), 0)
        self.assertFalse(self.helper.process.stdin.closed)
        self.assertEqual(self.helper.process.stderr.read(), b"")
        self.assertIn(b"test", self.fixture.run("list-sessions", "-F", "#{session_name}"))

    def test_fragmented_input_and_truncated_eof_fail_closed(self):
        raw = agent.encode(dict(v=1, kind="heartbeat", connection_id="test-connection", generation="1")) + b"\n"
        for byte in raw:
            self.helper.process.stdin.write(bytes([byte]))
            self.helper.process.stdin.flush()
        self.helper.process.stdin.write(b'{"v":')
        self.helper.process.stdin.close()
        self.assertEqual(self.helper.process.wait(timeout=8), 1)
        self.assertIn(b"truncated_frame", self.helper.process.stderr.read())


if __name__ == "__main__":
    unittest.main()
