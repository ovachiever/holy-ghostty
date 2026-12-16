"""Synthetic process and state-machine coverage. No auth reads or model turns."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from always_terminal_reload import AlwaysTerminalReload
from native_fixture_transport import Terminal
from native_runtime_probe import ProbeError, isolated_environment
from signed_native_fixture import signed_fixture


class AlwaysTerminalReloadTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="holy-reload-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.environment = isolated_environment(self.root)
        self.terminal = Terminal()
        self.addCleanup(self.terminal.close)
        self.argv = [sys.executable,"-c","import time; time.sleep(30)"]
        self.child = self.terminal.start(self.argv,self.root,self.environment)
        self.gate = AlwaysTerminalReload(self.terminal,self.argv,self.root,self.environment,
                                         self.root/"pending.json")
        self.gate.bind(self.child,"conversation-one")
        self.gate.enqueue("correction-one","Revise and resubmit")

    def ready(self):
        self.gate.lifecycle(self.child,"conversation-one",fully_idle=True)
        self.gate.input_state(focused=False,draft=False)

    def test_unknown_working_focus_and_draft_all_hold_without_signals(self):
        for idle,focused,draft in [(None,False,False),(False,False,False),
                                   (True,None,False),(True,True,False),
                                   (True,False,None),(True,False,True)]:
            self.gate.lifecycle(self.child,"conversation-one",fully_idle=idle)
            self.gate.input_state(focused=focused,draft=draft)
            self.assertEqual(self.gate.dispatch("correction-one"),"queued")
            self.assertIsNone(self.child.poll())
            self.assertEqual(len(self.terminal.children),1)

    def test_reload_keeps_pty_and_exact_conversation_and_reaps_old_child(self):
        self.ready()
        identity=(self.terminal.master,self.terminal.slave)
        self.assertEqual(self.gate.dispatch("correction-one"),"dispatching")
        self.assertIsNotNone(self.child.returncode)
        self.assertEqual(identity,(self.terminal.master,self.terminal.slave))
        self.assertEqual(self.terminal.process.args,self.argv+[
            "--conversation","conversation-one","-i","Revise and resubmit"])
        self.assertIsNone(self.terminal.process.poll())

    def test_completed_request_is_never_replayed(self):
        self.ready()
        self.gate.dispatch("correction-one")
        child = self.terminal.process
        self.gate.bind(child,"conversation-one")
        self.gate.lifecycle(child,"conversation-one",fully_idle=True)
        self.gate.acknowledge("correction-one",child,"conversation-one")
        recovered = AlwaysTerminalReload(self.terminal,self.argv,self.root,self.environment,
                                         self.root/"pending.json")
        self.assertEqual(recovered.dispatch("correction-one"),"completed")
        self.assertEqual(len(self.terminal.children),2)

    def test_crash_after_dispatch_mark_is_unknown_and_never_retried(self):
        self.ready()
        with patch.object(self.terminal,"start",side_effect=OSError("synthetic launch failure")):
            with self.assertRaises(OSError):self.gate.dispatch("correction-one")
        recovered = AlwaysTerminalReload(self.terminal,self.argv,self.root,self.environment,
                                         self.root/"pending.json")
        self.assertEqual(recovered.dispatch("correction-one"),"dispatching")
        self.assertEqual(len(self.terminal.children),1)

    def test_queued_request_survives_restart_but_needs_new_evidence(self):
        self.ready()
        recovered = AlwaysTerminalReload(self.terminal,self.argv,self.root,self.environment,
                                         self.root/"pending.json")
        self.assertEqual(recovered.dispatch("correction-one"),"queued")
        self.assertIsNone(self.child.poll())

    def test_stale_generation_cannot_acknowledge_new_child(self):
        self.ready()
        self.gate.dispatch("correction-one")
        with self.assertRaises(ProbeError):
            self.gate.lifecycle(self.child,"conversation-one",fully_idle=True)
        with self.assertRaises(ProbeError):
            self.gate.acknowledge("correction-one",self.child,"conversation-one")
        with self.assertRaises(ProbeError):
            self.gate.bind(self.terminal.process,"different-conversation")

    def test_request_identity_cannot_be_reused_for_new_content(self):
        with self.assertRaises(ProbeError):
            self.gate.enqueue("correction-one","Other work")

    def test_second_writer_is_refused(self):
        with self.assertRaises(ProbeError):
            self.terminal.start(self.argv,self.root,self.environment)

    def test_stop_leaves_unrelated_owned_fixture_sibling_alive(self):
        sibling=subprocess.Popen(self.argv,cwd=self.root,env=self.environment)
        try:
            self.ready()
            self.gate.dispatch("correction-one")
            self.assertIsNone(sibling.poll())
        finally:
            sibling.terminate()
            sibling.wait(timeout=5)

    def test_acp_is_not_a_terminal_reload_base(self):
        with self.assertRaises(ProbeError):
            AlwaysTerminalReload(self.terminal,["agy","acp"],self.root,self.environment,
                                 self.root/"other.json")


class SignedFixtureTests(unittest.TestCase):
    def test_keychain_link_cleanup_preserves_source_on_exception(self):
        with tempfile.TemporaryDirectory(prefix="holy-fake-keychain-") as source:
            keychains = Path(source) / "Library/Keychains"
            keychains.mkdir(parents=True)
            sentinel = keychains / "login.keychain-db"
            sentinel.write_text("synthetic keychain sentinel")
            with self.assertRaisesRegex(RuntimeError, "fixture error"):
                with signed_fixture("antigravity", source) as (root, environment):
                    link = Path(environment["HOME"]) / "Library/Keychains"
                    self.assertTrue(link.is_symlink())
                    self.assertEqual(link.resolve(), keychains.resolve())
                    self.assertFalse((Path(environment["HOME"]) / ".gemini").exists())
                    raise RuntimeError("fixture error")
            self.assertFalse(root.exists())
            self.assertEqual(sentinel.read_text(), "synthetic keychain sentinel")

    def test_only_subscription_fields_are_copied_and_cleanup_survives_exception(self):
        with tempfile.TemporaryDirectory(prefix="holy-fake-auth-") as source:
            directory=Path(source)/".codex"
            directory.mkdir()
            (directory/"auth.json").write_text(json.dumps({"tokens":{"access_token":"synthetic"},
                "auth_mode":"chatgpt","OPENAI_API_KEY":"must-not-copy","unexpected":"foreign"}))
            with self.assertRaisesRegex(RuntimeError,"fixture error"):
                with signed_fixture("codex",source) as (root,environment):
                    copied=json.loads((Path(environment["CODEX_HOME"])/"auth.json").read_text())
                    self.assertEqual(set(copied),{"tokens","auth_mode"})
                    self.assertEqual((Path(environment["CODEX_HOME"])/"auth.json").stat().st_mode & 0o777,0o600)
                    raise RuntimeError("fixture error")
            self.assertFalse(root.exists())


if __name__ == "__main__":
    unittest.main()
