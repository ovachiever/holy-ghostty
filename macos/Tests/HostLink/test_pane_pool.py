"""P5 real lightweight attachments, never app surfaces or user SSH/tmux."""
import asyncio
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import pty
import shlex
import signal
import struct
import subprocess
import sys
import termios
import time
import tempfile
import unittest
import uuid

from test_agent import AgentProcess
from test_operations import operation_result

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / 'macos/Sources/HolyGhostty/Remote/PanePool/holy_ssh_pool.py'
spec = importlib.util.spec_from_file_location('holy_ssh_pool', MODULE)
pool = importlib.util.module_from_spec(spec); spec.loader.exec_module(pool)
pool.ATTACH_PROGRAM = (ROOT / 'macos/Sources/HolyGhostty/Remote/HostLink/holy_host_identity.py').read_text() + '\n' + (ROOT / 'macos/Sources/HolyGhostty/Remote/HostLink/holy_host_attach.py').read_text()
PROGRAM = MODULE.read_text().replace('ATTACH_PROGRAM = ""', 'ATTACH_PROGRAM = ' + repr(pool.ATTACH_PROGRAM))


async def until(predicate, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate(): return
        await asyncio.sleep(.02)
    raise AssertionError('condition did not become true')


class Terminal:
    async def start(self, owner, request):
        self.fd, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0))
        self.output = bytearray()
        self.loop = asyncio.get_running_loop()
        def read():
            try:
                chunk = os.read(self.fd, 65536)
                if not chunk: self.loop.remove_reader(self.fd); return
                self.output.extend(chunk); del self.output[:-65536]
            except OSError:
                self.loop.remove_reader(self.fd)
        self.loop.add_reader(self.fd, read)
        self.process = await asyncio.create_subprocess_exec(sys.executable, '-u', '-c', PROGRAM, 'pane',
            json.dumps(dict(socket=str(owner.folder / 'pool.sock'), request=request)),
            stdin=slave, stdout=slave, stderr=slave, env=dict(os.environ, TERM='xterm-256color'))
        os.close(slave)
        self.viewer = request['viewer']
        return self

    async def detach(self):
        os.write(self.fd, b'\x02d')
        return await asyncio.wait_for(self.process.wait(), 10)

    async def close(self):
        if self.process.returncode is None:
            self.process.terminate()
            try: await asyncio.wait_for(self.process.wait(), 5)
            except asyncio.TimeoutError:
                # Only the test's exact local passenger. Production cleanup
                # remains separately asserted in tests before fixture teardown.
                self.process.kill(); await self.process.wait()
        self.loop.remove_reader(self.fd)
        os.close(self.fd)


class Lab:
    async def start(self, maximum):
        self.fixture = await asyncio.create_subprocess_exec(sys.executable, '-u', str(ROOT / 'macos/Tests/HostLink/ssh_fixture.py'),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            env=dict(os.environ, HOLY_TEST_SSH_MAX_SESSIONS=str(maximum)))
        self.info = json.loads(await self.fixture.stdout.readline())
        self.helper = AgentProcess()
        frames = self.helper.inventory([self.info['socket']])
        row = next(row for frame in frames if frame['kind'] == 'snapshot_chunk' for row in frame['rows'])
        self.target = dict(socket=row['socket_id'], server_epoch=row['server_epoch'], session_id=row['session_id'], created=row['session_created'])
        self.number = 1
        self.folder = Path(tempfile.mkdtemp(prefix='hlp-'))  # Short IPC path, independent of checkout depth.
        async def observe(request):
            self.number += 1
            return operation_result(self.helper, self.number, 'viewer.inspect', dict(request['target'], uid=str(os.getuid()), viewer_id=request['viewer']))
        self.owner = pool.Pool(self.folder, observe, config=self.info['config'])
        await self.owner.start()
        self.terminals = []
        self.tmux('respawn-pane', '-k', '-t', '$0:', '/bin/sh')
        self.pane_pid = self.tmux('display-message', '-p', '-t', '$0:', '#{pane_pid}').strip()
        return self

    def tmux(self, *args):
        return subprocess.check_output(['/opt/homebrew/bin/tmux', '-L', self.info['socket'], *args],
            env={k:v for k,v in os.environ.items() if k not in ('TMUX','TMUX_PANE','TMUX_TMPDIR')})

    def request(self, priority='batch'):
        return dict(route='holy-p1-lab', target=self.target, viewer=str(uuid.uuid4()), priority=priority)

    async def terminal(self):
        terminal = await Terminal().start(self.owner, self.request()); self.terminals.append(terminal)
        return terminal

    async def close(self):
        self.owner.accepting = False
        for terminal in self.terminals: await terminal.close()
        await asyncio.sleep(.1)
        self.helper.close()
        # The test may deliberately retain an unknown lease. Cleanup only its
        # lab children after verifying the production owner did not retire them.
        for master in list(self.owner.masters):
            if master.process.returncode is None: master.process.terminate()
            await master.process.wait()
        self.owner.server.close(); await self.owner.server.wait_closed()
        self.owner.scheduler.cancel(); self.owner.janitor.cancel()
        await asyncio.gather(self.owner.scheduler, self.owner.janitor, return_exceptions=True)
        self.fixture.stdin.write(b'stop\n'); await self.fixture.stdin.drain()
        await asyncio.wait_for(self.fixture.communicate(), 10)


class PanePoolTests(unittest.IsolatedAsyncioTestCase):
    async def test_ssh_lab_owns_remote_home_and_startup_environment(self):
        lab = await Lab().start(3)
        try:
            process = await asyncio.create_subprocess_exec(
                '/usr/bin/ssh', '-F', lab.info['config'], 'holy-p1-lab',
                '/usr/bin/python3', '-c', shlex.quote(
                    'import os; print("\\n".join(os.environ[key] for key in '
                    '("HOME", "ZDOTDIR", "XDG_STATE_HOME", "AGENT_DO_HOME")))'),
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
            stdout, stderr = await asyncio.wait_for(process.communicate(), 10)
            self.assertEqual(process.returncode, 0, stderr.decode())
            home = lab.info['folder']
            self.assertEqual(stdout.decode().splitlines(),
                             [home, home, home + '/.local/state', home + '/.agent-do'])
            self.assertIn('PermitUserRC no', (Path(home) / 'sshd_config').read_text())
        finally:
            await lab.close()

    async def test_diagnostic_write_failure_does_not_stop_admission(self):
        folder = ROOT / '.dev' / ('p5-' + uuid.uuid4().hex[:10])
        folder.mkdir(mode=0o700)
        async def unused(_):
            raise AssertionError('scheduler-only fixture must not open SSH')
        owner = pool.Pool(folder, unused)
        (folder / 'status.new').mkdir()
        scheduler = asyncio.create_task(owner.schedule())
        owner.supervise(scheduler, 'scheduler')
        try:
            for route in ('first', 'second'):
                await asyncio.wait_for(owner.permit(dict(route=route, viewer=route, priority='user')), 2)
            self.assertFalse(scheduler.done())
            self.assertEqual(owner.status_error, 'IsADirectoryError')
            self.assertEqual(owner.opening, 2)
            (folder / 'status.new').rename(folder / 'diagnostic-fault-directory')
            owner.record('diagnostics_recovered')
            self.assertIsNone(owner.status_error)
            self.assertTrue((folder / 'status.json').is_file())
            for route in ('first', 'second'): owner.release_permit(route)
        finally:
            owner.accepting = False
            scheduler.cancel()
            await asyncio.gather(scheduler, return_exceptions=True)

    async def test_background_task_failure_rejects_waiters_with_a_named_error(self):
        folder = ROOT / '.dev' / ('p5-' + uuid.uuid4().hex[:10])
        folder.mkdir(mode=0o700)
        events = []
        async def unused(_): return {}
        owner = pool.Pool(folder, unused, notify=events.append)
        scheduler = asyncio.create_task(owner.schedule())
        owner.supervise(scheduler, 'scheduler')
        for index in range(pool.OPENINGS):
            await owner.permit(dict(route='same', viewer='held-'+str(index), priority='user'))
        waiting = asyncio.create_task(owner.permit(dict(route='same', viewer='second', priority='user')))
        await asyncio.sleep(0)
        self.assertFalse(waiting.done())
        scheduler.cancel()
        with self.assertRaisesRegex(pool.PoolError, 'scheduler_stopped'):
            await asyncio.wait_for(waiting, 2)
        self.assertFalse(owner.accepting)
        self.assertIn({'owner_failed': 'scheduler_stopped'}, events)
        self.assertEqual(owner.queue, [])
        for _ in range(pool.OPENINGS): owner.release_permit('same')
        await asyncio.gather(scheduler, return_exceptions=True)

    async def test_real_limits_one_and_ten_allocate_release_and_preserve_io(self):
        receipts = []
        for cap, count in ((1, 3), (10, 12)):
            lab = await Lab().start(cap)
            start = time.monotonic()
            try:
                terminals = await asyncio.gather(*(lab.terminal() for _ in range(count)))
                await until(lambda: lab.owner.counts['attached'] == count)
                attachment_seconds = time.monotonic() - start
                self.assertEqual(lab.owner.counts['masters_started'], 3 if cap == 1 else 2)
                self.assertEqual(lab.owner.counts['channel_rejections'], 2 if cap == 1 else 1)
                self.assertEqual(lab.owner.max_opening, min(count, pool.OPENINGS))
                self.assertEqual(sum(len(master.leases) for master in lab.owner.masters), count)
                self.assertEqual(lab.tmux('display-message', '-p', '-t', '$0:', '#{pane_pid}').strip(), lab.pane_pid)
                for master in lab.owner.masters:
                    channels, _ = await lab.owner.channels(master)
                    self.assertEqual(len(channels), len(master.leases))
                os.write(terminals[0].fd, b"printf '%s%s\\n' P5_INPUT _WORKS\r")
                await until(lambda: b'P5_INPUT_WORKS' in terminals[0].output)
                # Input-generated signal crosses the real SSH PTY. The shell
                # becomes responsive after Ctrl-C terminates its foreground job.
                os.write(terminals[0].fd, b'sleep 30\r')
                await asyncio.sleep(.1)
                os.write(terminals[0].fd, b'\x03')
                os.write(terminals[0].fd, b"printf '%s%s\\n' P5_SIGNAL _WORKS\r")
                await until(lambda: b'P5_SIGNAL_WORKS' in terminals[0].output)
                # Observe exact client size, independent of other clients' min.
                fcntl.ioctl(terminals[0].fd, termios.TIOCSWINSZ, struct.pack('HHHH', 43, 121, 0, 0))
                terminals[0].process.send_signal(signal.SIGWINCH)
                await until(lambda: b'121|43' in lab.tmux('list-clients', '-F', '#{client_width}|#{client_height}'))
                baselines = dict(attachment_seconds=attachment_seconds, through_io_check_seconds=time.monotonic()-start,
                    local_pty_pairs=count, master_fds=[], master_open_file_entries=[], master_rss_kib=[],
                    passenger_count=count, passenger_rss_kib=[])
                for terminal in terminals:
                    baselines['passenger_rss_kib'].append(int(subprocess.check_output(['/bin/ps','-o','rss=','-p',str(terminal.process.pid)]).strip()))
                for master in lab.owner.masters:
                    output = subprocess.check_output(['/usr/sbin/lsof','-a','-p',str(master.process.pid),'-Ff'],stderr=subprocess.DEVNULL)
                    baselines['master_fds'].append(sum(line.startswith(b'f') and line[1:].isdigit() for line in output.splitlines()))
                    baselines['master_open_file_entries'].append(sum(line.startswith(b'f') for line in output.splitlines()))
                    baselines['master_rss_kib'].append(int(subprocess.check_output(['/bin/ps','-o','rss=','-p',str(master.process.pid)]).strip()))
                for terminal in reversed(terminals): self.assertEqual(await terminal.detach(), 0)
                await until(lambda: not lab.owner.masters)
                self.assertEqual(lab.owner.counts['spawned'], lab.owner.counts['reaped'])
                self.assertEqual(lab.owner.counts['spawned'], lab.owner.counts['released'])
                self.assertEqual(lab.owner.counts['masters_started'], lab.owner.counts['masters_reaped'])
                self.assertEqual(lab.owner.counts['uncertain'], 0)
                # Repeated release starts a fresh owned generation, no old socket reuse.
                later = await lab.terminal()
                await until(lambda: lab.owner.counts['attached'] == count + 1)
                self.assertEqual(await later.detach(), 0)
                await until(lambda: not lab.owner.masters)
                receipts.append(dict(max_sessions=cap, attachments=count+1, baselines=baselines, counts=dict(lab.owner.counts), status=str(lab.folder/'status.json')))
            finally: await lab.close()
        folder=ROOT/'.dev/host-link-p5'; folder.mkdir(parents=True,exist_ok=True)
        (folder/('pool-real-'+str(sys.version_info.major)+'.'+str(sys.version_info.minor)+'.json')).write_text(json.dumps(receipts,indent=2)+'\n')

    async def test_fresh_rejection_breaks_the_queued_wave_without_touching_existing_pane(self):
        lab = await Lab().start(1)
        try:
            original = await lab.terminal()
            await until(lambda: lab.owner.counts['attached'] == 1)
            first_pid = lab.owner.masters[0].process.pid
            config = Path(lab.info['folder'])/'sshd_config'
            config.write_text(config.read_text().replace('MaxSessions 1', 'MaxSessions 0'))
            os.kill(lab.info['server_pid'], signal.SIGHUP)  # Only the fixture listener.
            await asyncio.sleep(.2)
            failures = await asyncio.gather(*(lab.terminal() for _ in range(6)))
            await asyncio.gather(*(asyncio.wait_for(t.process.wait(), 15) for t in failures))
            self.assertTrue(all(t.process.returncode == 255 for t in failures))
            self.assertEqual(lab.owner.counts['masters_started'], 2)
            self.assertEqual(lab.owner.counts['channel_rejections'], 2)
            self.assertEqual(lab.owner.circuits['holy-p1-lab']['reason'], 'fresh_master_channel_rejected')
            self.assertEqual(lab.owner.masters[0].process.pid, first_pid)
            self.assertIsNone(lab.owner.masters[0].process.returncode)
            os.write(original.fd, b"printf '%s%s\\n' STILL _HERE\r")
            await until(lambda: b'STILL_HERE' in original.output)
            self.assertEqual(await original.detach(), 0)
            await until(lambda: not lab.owner.masters)
            self.assertEqual(lab.owner.counts['spawned'], lab.owner.counts['released'])
        finally: await lab.close()

    async def test_hidden_feedback_keeps_lease_unknown_and_master_alive(self):
        lab = await Lab().start(1)
        try:
            reader, writer = await asyncio.open_unix_connection(str(lab.folder/'pool.sock'))
            await pool.send(writer, lab.request())
            self.assertEqual((await pool.receive(reader))['action'], 'launch')
            writer.close(); await writer.wait_closed()
            await until(lambda: lab.owner.counts['uncertain'] == 1)
            await asyncio.sleep(.2)
            self.assertEqual(len(lab.owner.masters), 1)
            self.assertIsNone(lab.owner.masters[0].process.returncode)
            self.assertEqual(len(lab.owner.masters[0].leases), 1)
            self.assertEqual(lab.owner.counts['released'], 0)
        finally: await lab.close()

    async def test_unaccounted_channel_fences_its_owner_without_retiring_busy_master(self):
        lab = await Lab().start(10)
        extra = None
        try:
            terminal = await lab.terminal()
            await until(lambda: lab.owner.counts['attached'] == 1)
            master = lab.owner.masters[0]
            extra = await asyncio.create_subprocess_exec('/usr/bin/ssh', *lab.owner.options(master.path),
                '-o', 'ControlMaster=no', '-o', 'ProxyCommand=/usr/bin/false', 'holy-p1-lab', 'sleep 2',
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            await asyncio.sleep(.1)
            channels, _ = await lab.owner.channels(master)
            self.assertEqual(len(channels), 2)
            self.assertEqual(master.state, 'suspect')
            self.assertEqual(len(master.unaccounted_channels), 1)
            self.assertEqual(lab.owner.circuits['holy-p1-lab']['reason'], 'unaccounted_channels')
            self.assertIsNone(master.process.returncode)
            self.assertEqual(await terminal.detach(), 0)
            await asyncio.sleep(.2)
            self.assertIsNone(master.process.returncode)
            await extra.wait()
            await until(lambda: not lab.owner.masters)
        finally:
            if extra and extra.returncode is None: extra.terminate(); await extra.wait()
            await lab.close()

    async def test_distinct_routes_have_bounded_parallel_opens(self):
        lab = await Lab().start(1)
        try:
            config = Path(lab.info['config'])
            config.write_text(config.read_text().replace('Host holy-p1-lab', 'Host holy-p1-lab ' + ' '.join('route-'+str(i) for i in range(5))))
            async def open_route(index):
                request = lab.request(); request['route'] = 'route-'+str(index)
                terminal = await Terminal().start(lab.owner, request)
                lab.terminals.append(terminal)
                return terminal
            terminals = await asyncio.gather(*(open_route(i) for i in range(5)))
            await until(lambda: lab.owner.counts['attached'] == 5)
            self.assertEqual(lab.owner.max_opening, min(5, pool.OPENINGS))
            self.assertEqual(lab.owner.counts['masters_started'], 5)
            for terminal in terminals: self.assertEqual(await terminal.detach(), 0)
            await until(lambda: not lab.owner.masters)
        finally: await lab.close()

    async def test_unsupported_client_never_opens_a_master_or_uses_fallback(self):
        folder = ROOT/'.dev'/('p5-'+uuid.uuid4().hex[:10]); folder.mkdir(mode=0o700)
        async def never(_): raise AssertionError('unsupported version reached remote')
        owner = pool.Pool(folder, never, ssh='/usr/bin/false')
        with self.assertRaisesRegex(pool.PoolError, 'ssh_feedback_version_unsupported'):
            await owner.start()
        self.assertFalse((folder/'pool.sock').exists())
        self.assertEqual(owner.counts['masters_started'], 0)

    async def test_priority_is_fair_and_queue_is_not_a_total_pane_limit(self):
        folder = ROOT/'.dev'/('p5-'+uuid.uuid4().hex[:10]); folder.mkdir(mode=0o700)
        async def no_observation(_): raise AssertionError('scheduler-only test')
        owner = pool.Pool(folder, no_observation)
        scheduler = asyncio.create_task(owner.schedule())
        try:
            # 1001 retained requests are a scheduler workload, not certification.
            requests = [dict(route='same', viewer=str(i), priority='batch') for i in range(1001)]
            futures = [asyncio.create_task(owner.permit(r)) for r in requests]
            user = asyncio.create_task(owner.permit(dict(route='same',viewer='click',priority='user')))
            await until(lambda: user.done())
            self.assertEqual(sum(f.done() for f in futures), pool.OPENINGS - 1)
            owner.release_permit('same')
            for index in range(1001):
                admitted = min(1001, index + pool.OPENINGS)
                await until(lambda: sum(f.done() for f in futures) == admitted)
                self.assertTrue(all(f.done() for f in futures[:admitted]))
                self.assertLessEqual(owner.opening, pool.OPENINGS)
                owner.release_permit('same')
            self.assertEqual(owner.max_opening, pool.OPENINGS)
        finally:
            scheduler.cancel(); await asyncio.gather(scheduler,return_exceptions=True)


class FeedbackTests(unittest.TestCase):
    def test_established_pane_keepalive_contract_is_preserved(self):
        self.assertEqual((pool.ALIVE_INTERVAL, pool.ALIVE_COUNT, pool.CONNECT_SECONDS), (15, 4, 8))


    def test_only_exact_supported_feedback_can_authorize_retry(self):
        feedback=pool.Feedback()
        self.assertIsNone(feedback.line('Session open refused by peer'))
        self.assertFalse(feedback.rejected)
        self.assertIsNone(feedback.line('mux_client_request_session: session request failed: Session open refused by peer'))
        self.assertTrue(feedback.rejected)
        with self.assertRaises(pool.PoolError): feedback.line('debug1: mux_client_request_session: master session id: 2')
        for raw in ('', 'The following connections are open:\n  unknown', 'The following connections are open:\n  #2 forwarded-tcpip (t4 [session] arbitrary)'):
            with self.assertRaises(pool.PoolError): pool.parse_channels(raw)
