"""T8/T10/T11: owned real tmux servers, two helpers, real SQLite and producer CLI."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
import uuid

from private_home import BASE
from test_agent import AGENT, ROOT, AgentProcess, TmuxFixture, agent


class JournalFixture:
    def __init__(self):
        self.tmux = TmuxFixture()
        self.root = ROOT / ".dev/host-link-p2" / ("journal-" + uuid.uuid4().hex)
        self.root.mkdir(parents=True)
        self.database = self.root / "host.sqlite3"
        # The agent keeps its mutation block in ~/.holy-host-link. These tests
        # own a private HOME so a block recorded on the real machine can never
        # decide them, and nothing they do can write one there.
        self.home = os.environ.get("HOME")
        os.environ["HOME"] = str(self.root)
        self.environment = dict(agent.clean_environment(), HOLY_HOST_STATE_DATABASE=str(self.database))
        self.helpers, self.number = [], 0
        self.tmux.run("set-option", "-t", "test", "@holy_runtime", "codex")
        self.tmux.run("set-option", "-t", "test", "@holy_host_state_db_v1", str(self.database))

    def helper(self):
        helper = AgentProcess(environment=self.environment)
        self.helpers.append(helper)
        return helper

    def inventory(self, helper, timeout=5000):
        self.number += 1
        return helper.inventory([self.tmux.name], str(self.number), journal_timeout=timeout)

    def wait(self, helper, predicate):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            frames = self.inventory(helper)
            if predicate(frames):
                return frames
            time.sleep(0.025)
        raise AssertionError("journal did not reach expected state: " + str(frames[-1].get("journal")))

    def set(self, option, value):
        self.tmux.run("set-option", "-q" if option == "@holy_seen_v1" else "-pq", "-t", "test", option, value)

    def value(self, option):
        return self.tmux.run("display-message", "-p", "-t", "test", "#{" + option + "}").decode().rstrip("\n")

    def producer(self):
        # Exact shared entry point embedded by HolyHostStateMirror in hooks.
        source = AGENT.with_name("holy_host_journal.py").read_text() + "\njournal_main()\n"
        result = subprocess.run([sys.executable, "-c", source, "snapshot", "", json.dumps([self.tmux.tmux, "-L", self.tmux.name]),
                                 "5.0", ""], env=self.environment, capture_output=True, timeout=8)
        if result.returncode:
            raise AssertionError(result.stderr.decode())

    def saved(self, option):
        with sqlite3.connect(self.database) as db:
            row = db.execute("SELECT wire_value FROM host_indicator_state WHERE option_name=?", (option,)).fetchone()
            return row[0] if row else None

    def rows(self):
        children = agent.Children()
        collector = agent.Collector(self.tmux.tmux, agent.boot_identity(children), children)
        rows = []
        collector.collect(self.tmux.name, threading.Event(), 5, rows.append)
        if any(row.get("@holy_host_state_db_v1") != str(self.database) for row in rows):
            raise AssertionError("fixture journal path is not explicitly isolated")
        return collector, rows

    def close(self):
        for helper in self.helpers:
            helper.close()
        self.tmux.close()
        if self.home is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = self.home


def rows(frames):
    return [row for frame in frames if frame["kind"] == "snapshot_chunk" for row in frame["rows"]]


class JournalTests(unittest.TestCase):
    def setUp(self):
        self.fixture = JournalFixture()

    def tearDown(self):
        self.fixture.close()

    def test_two_helpers_producer_disconnect_and_server_loss_restore_five_registers(self):
        f = self.fixture
        expected = dict(zip(agent.JOURNAL_OPTIONS, [
            "v1|codex|needs-user|100|question|thread|permission",
            "v1|codex|finished|90|finish|thread|turn-finished",
            "v1|codex|working|80|prompt|thread|user-prompt",
            "v1|codex|idle|80|identity|thread|identity",
            "v1|seen|90|101"]))
        for option, value in expected.items():
            f.set(option, value)
        f.producer()
        first, second = f.helper(), f.helper()
        for helper in (first, second):
            snapshot = f.wait(helper, lambda frames: frames[-1]["journal"]["completed"] > 0)
            self.assertEqual({key: rows(snapshot)[0][key] for key in expected}, expected)
            self.assertEqual(helper.until("heartbeat")["journal"]["state"], "healthy")
            helper.close()
        f.helpers.clear()
        # Independent producer still records a later finish with no viewers.
        expected["@holy_agent_last_finished_v1"] = "v1|codex|finished|200|finish2|thread|turn-finished"
        f.set("@holy_agent_last_finished_v1", expected["@holy_agent_last_finished_v1"])
        f.producer()
        old = f.tmux.run("display-message", "-p", "-t", "test", "#{pid}")
        f.tmux.close()
        f.tmux.run("-f", "/dev/null", "new-session", "-d", "-s", "test", "sleep 600")
        self.assertNotEqual(old, f.tmux.run("display-message", "-p", "-t", "test", "#{pid}"))
        f.set("@holy_runtime", "codex")
        reattached = f.helper()
        snapshot = f.wait(reattached, lambda frames: all(rows(frames)[0].get(key) == value for key, value in expected.items()))
        self.assertEqual(snapshot[-1]["coverage"][0]["status"], "complete")
        self.assertEqual(f.value("@holy_agent_state_v1"), expected["@holy_agent_state_v1"])
        print("P2 T8/T11: 2 viewers, detached producer, five registers restored after owned server loss; needs-user retained")

    def test_delayed_older_and_equal_stamp_conflicts_do_not_overwrite(self):
        f = self.fixture
        option = "@holy_agent_state_v1"
        f.set(option, "v1|codex|working|100|old|thread|user-prompt")
        _, stale = f.rows()
        f.set(option, "v1|codex|needs-user|200|new|thread|permission")
        f.producer()
        current = f.saved(option)
        agent.journal_sync(stale, lambda *_: self.fail("unexpected restore"), 5, str(f.database), restore=False)
        self.assertEqual(f.saved(option), current)
        stale[0][option] = "v1|codex|ended|200|conflict|thread|ended"
        with self.assertRaisesRegex(agent.JournalError, "equal_stamp_conflict"):
            agent.journal_sync(stale, lambda *_: None, 5, str(f.database), restore=False)
        self.assertEqual(f.saved(option), current)
        for value in ("v1|unread||300", "v1|seen|200|300", "v1|seen|100|299"):
            f.set("@holy_seen_v1", value)
            f.producer()
        self.assertEqual(f.saved("@holy_seen_v1"), "v1|unread||300")

    def test_restore_is_missing_only_and_old_epoch_cannot_mutate_replacement(self):
        f = self.fixture
        option = "@holy_agent_last_finished_v1"
        saved = "v1|codex|finished|100|old|thread|turn-finished"
        f.set(option, saved)
        f.producer()
        f.set(option, "")
        collector, snapshot = f.rows()
        worker = agent.JournalWorker(collector, 5, lambda: None)
        try:
            original = collector.children.run
            newer = "v1|codex|finished|200|new|thread|turn-finished"

            def raced(argv, *args, **kwargs):
                if "if-shell" in argv:
                    f.set(option, newer)
                return original(argv, *args, **kwargs)

            collector.children.run = raced
            self.assertEqual(worker.restore(snapshot[0], option, saved), newer)
            self.assertEqual(f.value(option), newer)
            collector.children.run = original
            f.tmux.close()
            f.tmux.run("-f", "/dev/null", "new-session", "-d", "-s", "test", "sleep 600")
            with self.assertRaisesRegex(agent.JournalError, "restore_identity_changed"):
                worker.restore(snapshot[0], option, saved)
            self.assertEqual(f.value(option), "")
        finally:
            worker.close()

    def test_locked_database_never_blocks_core_and_coalesces_pending_work(self):
        f = self.fixture
        f.set("@holy_agent_state_v1", "v1|codex|working|100|old|thread|user-prompt")
        f.producer()
        first, second = f.helper(), f.helper()
        lock = sqlite3.connect(f.database)
        lock.execute("BEGIN IMMEDIATE")
        start, elapsed = time.monotonic(), []
        try:
            while time.monotonic() - start < 5.3:
                f.set("@holy_agent_state_v1", "v1|codex|needs-user|200|new|thread|permission")
                for helper in (first, second):
                    before = time.monotonic()
                    snapshot = f.inventory(helper)
                    elapsed.append(time.monotonic() - before)
                    self.assertEqual(snapshot[-1]["coverage"][0]["status"], "complete")
                    self.assertEqual(rows(snapshot)[0]["@holy_agent_state_v1"].split("|")[2], "needs-user")
                    status = snapshot[-1]["journal"]
                    self.assertLessEqual(status["pending_scopes"], 1)
                    self.assertLessEqual(status["active_workers"], 1)
                time.sleep(0.05)
            if status["state"] != "failed":
                status = f.wait(second, lambda frames: frames[-1]["journal"]["state"] == "failed")[-1]["journal"]
            self.assertEqual(status["state"], "failed")
            self.assertIn("locked", status["error"])
            self.assertGreater(status["coalesced"], 0)
            self.assertLess(max(elapsed), 2)
        finally:
            lock.rollback()
            lock.close()
        f.wait(first, lambda frames: frames[-1]["journal"]["completed"] > 0 and not frames[-1]["journal"]["error"])
        self.assertIn("|needs-user|200|", f.saved("@holy_agent_state_v1"))
        print("P2 T10: 2 helpers, SQLite locked past canonical 5 s, %d core snapshots, max %.3f s" % (len(elapsed), max(elapsed)))

    def test_unavailable_and_readonly_journal_keep_live_sessions(self):
        f = self.fixture
        f.set("@holy_agent_state_v1", "v1|codex|needs-user|100|question|thread|permission")
        f.producer()
        f.database.chmod(0o400)
        f.set("@holy_agent_state_v1", "v1|codex|needs-user|200|new-question|thread|permission")
        helper = f.helper()
        try:
            snapshot = f.wait(helper, lambda frames: frames[-1]["journal"]["state"] == "failed")
            self.assertIn("readonly", snapshot[-1]["journal"]["error"])
            self.assertEqual(snapshot[-1]["coverage"][0]["status"], "complete")
        finally:
            f.database.chmod(0o600)
        helper.close()
        f.helpers.clear()
        obstruction = f.root / "not-a-directory"
        obstruction.write_text("fixture")
        f.environment["HOLY_HOST_STATE_DATABASE"] = str(obstruction / "host.sqlite3")
        helper = f.helper()
        snapshot = f.wait(helper, lambda frames: frames[-1]["journal"]["state"] == "failed")
        self.assertIn("FileExistsError", snapshot[-1]["journal"]["error"])
        self.assertEqual(f.value("@holy_agent_state_v1").split("|")[2], "needs-user")
        self.assertEqual(snapshot[-1]["coverage"][0]["status"], "complete")

    def test_shutdown_while_sqlite_is_locked_reaps_without_python_abort(self):
        f = self.fixture
        f.set("@holy_agent_state_v1", "v1|codex|working|100|old|thread|user-prompt")
        f.producer()
        helper = f.helper()
        with sqlite3.connect(f.database) as lock:
            lock.execute("BEGIN IMMEDIATE")
            f.inventory(helper)
            helper.close()
        f.helpers.clear()
        self.assertEqual(helper.process.returncode, 0)
        self.assertTrue(f.tmux.run("list-sessions", "-F", "#{session_id}"))

    def test_two_viewers_report_equal_conflict_then_accept_newer_producer(self):
        f = self.fixture
        option = "@holy_agent_state_v1"
        original = "v1|codex|needs-user|200|question|thread|permission"
        f.set(option, original)
        f.set("@holy_seen_v1", "v1|unread||300")
        f.producer()
        first, second = f.helper(), f.helper()
        f.set(option, "v1|codex|ended|200|disagreement|thread|ended")
        f.set("@holy_seen_v1", "v1|seen|200|300")
        title = "A literal #($(not-a-command)) title 雪"
        f.set("@holy_title", title)
        for helper in (first, second):
            frames = f.wait(helper, lambda frames: "equal_stamp_conflict" in frames[-1]["journal"]["error"])
            self.assertEqual(rows(frames)[0]["@holy_title"], title)
            self.assertEqual(f.saved(option), original)
            self.assertEqual(f.saved("@holy_seen_v1"), "v1|unread||300")
        newer = "v1|codex|needs-user|400|new-question|thread|permission"
        f.set(option, newer)
        f.producer()
        f.set("@holy_seen_v1", "")
        for helper in (first, second):
            frames = f.wait(helper, lambda frames: not frames[-1]["journal"]["error"] and
                            rows(frames)[0]["@holy_seen_v1"] == "v1|unread||300")
            self.assertEqual(rows(frames)[0][option], newer)
        self.assertEqual(f.saved(option), newer)

    def test_invalid_oversize_register_is_visible_without_poisoning_saved_state(self):
        f = self.fixture
        option = "@holy_agent_state_v1"
        saved = "v1|codex|needs-user|100|question|thread|permission"
        f.set(option, saved)
        f.producer()
        f.set(option, "x" * 10000)
        helper = f.helper()
        frames = f.wait(helper, lambda frames: "invalid_register" in frames[-1]["journal"]["error"])
        self.assertEqual(frames[-1]["coverage"][0]["status"], "complete")
        self.assertEqual(rows(frames)[0][option], "x" * 10000)
        self.assertEqual(f.saved(option), saved)
        self.assertFalse(agent.journal_valid(option, "v2|codex|working|100|event|thread|user-prompt"))
        self.assertEqual(agent.journal_canonical("v1|seen|0001|0002"), "v1|seen|1|2")

    def test_failed_snapshot_retains_newer_values_until_a_later_successor_saves_them(self):
        f = self.fixture
        option = "@holy_agent_state_v1"
        f.set(option, "v1|codex|working|100|old|thread|user-prompt")
        f.producer()
        newer = "v1|codex|needs-user|200|question|thread|permission"
        f.set(option, newer)
        collector, latest = f.rows()
        worker = agent.JournalWorker(collector, 0.05, lambda: None)  # Accelerated lock-failure unit fixture.
        try:
            with sqlite3.connect(f.database) as lock:
                lock.execute("BEGIN IMMEDIATE")
                worker.stage(f.tmux.name, latest)
                deadline = time.monotonic() + 2
                while worker.status()["failed"] == 0 and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertEqual(worker.status()["retained_scopes"], 1)
            f.set(option, "v1|codex|working|150|delayed|thread|user-prompt")
            _, delayed = f.rows()
            worker.stage(f.tmux.name, delayed)
            deadline = time.monotonic() + 2
            while worker.status()["completed"] == 0 and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertEqual(worker.status()["state"], "healthy")
            self.assertEqual(worker.status()["retained_scopes"], 0)
            self.assertEqual(f.saved(option), newer)
        finally:
            worker.close()


class JournalDatabaseResolutionTests(unittest.TestCase):
    """mn-3aec79: change detection must stat the file the journal writer writes."""

    RELEASE_DEFAULT = ("Library", "Application Support", "org.holyghostty.app", "HolyGhostty", "holy-ghostty.sqlite3")

    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="journal-default-", dir=BASE))
        # Neither the override nor the pane register is set: the normal case
        # for a remote-created pane. HOME is private to this test.
        patcher = mock.patch.dict(os.environ, {"HOME": str(self.home)})
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop("HOLY_HOST_STATE_DATABASE", None)

    def pane(self, **registers):
        row = dict(server_epoch="1", socket_path=str(self.home / "tmux-socket"), session_name="test",
                   session_id="$1", pane_id="%1", window_index="0", pane_index="0")
        row["@holy_runtime"] = "codex"
        row.update({option: "" for option in agent.JOURNAL_OPTIONS})
        row.update(registers)
        return row

    def write_out_of_band(self, wire, **registers):
        # An independent producer (hook/launch mirror) journals through the
        # same shared writer while Host Link's snapshot keeps an empty register.
        agent.journal_sync([self.pane(**{"@holy_agent_state_v1": wire}, **registers)], None, 5.0, restore=False)

    def test_signature_sees_out_of_band_writes_to_the_release_default_database(self):
        default = self.home.joinpath(*self.RELEASE_DEFAULT)
        watched = [self.pane()]  # every register empty, so the DB must be statted
        self.assertEqual(agent.journal_database(watched[0]), str(default))
        before = agent.JournalWorker.snapshot_signature(watched)
        self.assertEqual({path for path, _, _ in before[1]}, {str(default), str(default) + "-wal"})
        self.assertFalse(default.exists())

        self.write_out_of_band("v1|codex|working|80|prompt|thread|user-prompt")
        self.assertTrue(default.exists(), "the writer did not use the release default database")
        created = agent.JournalWorker.snapshot_signature(watched)
        self.assertNotEqual(created, before, "signature missed the journal database being created")

        self.write_out_of_band("v1|codex|finished|90|finish|thread|turn-finished")
        modified = agent.JournalWorker.snapshot_signature(watched)
        self.assertNotEqual(modified, created, "signature missed an out-of-band journal write")
        self.assertFalse(self.home.joinpath("Library", "Application Support", "com.mitchellh.ghostty").exists())

    def test_signature_and_writer_share_override_precedence(self):
        override, register = self.home / "override.sqlite3", self.home / "register.sqlite3"
        os.environ["HOLY_HOST_STATE_DATABASE"] = str(override)
        watched = [self.pane(**{"@holy_host_state_db_v1": str(register)})]
        self.assertEqual(agent.journal_database(watched[0]), str(override))
        signature = agent.JournalWorker.snapshot_signature(watched)
        self.assertEqual({path for path, _, _ in signature[1]}, {str(override), str(override) + "-wal"})
        self.write_out_of_band("v1|codex|working|80|prompt|thread|user-prompt",
                               **{"@holy_host_state_db_v1": str(register)})
        self.assertTrue(override.exists())
        self.assertFalse(register.exists())
        self.assertNotEqual(agent.JournalWorker.snapshot_signature(watched), signature)

    def test_host_link_sources_name_no_upstream_bundle_directory(self):
        for path in sorted(AGENT.parent.iterdir()):
            if path.is_file() and path.suffix in (".py", ".zsh", ".conf", ".sh"):
                self.assertFalse("com.mitchellh.ghostty" in path.read_text(), path.name + " names the upstream bundle")


if __name__ == "__main__":
    unittest.main()
