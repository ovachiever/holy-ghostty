"""Bridge transaction faults execute only in private fixture HOME directories."""
import json
import fcntl
import os
from pathlib import Path
import tempfile
import unittest
import uuid

from test_agent import AgentProcess, agent, helper_source
from test_operations import operation_result, operation_start


def manifest(home):
    helper = str(Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh")
    quote = "'" + helper.replace("'", "'\"'\"'") + "'"
    return {"protocolVersion": 1, "generationVersion": 1, "lifecycleValues": ["idle"],
        "helper": {"relativePath": ".local/share/holy-ghostty/agent-state-hook.sh", "mode": 0o700,
                   "content": "#!/bin/sh\n# fixture v1\nexit 0\n", "ownershipMarkerPrefix": "# fixture v"},
        "hookDocuments": [{"source": "claude", "relativePath": ".claude/settings.json", "manualTrust": False,
            "desiredRoot": {"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": quote + " claude idle fixture"}]}]}}}],
        "guardedTextDocuments": [], "exactFiles": [{"relativePath": ".local/share/holy-ghostty/fixture-adapter.py",
            "mode": 0o600, "content": "# fixture v1\n", "ownershipMarkerPrefix": "# fixture v", "ownershipMarkerLine": 0,
            "acceptPriorGeneration": False}]}


def request(helper, home, action="install"):
    identity = operation_result(helper, 1, "bridge.home", {})
    args = {"expected_home": identity["home"], "uid": identity["uid"], "host_boot_id": identity["host_boot_id"]}
    if action != "inspect":
        args["action_id"] = str(uuid.uuid4())
    body = json.dumps({"action": action, "expectedHome": identity["home"], "manifest": manifest(identity["home"])}).encode()
    return args, body


def source_with_fault(code):
    original = agent.BRIDGE_PROGRAM
    changed = original.replace('            restore(entry["path"], after)', '            restore(entry["path"], after)\n' + code)
    assert changed != original
    source = helper_source()
    assert source.count(repr(original).encode()) == 1
    return source.replace(repr(original).encode(), repr(changed).encode())


class BridgeTests(unittest.TestCase):
    def test_install_replay_remove_preserve_foreign_configuration_and_permissions(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-") as home:
            config = Path(home) / ".claude/settings.json"
            config.parent.mkdir()
            original = {"secret": "fixture-private-value", "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "echo foreign"}]}]}}
            config.write_text(json.dumps(original))
            config.chmod(0o640)
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                args, body = request(helper, home)
                identity = str(uuid.uuid4())
                first = operation_result(helper, 2, "bridge.install", args, operation_id=identity, order=1, body=body)
                self.assertEqual(json.loads(first["stdout"])["state"], "installed", first)
                self.assertNotIn(original["secret"], first["stdout"])
                again = operation_result(helper, 3, "bridge.install", args, operation_id=identity, order=1, body=body)
                self.assertEqual(first, again)
                self.assertEqual(config.stat().st_mode & 0o777, 0o640)
                self.assertEqual(len(json.loads(config.read_text())["hooks"]["SessionStart"]), 2)
                ledger = json.loads((Path(home) / ".holy-host-link/bridge-transaction.json").read_text())
                self.assertEqual(ledger["state"], "committed")
                self.assertEqual(ledger["entries"], [])  # Backups retire once a terminal receipt is durable.
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(helper, 4, "bridge.install", args, operation_id=identity, order=1, body=body + b" ")
                self.assertEqual(conflict.exception.code, "conflict")
                remove = json.loads(body)
                remove["action"] = "remove"
                reply = operation_result(helper, 5, "bridge.remove", dict(args, action_id=str(uuid.uuid4())),
                    operation_id=str(uuid.uuid4()), order=2, body=json.dumps(remove).encode())
                self.assertEqual(json.loads(reply["stdout"])["state"], "not-installed", reply)
                self.assertEqual(json.loads(config.read_text()), original)
                self.assertFalse((Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh").exists())
            finally:
                helper.close()

    def test_killed_transaction_recovers_from_durable_backups_after_helper_restart(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-crash-") as home:
            config = Path(home) / ".claude/settings.json"
            config.parent.mkdir()
            original = b'{"secret":"fixture-rollback-secret"}\n'
            config.write_bytes(original)
            identity = str(uuid.uuid4())
            helper = AgentProcess(environment=dict(os.environ, HOME=home), source=source_with_fault('            if index == 2: os.kill(os.getpid(), 9)'))
            try:
                args, body = request(helper, home)
                with self.assertRaises(agent.LinkError) as interrupted:
                    operation_result(helper, 2, "bridge.install", args, operation_id=identity, order=1, body=body)
                self.assertEqual(interrupted.exception.code, "outcome_unknown")
                ledger_path = Path(home) / ".holy-host-link/bridge-transaction.json"
                self.assertEqual(json.loads(ledger_path.read_text())["state"], "prepared")
            finally:
                helper.close()
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                repaired = operation_result(helper, 1, "mutation.reconcile", dict(args, original_op="bridge.install", original_operation_id=identity), body=body)
                self.assertEqual(repaired["status"], "not_applied")
                self.assertEqual(config.read_bytes(), original)
                self.assertFalse((Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh").exists())
                self.assertEqual(json.loads(ledger_path.read_text())["state"], "rolled_back")
                next_result = operation_result(helper, 2, "bridge.install", dict(args, action_id=str(uuid.uuid4())),
                    operation_id=str(uuid.uuid4()), order=2, body=body)
                self.assertEqual(json.loads(next_result["stdout"])["state"], "installed")
            finally:
                helper.close()

    def test_lost_completion_reply_proves_the_committed_result_without_reapplying(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-reply-") as home:
            identity = str(uuid.uuid4())
            helper = AgentProcess(environment=dict(os.environ, HOME=home), source=source_with_fault('            if index == 3: os.kill(os.getpid(), 9)'))
            try:
                args, body = request(helper, home)
                with self.assertRaises(agent.LinkError) as interrupted:
                    operation_result(helper, 2, "bridge.install", args, operation_id=identity, order=1, body=body)
                self.assertEqual(interrupted.exception.code, "outcome_unknown")
            finally:
                helper.close()
            config = Path(home) / ".claude/settings.json"
            committed_bytes = config.read_bytes()
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                result = operation_result(helper, 1, "mutation.reconcile", dict(args, original_op="bridge.install", original_operation_id=identity), body=body)
                self.assertEqual(result["status"], "applied")
                self.assertEqual(config.read_bytes(), committed_bytes)
                self.assertEqual(len(json.loads(config.read_text())["hooks"]["SessionStart"]), 1)
                ledger = json.loads((Path(home) / ".holy-host-link/bridge-transaction.json").read_text())
                self.assertEqual(ledger["state"], "committed")
                self.assertEqual(ledger["entries"], [])
            finally:
                helper.close()

    def test_blocked_transaction_cancels_reaps_and_keeps_read_operations_available(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-cancel-") as home:
            folder = Path(home) / ".holy-host-link"
            folder.mkdir(mode=0o700)
            descriptor = os.open(folder / "bridge.lock", os.O_CREAT | os.O_RDWR, 0o600)
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                args, body = request(helper, home)
                operation_start(helper, 2, "bridge.install", args, budget=10000, operation_id=str(uuid.uuid4()), order=1, body=body)
                while True:
                    frame, _ = helper.frame()
                    if frame.get("children", {}).get("live") == "1":
                        break
                result = operation_result(helper, 3, "worker.preflight", {"directory": home})
                self.assertEqual(result["exists"], "true")
                helper.send("cancel", request_id="2")
                while True:
                    frame, _ = helper.frame()
                    if frame.get("request_id") == "2" and frame["kind"] == "error":
                        self.assertEqual(frame["code"], "outcome_unknown")
                        break
                while True:
                    frame, _ = helper.frame()
                    if "children" in frame:
                        self.assertEqual(frame["children"]["live"], "0")
                        self.assertEqual(frame["children"]["started"], frame["children"]["reaped"])
                        break
                self.assertFalse((folder / "bridge-transaction.json").exists())
                self.assertFalse((Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh").exists())
            finally:
                helper.close()
                os.close(descriptor)

    def test_interrupted_recovery_does_not_overwrite_a_later_foreign_edit(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-conflict-") as home:
            config = Path(home) / ".claude/settings.json"
            config.parent.mkdir()
            config.write_text('{"foreign":"before"}')
            identity = str(uuid.uuid4())
            helper = AgentProcess(environment=dict(os.environ, HOME=home), source=source_with_fault('            if index == 2: os.kill(os.getpid(), 9)'))
            try:
                args, body = request(helper, home)
                with self.assertRaises(agent.LinkError):
                    operation_result(helper, 2, "bridge.install", args, operation_id=identity, order=1, body=body)
            finally:
                helper.close()
            later = b'{"foreign":"later-edit"}'
            config.write_bytes(later)
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                with self.assertRaises(agent.LinkError) as unresolved:
                    operation_result(helper, 1, "mutation.reconcile", dict(args, original_op="bridge.install", original_operation_id=identity), body=body)
                self.assertEqual(unresolved.exception.code, "outcome_unknown")
                self.assertEqual(config.read_bytes(), later)
                ledger = json.loads((Path(home) / ".holy-host-link/bridge-transaction.json").read_text())
                self.assertEqual(ledger["state"], "prepared")
                self.assertTrue(ledger["entries"])
                read = operation_result(helper, 2, "worker.preflight", {"directory": home})
                self.assertEqual(read["exists"], "true")
            finally:
                helper.close()
