import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import unittest
import uuid
from unittest.mock import patch

from test_agent import agent, AGENT, AgentProcess, TmuxFixture
from test_operations import operation_result, operation_start


class CleanupTests(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory(prefix="holy-cleanup-")
        self.environment = patch.dict(os.environ, HOME=self.home.name)
        self.environment.start()
        self.addCleanup(self.home.cleanup)
        self.addCleanup(self.environment.stop)
        self.boot = agent.boot_identity(agent.Children())
        self.blocks = agent.CleanupBlocks(self.boot)
        self.children = agent.Children()
        self.children.boot = self.boot

    def marker(self, pid="99999999", start="darwin:1:000001", scope="fixture", legacy=False):
        record = {"boot": self.boot, "unresolved_child_pid": str(pid)}
        if not legacy:
            record.update(process_start=start, pgid=str(pid), socket=scope)
        with agent.private_state_directory() as directory:
            name = "cleanup-blocked-" + self.boot + ("" if legacy else "-" + uuid.uuid4().hex)
            descriptor = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory)
            with os.fdopen(descriptor, "wb") as stream:
                stream.write(agent.encode(record))
        return Path(self.home.name) / ".holy-host-link" / name

    def journal(self):
        return [json.loads(line) for line in (Path(self.home.name) / ".holy-host-link/cleanup-journal.jsonl").read_text().splitlines()]

    def child(self):
        process = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"], start_new_session=True)
        def close():
            if process.poll() is None:
                process.kill()
            process.wait()
        self.addCleanup(close)
        return process

    def test_dead_marker_clears_on_admission_and_mutation_executes(self):
        marker = self.marker()
        self.children.require_mutation("fixture")
        output = bytearray()
        self.children.run([sys.executable, "-c", "print('mutated')"], threading.Event(), 5, output.extend)
        self.assertEqual(output, b"mutated\n")
        self.assertFalse(marker.exists())
        self.assertEqual(self.journal()[-1]["actor"], "automatic")
        self.assertEqual(self.journal()[-1]["reason"], "gone")

    def test_live_matching_start_blocks_only_its_socket_across_helper_replacement(self):
        process = self.child()
        identity = agent.cleanup_process(process.pid)
        self.assertEqual(identity["state"], "alive")
        self.assertTrue(identity["start"])
        self.children.block_mutations(process.pid, identity["start"], "fixture")
        self.children = agent.Children(); self.children.boot = self.boot
        self.children.require_mutation("other")
        self.children.require_mutation()  # Non-socket operations remain available.
        with self.assertRaises(agent.LinkError) as error:
            self.children.require_mutation("fixture")
        self.assertEqual(error.exception.code, "mutation_cleanup_unresolved")
        evidence = error.exception.evidence
        for expected in (agent.socket.gethostname(), "cleanup-blocked-", str(process.pid), identity["start"], "group", "fixture", "Hosts > Cleanup Blocks > Unlock"):
            self.assertIn(expected, evidence)
        self.assertNotIn("Reattach", evidence)
        row = self.blocks.status()[0]
        self.assertEqual(row["pgid"], str(process.pid))

    def test_file_backed_refusal_prints_existing_quoted_command_that_executes(self):
        process = self.child()
        marker = self.marker(process.pid, agent.cleanup_process(process.pid)["start"])
        directory = Path(self.home.name) / "helper's directory"
        directory.mkdir()
        source = directory / AGENT.name
        shutil.copyfile(AGENT, source)
        shutil.copyfile(AGENT.with_name("holy_host_identity.py"), directory / "holy_host_identity.py")
        with patch.object(agent, "__file__", str(source), create=True):
            with self.assertRaises(agent.LinkError) as error:
                self.children.require_mutation("fixture")
        evidence = error.exception.evidence
        command = evidence.split("run on this host:\n", 1)[1].split("\n", 1)[0]
        arguments = shlex.split(command)
        self.assertEqual(arguments[2:], ["cleanup", "status"])
        for path in arguments[:2]:
            self.assertTrue(Path(path).is_absolute(), path)
            self.assertTrue(Path(path).is_file(), path)
        # Exercise the printed shell quoting, including spaces and an apostrophe,
        # from a directory that cannot resolve a checkout-relative script path.
        result = subprocess.run(command, shell=True, cwd=self.home.name, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)[0]["marker"], marker.name)
        self.assertIn("cleanup unlock", evidence)

    def test_missing_helper_file_does_not_offer_a_nonexistent_command(self):
        process = self.child()
        self.marker(process.pid, agent.cleanup_process(process.pid)["start"])
        with patch.object(agent, "__file__", str(Path(self.home.name) / "missing.py"), create=True):
            with self.assertRaises(agent.LinkError) as error:
                self.children.require_mutation("fixture")
        self.assertIn("Hosts > Cleanup Blocks > Unlock", error.exception.evidence)
        self.assertIn("no host-side command", error.exception.evidence)
        self.assertNotIn("cleanup status", error.exception.evidence)

    def test_reused_pid_different_start_clears_without_signaling_new_process(self):
        process = self.child()
        marker = self.marker(process.pid, "old-incarnation")
        with patch.object(agent.os, "kill", side_effect=AssertionError("must not signal")), \
             patch.object(agent.os, "killpg", side_effect=AssertionError("must not signal")):
            self.children.require_mutation("fixture")
        self.assertFalse(marker.exists())
        self.assertIsNone(process.poll())
        self.assertEqual(self.journal()[-1]["reason"], "pid_reused")

    def test_gone_leader_with_live_group_stays_blocked(self):
        self.marker()
        with patch.object(agent, "cleanup_process", return_value={"state": "gone"}), \
             patch.object(agent, "cleanup_group", return_value=[123]):
            with self.assertRaises(agent.LinkError):
                self.children.require_mutation("fixture")

    def test_unknown_evidence_fails_closed_and_legacy_dead_marker_clears(self):
        marker = self.marker(legacy=True)
        with patch.object(agent, "cleanup_process", return_value={"state": "unknown"}):
            with self.assertRaises(agent.LinkError):
                self.children.require_mutation("unrelated")
        self.assertTrue(marker.exists())
        self.children.require_mutation("unrelated")
        self.assertFalse(marker.exists())

    def test_zombie_only_eperm_never_writes_a_marker(self):
        real_wait = subprocess.Popen.wait
        # The child has exited but its parent deliberately has not reaped it.
        process = subprocess.Popen([sys.executable, "-c", "pass"], stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, start_new_session=True)
        process.stdout.read()
        try:
            self.assertEqual(agent.cleanup_group(process.pid), [])
            self.children.block_mutations(process.pid, agent.cleanup_process(process.pid).get("start", ""), "fixture")
            self.assertEqual(self.blocks.status(), [])
        finally:
            real_wait(process); process.stdout.close(); process.stderr.close()
        # Exercise Children.run's actual EPERM cleanup branch, not just the
        # record reconciler. on_bytes aborts after a child exits and closes stdout.
        with patch.object(agent.os, "killpg", side_effect=PermissionError()), \
             patch.object(agent, "cleanup_group", return_value=[]):
            with self.assertRaises(agent.LinkError) as error:
                self.children.run([sys.executable, "-c", "print('done', flush=True)"], threading.Event(), 5,
                                  lambda _: (_ for _ in ()).throw(agent.LinkError("fixture_abort")), cleanup_scope="fixture")
        self.assertEqual(error.exception.code, "fixture_abort")
        self.assertEqual(self.blocks.status(), [])

    def test_unlock_requires_reviewed_digest_and_journals_actor_and_reason(self):
        process = self.child()
        self.marker(process.pid, agent.cleanup_process(process.pid)["start"])
        row = self.blocks.status()[0]
        with self.assertRaises(agent.LinkError):
            self.blocks.unlock(row["marker"], "0" * 64, "operator@client", "reviewed")
        with self.assertRaises(agent.LinkError):
            self.blocks.unlock(row["marker"], row["digest"], "operator@client", " ")
        result = self.blocks.unlock(row["marker"], row["digest"], "operator@client", "inspected helper; safe to proceed")
        self.assertEqual(result["status"], "applied")
        self.assertEqual(self.blocks.status(), [])
        event = self.journal()[-1]
        self.assertEqual(event["actor"], "operator@client")
        self.assertEqual(event["uid"], str(os.getuid()))
        self.assertEqual(event["evidence"]["state"], "live")
        self.assertIsNone(process.poll())
        self.assertEqual(self.blocks.unlock(row["marker"], row["digest"], "operator@client", "reviewed", reconcile=True)["status"], "applied")
        self.assertEqual(len(self.journal()), 1)

    def test_clearance_journal_failure_retains_marker(self):
        marker = self.marker()
        with patch.object(agent.CleanupBlocks, "journal", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                self.children.require_mutation("fixture")
        self.assertTrue(marker.exists())

    def test_failed_record_write_retries_instead_of_latching_helper_forever(self):
        with patch.object(agent.CleanupBlocks, "block", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                self.children.block_mutations(99999999, "old", "fixture")
            with self.assertRaises(agent.LinkError) as error:
                self.children.require_mutation("other")
            self.assertEqual(error.exception.code, "cleanup_persistence_failed")
        self.children.require_mutation("other")
        self.assertFalse(self.children.cleanup_failed)
        self.assertEqual(self.children.pending_cleanup, [])

    def test_multiple_scopes_remain_independent(self):
        first, second = self.child(), self.child()
        one = self.marker(first.pid, agent.cleanup_process(first.pid)["start"], "one")
        self.marker(second.pid, agent.cleanup_process(second.pid)["start"], "two")
        first.kill(); first.wait()
        self.children.require_mutation("one")
        self.assertFalse(one.exists())
        with self.assertRaises(agent.LinkError):
            self.children.require_mutation("two")

    def test_cli_shows_evidence_and_unlock_is_audited(self):
        self.marker()
        command = [sys.executable, "-B", str(AGENT), "cleanup"]
        row = json.loads(subprocess.check_output(command + ["status"]))[0]
        result = subprocess.run(command + ["unlock", row["marker"], "--evidence", row["digest"], "--reason", "reviewed dead fixture"],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["status"], "applied")
        self.assertEqual(self.journal()[-1]["reason"], "reviewed dead fixture")

    def test_wire_status_unlock_and_reconcile_use_same_store(self):
        self.marker()
        helper = AgentProcess(environment=dict(os.environ))
        try:
            row = json.loads(operation_result(helper, 1, "cleanup.status", {})["blocks"])[0]
            args = {key: row[key] for key in ("marker", "digest")}
            args.update(actor="fixture@client", reason="reviewed fixture")
            result = operation_result(helper, 2, "cleanup.unlock", args, operation_id=str(uuid.uuid4()), order=1)
            self.assertEqual(result["status"], "applied")
            self.assertEqual(operation_result(helper, 3, "mutation.reconcile", dict(args, original_op="cleanup.unlock"))["status"], "applied")
            self.assertEqual(self.journal()[-1]["actor"], "fixture@client")
        finally:
            helper.close()

    def test_wire_admission_blocks_one_socket_carries_evidence_and_clears_after_exit(self):
        from test_creation import creation
        first, second = TmuxFixture(), TmuxFixture()
        self.addCleanup(first.close); self.addCleanup(second.close)
        process = self.child()
        marker = self.marker(process.pid, agent.cleanup_process(process.pid)["start"], first.name)
        helper = AgentProcess(environment=dict(os.environ, HOLY_HOST_STATE_DATABASE=str(Path(self.home.name) / "journal.sqlite")))
        try:
            args, body = creation(helper, first, self.home.name)
            operation_start(helper, 2, "session.create", args, operation_id=str(uuid.uuid4()), order=1, body=body)
            while True:
                frame, _ = helper.frame()
                if frame.get("request_id") == "2" and frame["kind"] == "error":
                    break
            self.assertEqual(frame["code"], "mutation_cleanup_unresolved")
            self.assertIn(marker.name, frame["evidence"])
            self.assertIn("Hosts > Cleanup Blocks > Unlock", frame["evidence"])
            self.assertIn("runs from memory", frame["evidence"])
            self.assertIn("no host-side command", frame["evidence"])
            self.assertNotIn("cleanup status", frame["evidence"])
            self.assertNotIn("/path/to", frame["evidence"])
            self.assertNotIn("<holy-host-helper>", frame["evidence"])
            other = dict(args, socket=second.name, creation_id=str(uuid.uuid4()))
            self.assertEqual(operation_result(helper, 3, "session.create", other,
                operation_id=str(uuid.uuid4()), order=2, body=body)["status"], "applied")
            process.kill(); process.wait()
            self.assertEqual(operation_result(helper, 4, "session.create", args,
                operation_id=str(uuid.uuid4()), order=3, body=body)["status"], "applied")
            self.assertFalse(marker.exists())
        finally:
            helper.close()

    def test_malformed_scope_is_unknown_and_cannot_narrow_the_block(self):
        marker = self.marker()
        record = json.loads(marker.read_text())
        record["socket"] = {"bad": "scope"}
        marker.write_text(json.dumps(record))
        with self.assertRaises(agent.LinkError):
            self.children.require_mutation("other")
        self.assertEqual(self.blocks.status()[0]["socket"], "")


if __name__ == "__main__":
    unittest.main()
