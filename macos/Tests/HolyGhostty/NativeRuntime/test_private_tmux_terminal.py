"""Real private tmux transport tests using synthetic children, never models."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from native_runtime_probe import ProbeError, isolated_environment
from private_tmux_terminal import PrivateTmuxTerminal
from native_worker_fixture import NativeWorker, exact_fixture_command


class PrivatePaneTests(unittest.TestCase):
    def test_owned_child_reaped_and_cached_status_survives_server_close(self):
        with tempfile.TemporaryDirectory(prefix='holy-pane-regression-') as folder:
            root=Path(folder).resolve();env=isolated_environment(root)
            terminal=PrivateTmuxTerminal(root,env)
            try:
                child=terminal.start([sys.executable,'-c','import time; time.sleep(30)'],root,env)
                self.assertIsNone(child.poll())
                worker=NativeWorker.__new__(NativeWorker)
                worker.terminal=terminal;worker.workspace=root;worker.env=env
                receipt=worker.reconnect_viewer()
                self.assertEqual(receipt['pane'],terminal.pane_id)
                self.assertTrue(receipt['client_registered'])
                self.assertIsNone(child.poll())
                self.assertEqual(terminal.run('list-clients').strip(),'')
                with self.assertRaises(ProbeError):terminal.start(['false'],root,env)
            finally:terminal.close()
            self.assertIsNotNone(child.poll())
            self.assertIsNotNone(terminal.server.returncode)
            self.assertFalse(terminal.socket.exists())

    def test_wrapper_refuses_to_signal_unowned_pid(self):
        with tempfile.TemporaryDirectory(prefix='holy-pane-owner-') as folder:
            root=Path(folder).resolve();env=isolated_environment(root)
            sibling=subprocess.Popen([sys.executable,'-c','import time; time.sleep(30)'],env=env)
            terminal=PrivateTmuxTerminal(root,env)
            try:
                with self.assertRaises(ProbeError):terminal.call('terminate',pid=sibling.pid)
                self.assertIsNone(sibling.poll())
            finally:
                terminal.close();sibling.terminate();sibling.wait(timeout=5)

    def test_unbound_worker_cannot_deliver_any_assignment(self):
        self.assertTrue(exact_fixture_command("/bin/zsh -lc 'python fixture.py 1'",'python fixture.py 1'))
        self.assertFalse(exact_fixture_command("/bin/zsh -lc 'python fixture.py 1; echo extra'",'python fixture.py 1'))
        self.assertFalse(exact_fixture_command("/bin/zsh -lc 'python fixture.py 1' ignored",'python fixture.py 1'))
        worker=NativeWorker.__new__(NativeWorker)
        worker.admitted_row=None
        with self.assertRaisesRegex(ProbeError,'before durable roster admission'):worker.turn(1)
