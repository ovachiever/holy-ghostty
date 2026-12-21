"""Isolated membership, policy and CLI integration. No operator sessions or state."""

import base64
import contextlib
import io
import copy
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import uuid

from private_home import BASE
from test_agent import AgentProcess, TmuxFixture, agent, helper_source, reap_program
from test_operations import operation_result

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location(
    "holy_roster_cli", ROOT / "scripts/holy-roster.py"
)
cli = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cli)
roster = cli.roster


def document(label="MacBook", revision=1):
    return dict(
        schema="holy-roster-membership/1",
        viewer_instance_id=str(uuid.uuid4()),
        viewer_host_label=label,
        revision=revision,
        rows=[
            dict(
                session_uuid=str(uuid.uuid4()),
                tmux_socket="holy",
                tmux_session_name="worker",
                runtime="codex",
                title="Worker",
                note="Claim and build mn-123abc",
                is_lead=False,
                today_pinned=False,
            )
        ],
    )


def pane():
    return {
        "socket_id": "holy",
        "session_name": "worker",
        "session_id": "$3",
        "pane_pid": "123",
        "@holy_runtime": "codex",
        "@holy_agent_state_owner_v1": "holy",
        "@holy_agent_state_v1": "v1|codex|finished|100|turn1|conversation1|stop",
        "@holy_note_v1": "bW4tMTIzYWJj",
        "@holy_lead_v1": "0",
        "@holy_today_pin_v1": "0",
        "pane_current_command": "codex",
        "pane_current_path": "/fixture",
        "pane_dead": "0",
        "pid": "10",
        "start_time": "20",
        "@holy_hook_owner_v1": "v1|codex|10|20|123|123|" + "a" * 24 + "|conversation1",
        "@holy_harness_metadata_v1": base64.b64encode(
            json.dumps(
                {
                    "version": 1,
                    "owner": "v1|codex|10|20|123|123|" + "a" * 24 + "|conversation1",
                    "conversation": "conversation1",
                }
            ).encode()
        ).decode(),
    }


class RosterTests(unittest.TestCase):
    def test_manna_worker_without_note_is_linked_on_both_sockets_and_retains_guards(
        self,
    ):
        for socket in ("default", "holy"):
            row = dict(
                pane(),
                socket_id=socket,
                session_name="manna-worker-mn-123abc-12345678",
                pane_current_path="/board/.dev/worktrees/manna-mn-123abc",
            )
            for option in (
                "@holy_runtime",
                "@holy_agent_state_owner_v1",
                "@holy_note_v1",
            ):
                row.pop(option)
            items = {"mn-123abc": [dict(id="mn-123abc", board="/board", status="done")]}
            with patch.object(cli, "git_evidence", return_value=(True, True)):
                result = cli.join_rows(
                    [row], [], items, {"/board": []}, {123: (1, "codex", "a" * 24)}
                )
                self.assertEqual(len(result), 1)
                self.assertEqual(result[0]["reap_verdict"], "keep_unknown")
                row["@holy_agent_state_owner_v1"] = "holy"
                result = cli.join_rows(
                    [row], [], items, {"/board": []}, {123: (1, "codex", "a" * 24)}
                )
                self.assertEqual(result[0]["reap_verdict"], "safe_to_close_done_worker")
                items["mn-123abc"][0]["status"] = "in_progress"
                result = cli.join_rows(
                    [row], [], items, {"/board": []}, {123: (1, "codex", "a" * 24)}
                )
                self.assertEqual(result[0]["reap_verdict"], "keep_ticket_active")

    def test_clear_preserves_other_viewer_and_stale_retry_cannot_resurrect(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            a, b = document("local"), document()
            roster.roster_replace(a, folder, 100)
            roster.roster_replace(b, folder, 100)
            self.assertEqual(len(roster.roster_read(folder, 101)[0]), 2)
            empty = dict(a, revision=2, rows=[])
            roster.roster_replace(empty, folder, 200)
            self.assertEqual(
                roster.roster_replace(a, folder, 300)["status"], "superseded"
            )
            members, errors = roster.roster_read(folder, 201)
            self.assertFalse(errors)
            self.assertEqual([m["viewer_host_label"] for m in members], ["MacBook"])
            self.assertEqual(
                roster.roster_reconcile(empty, folder)["status"], "applied"
            )
            self.assertEqual(roster.roster_reconcile(a, folder)["status"], "superseded")

    def test_expiry_preserves_uncertainty_and_read_does_not_write(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            roster.roster_replace(document(), folder, 100)
            before = {
                p.name: (p.stat().st_mtime_ns, p.read_bytes())
                for p in Path(folder).iterdir()
            }
            members, errors = roster.roster_read(
                folder, 100 + roster.ROSTER_LEASE_MS + 1
            )
            self.assertFalse(members[0]["fresh"])
            self.assertFalse(errors)
            self.assertEqual(
                before,
                {
                    p.name: (p.stat().st_mtime_ns, p.read_bytes())
                    for p in Path(folder).iterdir()
                },
            )
            missing = Path(folder) / "missing"
            self.assertEqual(roster.roster_read(missing), ([], []))
            self.assertFalse(missing.exists())

    def test_invalid_roster_and_symlink_refused(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            value = document()
            for bad in (
                dict(value, revision=True),
                dict(value, viewer_instance_id="../other"),
                dict(value, rows=[{}]),
            ):
                with self.assertRaises((ValueError, KeyError)):
                    roster.roster_replace(bad, folder)
            outside = Path(folder) / "outside"
            outside.write_text("untouched")
            target = Path(folder) / (value["viewer_instance_id"] + ".json")
            target.symlink_to(outside)
            with self.assertRaises(OSError):
                roster.roster_replace(value, folder)
            self.assertEqual(outside.read_text(), "untouched")

    def test_real_hostlink_upload_replace_clear_and_reconcile(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            helper = AgentProcess(environment=dict(os.environ, HOME=folder))
            try:
                value = document()
                result = operation_result(
                    helper,
                    1,
                    "roster.replace",
                    {},
                    operation_id=str(uuid.uuid4()),
                    order=1,
                    body=json.dumps(value).encode(),
                )
                self.assertEqual(result["status"], "applied")
                root = Path(folder) / ".holy-host-link/roster"
                self.assertEqual(len(roster.roster_read(root)[0]), 1)
                result = operation_result(
                    helper,
                    2,
                    "mutation.reconcile",
                    {
                        "original_op": "roster.replace",
                        "original_operation_id": str(uuid.uuid4()),
                    },
                    body=json.dumps(value).encode(),
                )
                self.assertEqual(result["status"], "applied")
                value.update(revision=2, rows=[])
                result = operation_result(
                    helper,
                    3,
                    "roster.replace",
                    {},
                    operation_id=str(uuid.uuid4()),
                    order=2,
                    body=json.dumps(value).encode(),
                )
                self.assertEqual(result["status"], "applied")
                self.assertEqual(roster.roster_read(root)[0], [])
            finally:
                helper.close()

    def test_local_hibernated_remote_and_detached_are_independent_of_clients(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            a, b = document("local"), document("MacBook")
            b["rows"][0]["tmux_session_name"] = "remote-cold"
            roster.roster_replace(a, folder)
            roster.roster_replace(b, folder)
            members, _ = roster.roster_read(folder)
            panes = [
                pane(),
                dict(
                    pane(),
                    session_name="remote-cold",
                    session_id="$4",
                    session_attached="0",
                ),
                dict(pane(), session_name="orphan", session_id="$5"),
            ]
            with patch.object(cli, "git_evidence", return_value=(True, True)):
                rows = cli.join_rows(
                    panes,
                    members,
                    {
                        "mn-123abc": [
                            dict(id="mn-123abc", board="/board", status="done")
                        ]
                    },
                    {"/board": []},
                    {123: (1, "codex", "a" * 24)},
                )
            states = {r["tmux_session_name"]: r["roster_state"] for r in rows}
            self.assertEqual(
                states,
                {
                    "worker": "in_left_menu",
                    "remote-cold": "in_left_menu",
                    "orphan": "detached_tmux_only",
                },
            )
            self.assertTrue(
                all(r["reap_verdict"] == "safe_to_close_done_worker" for r in rows)
            )

    def test_every_policy_guard_and_missing_fact_refuses(self):
        facts = {g["fact"]: True for g in cli.POLICY["guards"]}
        self.assertEqual(
            cli.evaluate(facts)["reap_verdict"], "safe_to_close_done_worker"
        )
        for guard in cli.POLICY["guards"]:
            with self.subTest(guard=guard):
                self.assertEqual(
                    cli.evaluate(dict(facts, **{guard["fact"]: False}))["reap_verdict"],
                    guard["verdict"],
                )
                missing = dict(facts)
                del missing[guard["fact"]]
                self.assertNotEqual(
                    cli.evaluate(missing)["reap_verdict"], "safe_to_close_done_worker"
                )

    def test_join_refuses_each_negative_guard_and_missing_evidence(self):
        baseline = pane()
        items = {
            "mn-123abc": [
                dict(
                    id="mn-123abc",
                    board="/board",
                    status="done",
                    claimed_by="worker-id",
                )
            ]
        }
        cases = [
            ({"@holy_lead_v1": "1"}, "keep_lead"),
            ({"@holy_today_pin_v1": "1"}, "keep_today_pinned"),
            (
                {
                    "@holy_agent_state_v1": baseline["@holy_agent_state_v1"].replace(
                        "finished", "working"
                    )
                },
                "keep_working",
            ),
            (
                {
                    "@holy_agent_state_v1": baseline["@holy_agent_state_v1"].replace(
                        "finished", "needs-user"
                    )
                },
                "keep_needs_user",
            ),
            ({"@holy_note_v1": ""}, "keep_unlinked_manual_session"),
        ]
        with patch.object(cli, "git_evidence", return_value=(True, True)):
            for delta, verdict in cases:
                row = cli.join_rows(
                    [dict(baseline, **delta)],
                    [],
                    items,
                    {"/board": []},
                    {123: (1, "codex", "a" * 24)},
                )[0]
                self.assertEqual(row["reap_verdict"], verdict)
            for status in ("open", "in_progress", "blocked"):
                changed = copy.deepcopy(items)
                changed["mn-123abc"][0]["status"] = status
                self.assertEqual(
                    cli.join_rows(
                        [baseline],
                        [],
                        changed,
                        {"/board": []},
                        {123: (1, "codex", "a" * 24)},
                    )[0]["reap_verdict"],
                    "keep_ticket_active",
                )
            for addressed in ({"for_item": {"id": "mn-123abc"}}, {"for": "worker-id"}):
                drops = {"/board": [dict(kind="action", status="open", **addressed)]}
                self.assertEqual(
                    cli.join_rows(
                        [baseline], [], items, drops, {123: (1, "codex", "a" * 24)}
                    )[0]["reap_verdict"],
                    "keep_unresolved_drops",
                )
            self.assertNotEqual(
                cli.join_rows([baseline], [], items, {}, None)[0]["reap_verdict"],
                "safe_to_close_done_worker",
            )
        for evidence, verdict in (
            ((False, True), "keep_uncommitted_changes"),
            ((True, False), "keep_unmerged_commits"),
        ):
            with patch.object(cli, "git_evidence", return_value=evidence):
                self.assertEqual(
                    cli.join_rows(
                        [baseline],
                        [],
                        items,
                        {"/board": []},
                        {123: (1, "codex", "a" * 24)},
                    )[0]["reap_verdict"],
                    verdict,
                )

    def test_git_clean_dirty_unmerged_and_patch_equivalent(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:

            def git(*args):
                return subprocess.check_output(
                    ["git", "-C", folder, *args], stderr=subprocess.STDOUT
                )

            git("init", "-b", "main")
            git("config", "user.email", "fixture@example.invalid")
            git("config", "user.name", "Fixture")
            path = Path(folder) / "file"
            path.write_text("one\n")
            git("add", "file")
            git("commit", "-m", "base")
            self.assertEqual(cli.git_evidence(folder), (True, True))
            git("checkout", "-b", "worker")
            path.write_text("two\n")
            self.assertEqual(cli.git_evidence(folder), (False, True))
            git("commit", "-am", "worker")
            worker = git("rev-parse", "HEAD").decode().strip()
            self.assertEqual(cli.git_evidence(folder), (True, False))
            git("checkout", "main")
            git("cherry-pick", worker)
            git("checkout", "worker")
            self.assertEqual(cli.git_evidence(folder), (True, True))

    def test_real_private_tmux_read_inventory(self):
        fixture = TmuxFixture()
        try:
            rows = cli.collect(fixture.name)
            self.assertTrue(rows)
            self.assertEqual({r["socket_id"] for r in rows}, {fixture.name})
        finally:
            fixture.close()

    def test_coord_ledger_read_never_registers_caller(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            root = Path(folder) / "agent-do/coord"
            root.mkdir(parents=True)
            path = root / "drops.json"
            path.write_text(
                json.dumps(
                    {"drops": [{"id": "d1", "kind": "action", "status": "open"}]}
                )
            )
            before = path.stat().st_mtime_ns
            contract = {
                "success": True,
                "contract": "coord-project/1",
                "migration": {"phase": "legacy"},
                "checkout": {"id": folder},
            }
            with patch.object(cli, "command", return_value=json.dumps(contract)) as run:
                self.assertEqual(cli.read_drops("/board")[0]["id"], "d1")
                run.assert_called_once_with(
                    ["agent-do", "coord", "project", "inspect", "--json"], cwd="/board"
                )
            self.assertEqual(path.stat().st_mtime_ns, before)
            contract["migration"]["phase"] = "migrating"
            with patch.object(cli, "command", return_value=json.dumps(contract)):
                with self.assertRaises(ValueError):
                    cli.read_drops("/board")

    def test_cli_json_filter_and_failure_are_explicit(self):
        item = dict(id="mn-123abc", board="/board", status="done")
        peers = json.dumps({"success": True, "peers": []})
        with (
            patch.object(cli, "collect", return_value=[pane()]),
            patch.object(roster, "roster_read", return_value=([], [])),
            patch.object(cli, "read_boards", return_value=({"mn-123abc": [item]}, [])),
            patch.object(
                cli, "process_evidence", return_value={123: (1, "codex", "a" * 24)}
            ),
            patch.object(cli, "git_evidence", return_value=(True, True)),
            patch.object(cli, "command", return_value=peers),
            patch.object(cli, "read_drops", return_value=[]),
        ):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(cli.main(["--json", "--reapable-only"]), 0)
            payload = json.loads(output.getvalue())
            self.assertEqual(payload["schema"], "holy-roster/1")
            self.assertEqual(len(payload["sessions"]), 1)
            self.assertNotIn("prompt", output.getvalue())
            with patch.object(
                cli, "process_evidence", side_effect=OSError("unavailable")
            ):
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    self.assertEqual(cli.main(["--json", "--reapable-only"]), 1)
                self.assertEqual(json.loads(output.getvalue())["sessions"], [])

    def test_multiple_tickets_panes_child_agents_and_stale_membership_refuse(self):
        items = {"mn-123abc": [dict(id="mn-123abc", board="/board", status="done")]}
        member = dict(
            document()["rows"][0],
            viewer_instance_id=str(uuid.uuid4()),
            viewer_host_label="MacBook",
            updated_at_ms=1,
            fresh=False,
        )
        fresh_studio = dict(
            document("Studio")["rows"][0],
            viewer_instance_id=str(uuid.uuid4()),
            viewer_host_label="Studio",
            updated_at_ms=1000,
            fresh=True,
        )
        with patch.object(cli, "git_evidence", return_value=(True, True)):
            # When the ONLY registered viewer is stale, fail closed.
            self.assertNotEqual(
                cli.join_rows(
                    [pane()],
                    [member],
                    items,
                    {"/board": []},
                    {123: (1, "codex", "a" * 24)},
                )[0]["reap_verdict"],
                "safe_to_close_done_worker",
            )
            # When an active primary viewer (Studio) is fresh while a secondary laptop (MacBook)
            # is asleep/stale, reaping proceeds while still honoring any pin/lead flag on the stale viewer.
            self.assertEqual(
                cli.join_rows(
                    [pane()],
                    [member, fresh_studio],
                    items,
                    {"/board": []},
                    {123: (1, "codex", "a" * 24)},
                )[0]["reap_verdict"],
                "safe_to_close_done_worker",
            )
            pinned_laptop = dict(member, today_pinned=True)
            self.assertEqual(
                cli.join_rows(
                    [pane()],
                    [pinned_laptop, fresh_studio],
                    items,
                    {"/board": []},
                    {123: (1, "codex", "a" * 24)},
                )[0]["reap_verdict"],
                "keep_today_pinned",
            )
            self.assertEqual(
                cli.join_rows(
                    [pane()],
                    [],
                    items,
                    {"/board": []},
                    {123: (1, "codex", "a" * 24), 124: (123, "claude", "b" * 24)},
                )[0]["reap_verdict"],
                "keep_working",
            )
            working = dict(
                pane(),
                **{
                    "@holy_agent_state_v1": pane()["@holy_agent_state_v1"].replace(
                        "finished", "working"
                    )
                },
            )
            self.assertEqual(
                cli.join_rows(
                    [pane(), working],
                    [],
                    items,
                    {"/board": []},
                    {123: (1, "codex", "a" * 24)},
                )[0]["reap_verdict"],
                "keep_working",
            )
            member.update(fresh=True, note="mn-123abc mn-deadbeef")
            self.assertEqual(
                cli.join_rows(
                    [pane()],
                    [member],
                    items,
                    {"/board": []},
                    {123: (1, "codex", "a" * 24)},
                )[0]["reap_verdict"],
                "keep_ticket_active",
            )

    def test_previous_process_hook_cannot_authorize_new_runtime(self):
        self.assertIsNone(cli.children_clear([pane()], {123: (1, "codex", "b" * 24)}))
        changed = dict(pane(), **{"@holy_hook_owner_v1": ""})
        self.assertIsNone(cli.children_clear([changed], {123: (1, "codex", "a" * 24)}))

    def test_exited_lifecycle_leases_preserve_linkage_and_drop_guards(self):
        items = {
            "mn-123abc": [
                dict(
                    id="mn-123abc",
                    board="/board",
                    status="done",
                    harness_session_id="conversation1",
                )
            ]
        }
        for shell in ("bash", "zsh", "sh", "fish"):
            for state in ("working", "needs-user"):
                with self.subTest(shell=shell, state=state):
                    current = dict(
                        pane(),
                        pane_current_command=shell,
                        **{
                            "@holy_agent_state_v1": f"v1|codex|{state}|100|turn1|conversation1:turn1|start",
                            "@holy_note_v1": "",
                            "@holy_hook_owner_v1": "",
                            "@holy_harness_metadata_v1": "",
                        },
                    )
                    before = copy.deepcopy(current)
                    processes = {123: (1, shell)}
                    self.assertEqual(
                        cli.lifecycle([current], processes),
                        (["ended"], {"conversation1", "conversation1:turn1"}, True),
                    )
                    with patch.object(cli, "git_evidence", return_value=(True, True)):
                        row = cli.join_rows(
                            [current],
                            [],
                            items,
                            {"/board": []},
                            processes,
                        )[0]
                        self.assertTrue(row["facts"]["not_working"])
                        self.assertTrue(row["facts"]["not_needs_user"])
                        self.assertTrue(row["facts"]["evidence_complete"])
                        self.assertEqual(
                            row["reap_verdict"], "safe_to_close_done_worker"
                        )
                        self.assertEqual(row["manna_item"][0]["id"], "mn-123abc")
                        for target in ("conversation1", "conversation1:turn1"):
                            drops = {
                                "/board": [
                                    dict(
                                        kind="action",
                                        status="open",
                                        for_agent_id=target,
                                    )
                                ]
                            }
                            held = cli.join_rows(
                                [current],
                                [],
                                items,
                                drops,
                                processes,
                            )[0]
                            self.assertFalse(held["facts"]["drops_clear"])
                            self.assertEqual(
                                held["reap_verdict"], "keep_unresolved_drops"
                            )
                    self.assertEqual(current, before)

    def test_live_descendants_keep_lifecycle_leases_for_every_child_kind(self):
        items = {"mn-123abc": [dict(id="mn-123abc", board="/board", status="done")]}
        for child in (
            "codex",
            "claude",
            "python3",
            "node",
            "git",
            "sleep",
            "cargo",
            "xcodebuild",
        ):
            for state, verdict in (
                ("working", "keep_working"),
                ("needs-user", "keep_needs_user"),
            ):
                with self.subTest(child=child, state=state):
                    current = dict(
                        pane(),
                        pane_current_command="bash",
                        **{
                            "@holy_agent_state_v1": pane()[
                                "@holy_agent_state_v1"
                            ].replace("finished", state),
                            "@holy_hook_owner_v1": "",
                        },
                    )
                    # Include a grandchild so nested wrappers cannot imply exit.
                    processes = {
                        123: (1, "bash"),
                        124: (123, child),
                        125: (124, "sleep"),
                    }
                    self.assertEqual(cli.lifecycle([current], processes)[0], [state])
                    with patch.object(cli, "git_evidence", return_value=(True, True)):
                        row = cli.join_rows(
                            [current], [], items, {"/board": []}, processes
                        )[0]
                    self.assertEqual(row["reap_verdict"], verdict)

    def test_lifecycle_finality_requires_census_root_and_valid_holy_state(self):
        for state in ("working", "needs-user"):
            current = dict(
                pane(),
                pane_current_command="bash",
                **{
                    "@holy_agent_state_v1": pane()["@holy_agent_state_v1"].replace(
                        "finished", state
                    ),
                },
            )
            for processes in (None, {}, {999: (1, "bash")}):
                for dead in ("0", "1"):
                    with self.subTest(state=state, processes=processes, dead=dead):
                        self.assertEqual(
                            cli.lifecycle([dict(current, pane_dead=dead)], processes)[
                                0
                            ],
                            [
                                (
                                    "ended"
                                    if dead == "1" and processes is not None
                                    else state
                                )
                            ],
                        )
            for pid in ("", "invalid", None):
                self.assertEqual(
                    cli.lifecycle([dict(current, pane_pid=pid)], {123: (1, "bash")})[0],
                    [state],
                )
            missing_pid = dict(current)
            missing_pid.pop("pane_pid")
            self.assertEqual(
                cli.lifecycle([missing_pid], {123: (1, "bash")})[0], [state]
            )
            for foreground in ("codex", "python3", "node", "git", "unknown"):
                self.assertEqual(
                    cli.lifecycle(
                        [dict(current, pane_current_command=foreground)],
                        {123: (1, foreground)},
                    )[0],
                    [state],
                )
            self.assertEqual(
                cli.lifecycle(
                    [dict(current, pane_dead="1", pane_current_command="codex")],
                    {123: (1, "codex")},
                )[0],
                [state],
            )
            for pid in ("", None):
                self.assertEqual(
                    cli.lifecycle([dict(current, pane_dead="1", pane_pid=pid)], {})[0],
                    ["ended"],
                )
            self.assertEqual(
                cli.lifecycle([dict(missing_pid, pane_dead="1")], {})[0], ["ended"]
            )
            self.assertEqual(
                cli.lifecycle([dict(current, pane_dead="1", pane_pid="invalid")], {})[
                    0
                ],
                [state],
            )
            for invalid in (
                {"@holy_agent_state_owner_v1": "foreign"},
                {"@holy_agent_state_v1": "malformed"},
            ):
                self.assertEqual(
                    cli.lifecycle([dict(current, **invalid)], {123: (1, "bash")}),
                    ([], set(), False),
                )
        for state in ("finished", "failed", "idle", "ended"):
            current = dict(
                pane(),
                pane_current_command="bash",
                **{
                    "@holy_agent_state_v1": pane()["@holy_agent_state_v1"].replace(
                        "finished", state
                    ),
                },
            )
            self.assertEqual(cli.lifecycle([current], {123: (1, "bash")})[0], [state])

    def test_one_exited_pane_cannot_clear_a_second_live_pane(self):
        exited = dict(
            pane(),
            pane_current_command="bash",
            **{
                "@holy_agent_state_v1": pane()["@holy_agent_state_v1"].replace(
                    "finished", "working"
                ),
            },
        )
        live = dict(exited, pane_pid="124")
        processes = {123: (1, "bash"), 124: (1, "bash"), 125: (124, "sleep")}
        self.assertEqual(
            cli.lifecycle([exited, live], processes)[0], ["ended", "working"]
        )
        items = {"mn-123abc": [dict(id="mn-123abc", board="/board", status="done")]}
        with patch.object(cli, "git_evidence", return_value=(True, True)):
            row = cli.join_rows([exited, live], [], items, {"/board": []}, processes)[0]
        self.assertEqual(row["reap_verdict"], "keep_working")

    def test_lifecycle_finality_is_runtime_independent(self):
        for runtime in (*cli.AGENT_BINARIES, "future-runtime"):
            for state in ("working", "needs-user"):
                with self.subTest(runtime=runtime, state=state):
                    current = dict(
                        pane(),
                        pane_current_command="bash",
                        **{
                            "@holy_agent_state_v1": f"v1|{runtime}|{state}|100|turn1|conversation1|start",
                        },
                    )
                    self.assertEqual(
                        cli.lifecycle([current], {123: (1, "bash")})[0], ["ended"]
                    )

    def test_unrelated_missing_board_does_not_poison_healthy_board_rows(self):
        # Studio estate: a federated repo moved away (fritsch-food, the-orient) fails its board read.
        items = {"mn-123abc": [dict(id="mn-123abc", board="/board", status="done")]}
        processes = {123: (1, "codex", "a" * 24)}
        with patch.object(cli, "git_evidence", return_value=(True, True)):
            row = cli.join_rows(
                [pane()],
                [],
                items,
                {"/board": []},
                processes,
                boards_unavailable=["/gone/fritsch-food"],
            )[0]
            self.assertEqual(row["reap_verdict"], "safe_to_close_done_worker")
            self.assertTrue(row["facts"]["evidence_complete"])
            # A row working inside the failed root, or naming an item no loaded board holds, stays unknown.
            inside = dict(pane(), pane_current_path="/gone/fritsch-food/lane")
            self.assertEqual(
                cli.join_rows(
                    [inside],
                    [],
                    items,
                    {"/board": []},
                    processes,
                    boards_unavailable=["/gone/fritsch-food"],
                )[0]["reap_verdict"],
                "keep_unknown",
            )
            orphan = dict(
                pane(),
                **{"@holy_note_v1": base64.b64encode(b"mn-123abc mn-fedcba").decode()},
            )
            row = cli.join_rows(
                [orphan],
                [],
                items,
                {"/board": []},
                processes,
                boards_unavailable=["/gone/fritsch-food"],
            )[0]
            self.assertEqual(row["reap_verdict"], "keep_ticket_active")
            self.assertFalse(row["facts"]["tickets_done"])
            self.assertFalse(row["facts"]["evidence_complete"])
            # Coord failures are scoped the same way: another board's failure is not this row's.
            self.assertEqual(
                cli.join_rows(
                    [pane()],
                    [],
                    items,
                    {"/board": []},
                    processes,
                    coord_unavailable=["/other"],
                )[0]["reap_verdict"],
                "safe_to_close_done_worker",
            )
            self.assertFalse(
                cli.join_rows(
                    [pane()],
                    [],
                    items,
                    {"/board": []},
                    processes,
                    coord_unavailable=["/board"],
                )[0]["facts"]["evidence_complete"]
            )
            # Host-wide evidence still refuses every row.
            self.assertEqual(
                cli.join_rows([pane()], [], items, {"/board": []}, processes, False)[0][
                    "reap_verdict"
                ],
                "keep_unknown",
            )

    def test_cli_scopes_board_failure_and_keeps_host_failures_global(self):
        item = dict(id="mn-123abc", board="/board", status="done")
        peers = json.dumps({"success": True, "peers": []})

        def run(board_errors, roster_errors=()):
            with (
                patch.object(cli, "collect", return_value=[pane()]),
                patch.object(
                    roster, "roster_read", return_value=([], list(roster_errors))
                ),
                patch.object(
                    cli,
                    "read_boards",
                    return_value=({"mn-123abc": [item]}, board_errors),
                ),
                patch.object(
                    cli, "process_evidence", return_value={123: (1, "codex", "a" * 24)}
                ),
                patch.object(cli, "git_evidence", return_value=(True, True)),
                patch.object(cli, "command", return_value=peers),
                patch.object(cli, "read_drops", return_value=[]),
            ):
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    code = cli.main(["--json"])
            return code, json.loads(output.getvalue())

        code, payload = run(
            ["board_unavailable:/Users/x/fritsch-food:FileNotFoundError"]
        )
        self.assertEqual(code, 1)
        self.assertEqual(
            payload["errors"],
            ["board_unavailable:/Users/x/fritsch-food:FileNotFoundError"],
        )
        self.assertEqual(
            payload["sessions"][0]["reap_verdict"], "safe_to_close_done_worker"
        )
        code, payload = run(["board_unavailable:/fixture:FileNotFoundError"])
        self.assertEqual(payload["sessions"][0]["reap_verdict"], "keep_unknown")
        code, payload = run([], ["ValueError:viewer.json"])
        self.assertEqual(
            payload["errors"], ["roster_unavailable:ValueError:viewer.json"]
        )
        self.assertEqual(payload["sessions"][0]["reap_verdict"], "keep_unknown")

    def test_repo_wide_broadcast_drop_does_not_block_finished_worker(self):
        items = {
            "mn-123abc": [
                dict(
                    id="mn-123abc",
                    board="/board",
                    status="done",
                    claimed_by="worker-id",
                )
            ]
        }
        processes = {123: (1, "codex", "a" * 24)}
        with patch.object(cli, "git_evidence", return_value=(True, True)):
            for broadcast in ("any", "overseer"):
                drops = {
                    "/board": [dict(kind="action", status="open", **{"for": broadcast})]
                }
                self.assertEqual(
                    cli.join_rows([pane()], [], items, drops, processes)[0][
                        "reap_verdict"
                    ],
                    "safe_to_close_done_worker",
                )
            for addressed in (
                {"for_agent_id": "worker-id"},
                {"for": "worker-id"},
                {"for_item": {"id": "mn-123abc"}},
            ):
                drops = {
                    "/board": [
                        dict(kind="action", status="open", **{"for": "any"}),
                        dict(kind="action", status="open", **addressed),
                    ]
                }
                self.assertEqual(
                    cli.join_rows([pane()], [], items, drops, processes)[0][
                        "reap_verdict"
                    ],
                    "keep_unresolved_drops",
                )

            resolved = {
                "/board": [
                    dict(kind="action", status="resolved", for_agent_id="worker-id")
                ]
            }
            self.assertEqual(
                cli.join_rows([pane()], [], items, resolved, processes)[0][
                    "reap_verdict"
                ],
                "safe_to_close_done_worker",
            )

    def test_cli_uninitialized_registry_board_is_nonfatal_only_without_row_gaps(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            home = Path(folder)
            healthy = home / "healthy"
            missing = home / "uninitialized"
            missing.mkdir()
            (healthy / ".manna").mkdir(parents=True)
            (healthy / ".manna/issues.jsonl").write_text(
                json.dumps(dict(id="mn-123abc", status="done")) + "\n"
            )
            registry = home / "agent-do/manna/serve"
            registry.mkdir(parents=True)
            (registry / "boards.json").write_text(
                json.dumps(
                    {
                        "boards": {
                            "healthy": {"path": str(healthy)},
                            "uninitialized": {"path": str(missing), "total": 0},
                        }
                    }
                )
            )
            healthy_pane = dict(pane(), pane_current_path=str(healthy))
            expected_error = f"board_unavailable:{missing}:FileNotFoundError"

            def run(panes, options=(), unavailable=None):
                with (
                    patch.dict(
                        os.environ,
                        {
                            "AGENT_DO_HOME": str(home / "agent-do"),
                            "HOLY_REAP_AGENT_DO": "/usr/bin/true",
                        },
                    ),
                    patch.object(cli, "collect", return_value=panes),
                    patch.object(roster, "roster_read", return_value=([], [])),
                    patch.object(
                        cli,
                        "process_evidence",
                        return_value={123: (1, "codex", "a" * 24)},
                    ),
                    patch.object(cli, "git_evidence", return_value=(True, True)),
                    patch.object(
                        cli,
                        "command",
                        return_value=json.dumps({"success": True, "peers": []}),
                    ),
                    patch.object(cli, "read_drops", return_value=[]),
                    contextlib.redirect_stdout(io.StringIO()) as output,
                ):
                    with contextlib.ExitStack() as faults:
                        if unavailable:
                            faults.enter_context(
                                patch.object(
                                    cli, unavailable, side_effect=OSError("unavailable")
                                )
                            )
                        code = cli.main(["--json", *options])
                return code, json.loads(output.getvalue())

            for has_manna_directory in (False, True):
                if has_manna_directory:
                    (missing / ".manna").mkdir()
                for panes in ([], [healthy_pane]):
                    with self.subTest(
                        manna_directory=has_manna_directory, panes=bool(panes)
                    ):
                        code, payload = run(panes)
                        self.assertEqual(code, 0)
                        self.assertEqual(payload["errors"], [expected_error])
                        if panes:
                            self.assertTrue(
                                payload["sessions"][0]["facts"]["evidence_complete"]
                            )
                            self.assertEqual(
                                payload["sessions"][0]["reap_verdict"],
                                "safe_to_close_done_worker",
                            )
                # Working is a separate guard, not a dependency on the missing board.
                working = dict(
                    healthy_pane,
                    **{
                        "@holy_agent_state_v1": pane()["@holy_agent_state_v1"].replace(
                            "finished", "working"
                        ),
                    },
                )
                code, payload = run([working])
                self.assertEqual(code, 0)
                self.assertEqual(payload["sessions"][0]["reap_verdict"], "keep_working")
                for affected in (
                    dict(healthy_pane, pane_current_path=str(missing / "lane")),
                    dict(
                        healthy_pane,
                        **{"@holy_working_directory": str(missing / "lane")},
                    ),
                    dict(
                        healthy_pane,
                        **{"@holy_note_v1": base64.b64encode(b"mn-fedcba").decode()},
                    ),
                ):
                    code, payload = run([affected])
                    self.assertEqual(code, 1)
                    row = payload["sessions"][0]
                    self.assertFalse(row["facts"]["board_evidence_complete"])
                    self.assertFalse(row["facts"]["evidence_complete"])
                    self.assertEqual(
                        row["reap_verdict"],
                        (
                            "keep_unknown"
                            if row["facts"]["tickets_done"]
                            else "keep_ticket_active"
                        ),
                    )
                    code, filtered = run([affected], ["--reapable-only"])
                    self.assertEqual(code, 1)
                    self.assertEqual(filtered["sessions"], [])
            for unavailable, error_kind in (
                ("collect", "inventory_unavailable"),
                ("read_boards", "estate_unavailable"),
                ("process_evidence", "processes_unavailable"),
                ("command", "coord_identity_unavailable"),
                ("read_drops", "coord_unavailable"),
            ):
                code, payload = run([healthy_pane], unavailable=unavailable)
                self.assertEqual(code, 1)
                self.assertTrue(
                    any(
                        error.startswith(error_kind + ":")
                        for error in payload["errors"]
                    )
                )
                for row in payload["sessions"]:
                    self.assertFalse(row["facts"]["evidence_complete"])
            # Broken links and corrupt files are not uninitialized boards.
            issues_path = missing / ".manna/issues.jsonl"
            issues_path.symlink_to(missing / "absent-issues.jsonl")
            code, payload = run([])
            self.assertEqual(code, 1)
            self.assertEqual(payload["errors"], [expected_error])
            issues_path.unlink()
            (missing / ".manna/issues.jsonl").write_text("{broken json\n")
            for panes in ([], [healthy_pane]):
                code, payload = run(panes)
                self.assertEqual(code, 1)
                self.assertEqual(
                    payload["errors"], [f"board_unavailable:{missing}:JSONDecodeError"]
                )
            absent_root = home / "absent-repo"
            (registry / "boards.json").write_text(
                json.dumps(
                    {
                        "boards": {
                            "absent": {"path": str(absent_root)},
                        }
                    }
                )
            )
            code, payload = run([])
            self.assertEqual(code, 1)
            self.assertEqual(
                payload["errors"],
                [f"board_unavailable:{absent_root}:FileNotFoundError"],
            )

    def test_unset_legacy_flags_read_as_off_but_leads_and_malformed_values_stay_guarded(
        self,
    ):
        items = {"mn-123abc": [dict(id="mn-123abc", board="/board", status="done")]}
        processes = {123: (1, "codex", "a" * 24)}
        legacy = dict(pane(), **{"@holy_lead_v1": "", "@holy_today_pin_v1": ""})
        with patch.object(cli, "git_evidence", return_value=(True, True)):
            row = cli.join_rows([legacy], [], items, {"/board": []}, processes)[0]
            self.assertEqual(row["roster_state"], "detached_tmux_only")
            self.assertEqual(row["reap_verdict"], "safe_to_close_done_worker")
            for field in ("@holy_lead_v1", "@holy_today_pin_v1"):
                for malformed in ("yes", "2", " "):
                    with self.subTest(field=field, value=malformed):
                        self.assertEqual(
                            cli.join_rows(
                                [dict(legacy, **{field: malformed})],
                                [],
                                items,
                                {"/board": []},
                                processes,
                            )[0]["reap_verdict"],
                            "keep_unknown",
                        )
                missing = dict(legacy)
                del missing[field]
                self.assertEqual(
                    cli.join_rows([missing], [], items, {"/board": []}, processes)[0][
                        "reap_verdict"
                    ],
                    "keep_unknown",
                )
            lead_name = dict(legacy, session_name="holy-lead-0d7b6c")
            self.assertEqual(
                cli.join_rows([lead_name], [], items, {"/board": []}, processes)[0][
                    "reap_verdict"
                ],
                "keep_lead",
            )
            for note in (
                "Lead: wave mn-123abc",
                "lead mn-123abc",
                "LEAD \u00b7 mn-123abc",
                "lead - mn-123abc",
            ):
                with self.subTest(note=note):
                    lead_note = dict(
                        legacy,
                        **{"@holy_note_v1": base64.b64encode(note.encode()).decode()},
                    )
                    self.assertEqual(
                        cli.join_rows(
                            [lead_note], [], items, {"/board": []}, processes
                        )[0]["reap_verdict"],
                        "keep_lead",
                    )
            worker_note = dict(
                legacy,
                **{"@holy_note_v1": base64.b64encode(b"Leading mn-123abc").decode()},
            )
            self.assertEqual(
                cli.join_rows([worker_note], [], items, {"/board": []}, processes)[0][
                    "reap_verdict"
                ],
                "safe_to_close_done_worker",
            )

    def test_native_claude_runtime_foreground_is_a_known_runtime(self):
        # Studio estate 2026-12-03: every Claude worker pane reported `claude.exe` (ps shows the `bin/claude` link).
        processes = {123: (1, "claude", "a" * 24)}
        claude = dict(pane(), pane_current_command="claude.exe")
        self.assertTrue(cli.children_clear([claude], processes))
        for foreground in ("node", "vim", "claude.exe.bak", ""):
            self.assertIsNone(
                cli.children_clear(
                    [dict(claude, pane_current_command=foreground)], processes
                ),
                foreground,
            )

    def test_one_ticket_on_two_boards_needs_every_copy_done(self):
        processes = {123: (1, "codex", "a" * 24)}
        copies = {
            "mn-123abc": [
                dict(id="mn-123abc", board="/board", status="done"),
                dict(id="mn-123abc", board="/board-wt", status="done"),
            ]
        }
        with patch.object(cli, "git_evidence", return_value=(True, True)):
            drops = {"/board": [], "/board-wt": []}
            self.assertEqual(
                cli.join_rows([pane()], [], copies, drops, processes)[0][
                    "reap_verdict"
                ],
                "safe_to_close_done_worker",
            )
            copies["mn-123abc"][1]["status"] = "in_progress"
            self.assertEqual(
                cli.join_rows([pane()], [], copies, drops, processes)[0][
                    "reap_verdict"
                ],
                "keep_ticket_active",
            )

    def test_helper_roster_reap_runs_embedded_policy_over_its_own_census(self):
        fixture = TmuxFixture()
        try:
            fixture.run("set-option", "-p", "-t", "test", "@holy_runtime", "codex")
            fixture.run(
                "set-option",
                "-p",
                "-t",
                "test",
                "@holy_note_v1",
                base64.b64encode(b"Claim and build mn-123abc").decode(),
            )
            before = fixture.run(
                "list-panes", "-a", "-F", "#{session_id}#{pane_id}#{pane_pid}"
            )
            with tempfile.TemporaryDirectory(dir=BASE) as folder:
                # No agent-do is reachable: the estate is unavailable, so nothing can be safe.
                path = ":".join(
                    sorted(
                        {
                            str(Path(shutil.which("tmux")).parent),
                            str(Path(shutil.which("git")).parent),
                            "/usr/bin",
                            "/bin",
                        }
                    )
                )
                helper = AgentProcess(
                    environment=dict(os.environ, HOME=folder, ZDOTDIR=folder, PATH=path)
                )

                def files():
                    # Apple's system python caches stdlib bytecode under HOME on its own.
                    cache = Path(folder) / "Library/Caches/com.apple.python"
                    return {
                        str(p): p.stat().st_mtime_ns
                        for p in Path(folder).rglob("*")
                        if p.is_file() and cache not in p.parents
                    }

                try:
                    before_files = files()
                    result = operation_result(
                        helper, 1, "roster.reap", {"socket": fixture.name}, budget=60000
                    )
                    with self.assertRaises(agent.LinkError):
                        operation_result(
                            helper, 2, "roster.reap", {"socket": "../escape"}
                        )
                    self.assertEqual(
                        before_files, files(), "roster.reap wrote under HOME"
                    )
                finally:
                    helper.close()
            self.assertEqual(result["exit_code"], "1")
            payload = json.loads(result["roster"])
            self.assertEqual(payload["schema"], "holy-roster/1")
            self.assertTrue(
                any(
                    error.startswith("estate_unavailable:")
                    for error in payload["errors"]
                )
            )
            self.assertEqual(
                [row["tmux_session_name"] for row in payload["sessions"]], ["test"]
            )
            self.assertEqual(
                payload["sessions"][0]["reap_verdict"], "keep_ticket_active"
            )
            self.assertEqual(
                before,
                fixture.run(
                    "list-panes", "-a", "-F", "#{session_id}#{pane_id}#{pane_pid}"
                ),
            )
        finally:
            fixture.close()

    def test_codex_turn_suffix_node_wrapper_all_harnesses_and_notify_provenance(self):
        # Codex turn-finished appends :<turn_id> to the thread id in @holy_agent_state_v1,
        # and npm-installed CLIs run under a `node` wrapper as pane_pid.
        codex_wrapper_pane = dict(
            pane(),
            pane_pid="100",
            pane_current_command="node",
            **{
                "@holy_agent_state_v1": "v1|codex|finished|50000|turn1|conversation1:turn99|turn-finished",
                "@holy_hook_owner_v1": "v1|codex|10|20|100|123|"
                + "a" * 24
                + "|conversation1",
                "@holy_harness_metadata_v1": base64.b64encode(
                    json.dumps(
                        {
                            "version": 1,
                            "owner": "v1|codex|10|20|100|123|"
                            + "a" * 24
                            + "|conversation1",
                            "conversation": "conversation1",
                        }
                    ).encode()
                ).decode(),
            },
        )
        wrapper_procs = {
            100: (1, "node", "n" * 24, 10000),
            123: (100, "codex", "a" * 24, 10050),
        }
        self.assertTrue(cli.children_clear([codex_wrapper_pane], wrapper_procs))
        _, harnesses, complete = cli.lifecycle([codex_wrapper_pane], wrapper_procs)
        self.assertTrue(complete)
        self.assertIn("conversation1", harnesses)

        # Every supported harness binary is recognized when its hook owner matches.
        for binary in (
            "codex",
            "claude",
            "agy",
            "antigravity",
            "droid",
            "cursor-agent",
            "amp",
            "opencode",
            "holy-shoggoth",
        ):
            owner_wire = f"v1|{binary}|10|20|123|123|" + "a" * 24 + "|conv1"
            harness_pane = dict(
                pane(),
                pane_current_command=binary,
                **{
                    "@holy_runtime": binary,
                    "@holy_agent_state_v1": f"v1|{binary}|finished|50000|evt1|conv1|stop",
                    "@holy_hook_owner_v1": owner_wire,
                    "@holy_harness_metadata_v1": base64.b64encode(
                        json.dumps(
                            {"version": 1, "owner": owner_wire, "conversation": "conv1"}
                        ).encode()
                    ).decode(),
                },
            )
            self.assertTrue(
                cli.children_clear([harness_pane], {123: (1, binary, "a" * 24, 10000)}),
                binary,
            )

        # Notify-only / restored panes without @holy_hook_owner_v1 verify kernel start provenance.
        notify_pane = dict(
            pane(),
            pane_pid="200",
            pane_current_command="bash",
            **{
                "@holy_agent_state_v1": "v1|codex|finished|50000|evt1|conv1:turn2|turn-finished",
                "@holy_hook_owner_v1": "",
                "@holy_harness_metadata_v1": "",
            },
        )
        # Started before the finished timestamp: clear.
        self.assertTrue(
            cli.children_clear(
                [notify_pane],
                {200: (1, "sh", "s" * 24, 10000), 201: (200, "codex", "c" * 24, 10000)},
            )
        )
        # Restored together with pane_pid after an earlier finished timestamp: clear.
        self.assertTrue(
            cli.children_clear(
                [notify_pane],
                {200: (1, "sh", "s" * 24, 90000), 201: (200, "codex", "c" * 24, 91000)},
            )
        )
        # Spawned inside an existing shell long after pane creation and after finish: refused.
        self.assertIsNone(
            cli.children_clear(
                [notify_pane],
                {200: (1, "sh", "s" * 24, 10000), 201: (200, "codex", "c" * 24, 90000)},
            )
        )

    def test_zpc_binding_and_integration_branches_satisfy_git_evidence(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:

            def git(*args):
                return subprocess.check_output(
                    ["git", "-C", folder, *args], stderr=subprocess.STDOUT
                )

            git("init", "-b", "main")
            git("config", "user.email", "fixture@example.invalid")
            git("config", "user.name", "Fixture")
            tracked = Path(folder) / "file.txt"
            tracked.write_text("base\n")
            git("add", "file.txt")
            git("commit", "-m", "base")

            git("checkout", "-b", "manna/mn-111111")
            primary_zpc = Path(folder).parent / ("zpc-store-" + uuid.uuid4().hex)
            primary_zpc.mkdir()
            self.addCleanup(shutil.rmtree, primary_zpc, True)
            (Path(folder) / ".zpc").symlink_to(primary_zpc)
            tracked.write_text("feature\n")
            git("add", "file.txt")
            git("commit", "-m", "worker delivery")

            # Provisioned .zpc directory does not dirty the worktree, and unmerged commit is detected.
            self.assertEqual(cli.git_evidence(folder), (True, False))

            # Another worker branching off this worker does NOT count as trunk/integration merge.
            git("branch", "manna/mn-222222")
            self.assertEqual(cli.git_evidence(folder), (True, False))

            # Merging into an int/* wave integration branch satisfies commits_merged even before main fast-forwards.
            git("checkout", "-b", "int/wave-1", "main")
            git("merge", "--no-ff", "manna/mn-111111", "-m", "merge wave 1")
            git("checkout", "manna/mn-111111")
            self.assertEqual(cli.git_evidence(folder), (True, True))

            # Any non-.zpc untracked file still marks the worktree dirty.
            (Path(folder) / "scratch.txt").write_text("untracked\n")
            self.assertEqual(cli.git_evidence(folder), (False, True))

    def test_direct_manna_board_registry_avoids_slow_estate_subprocess(self):
        with tempfile.TemporaryDirectory(dir=BASE) as folder:
            home = Path(folder)
            board = home / "repo-a"
            (board / ".manna").mkdir(parents=True)
            (board / ".manna/issues.jsonl").write_text(
                json.dumps({"id": "mn-abcdef", "status": "done"}) + "\n"
            )
            retired = home / "retired-repo"
            retired.mkdir()
            reg_dir = home / "agent-do/manna/serve"
            reg_dir.mkdir(parents=True)
            (reg_dir / "boards.json").write_text(
                json.dumps(
                    {
                        "boards": {
                            "repo-a": {"path": str(board)},
                            "repo-a-alias": {"path": str(board)},
                            "retired": {"path": str(retired)},
                        }
                    }
                )
            )
            with (
                patch.dict(
                    os.environ,
                    {
                        "AGENT_DO_HOME": str(home / "agent-do"),
                        "HOLY_REAP_AGENT_DO": "/usr/bin/true",
                    },
                ),
                patch.object(
                    cli,
                    "command",
                    side_effect=AssertionError("estate CLI should not spawn"),
                ),
            ):
                issues, errors = cli.read_boards()
            self.assertEqual(errors, [f"board_unavailable:{retired}:FileNotFoundError"])
            self.assertEqual(len(issues["mn-abcdef"]), 1)
            self.assertEqual(issues["mn-abcdef"][0]["status"], "done")

    def test_no_terminal_mutation_api_or_transcript_reader_in_cli(self):
        for path in (
            ROOT / "scripts/holy-roster.py",
            ROOT / "macos/Sources/HolyGhostty/Remote/HostLink/holy_host_reap.py",
        ):
            text = path.read_text()
            for token in (
                "send-keys",
                "kill-session",
                "new-session",
                "capture-pane",
                "transcript_file",
            ):
                self.assertNotIn(token, text, str(path))


if __name__ == "__main__":
    unittest.main()


class WorkerWorktreeTests(unittest.TestCase):
    """Real agent-do + Git lifecycle in owned repositories; no live tmux sessions."""

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(dir=BASE)
        self.addCleanup(self.folder.cleanup)
        self.home = Path(self.folder.name).resolve()
        self.root = self.home / "board 'literal $(not-a-command)"
        self.root.mkdir()
        self.item = "mn-123abc"
        self.token = str(uuid.uuid4())
        self.path = self.root / ".dev/worktrees/manna-mn-123abc"
        binary = shutil.which("agent-do")
        if binary is None:
            self.skipTest("agent-do CLI not installed on this runner")
        self.env = patch.dict(
            os.environ,
            AGENT_DO_HOME=str(self.home / "agent-do"),
            HOLY_REAP_AGENT_DO=binary,
        )
        self.env.start()
        self.addCleanup(self.env.stop)
        self.git("init", "-b", "main")
        self.git("config", "user.name", "Worktree fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        (self.root / ".gitignore").write_text(".manna/\n.zpc/\n")
        (self.root / ".manna").mkdir()
        (self.root / ".zpc").mkdir()
        self.ticket("open")
        self.git("add", ".gitignore")
        self.git("commit", "-m", "fixture")

    def git(self, *args, cwd=None):
        return subprocess.check_output(
            ["git", "-C", str(cwd or self.root), *args],
            stderr=subprocess.PIPE,
            text=True,
        ).strip()

    def ticket(self, status):
        (self.root / ".manna/issues.jsonl").write_text(
            json.dumps(dict(id=self.item, status=status)) + "\n"
        )

    def run_action(self, action, rows=None, token=None):
        return cli.worker_worktree(
            str(self.root), self.item, action, token or self.token, lambda: rows or []
        )

    def test_real_provision_reuse_binding_repair_and_prune(self):
        prepared = self.run_action("prepare")
        self.assertEqual(prepared["created"], "true")
        self.assertEqual(prepared["path"], str(self.path))
        self.assertEqual(
            self.git("branch", "--show-current", cwd=self.path), "manna/" + self.item
        )
        bindings = self.home / "agent-do/zpc/worktree-bindings.tsv"
        self.assertIn(
            str(self.path) + "\t" + str(self.root / ".zpc"), bindings.read_text()
        )
        bindings.write_text("")
        self.assertEqual(self.run_action("prepare")["created"], "false")
        self.assertIn(str(self.root / ".zpc"), bindings.read_text())
        self.ticket("done")
        self.assertEqual(self.run_action("prune")["removed"], "true")
        self.assertFalse(self.path.exists())

    def test_umbrella_worktree_with_gitignored_nested_linked_subworktrees(self):
        # Model an umbrella repo (e.g. multi-package monorepo) whose .gitignore ignores
        # sub-packages that are themselves linked git worktrees of sibling primary repos.
        sub_primary = self.home / "sub-package-primary"
        sub_primary.mkdir()
        self.git("init", "-b", "main", cwd=sub_primary)
        self.git("config", "user.name", "Worktree fixture", cwd=sub_primary)
        self.git("config", "user.email", "fixture@example.invalid", cwd=sub_primary)
        (sub_primary / "lib.py").write_text("v1\n")
        self.git("add", "lib.py", cwd=sub_primary)
        self.git("commit", "-m", "sub init", cwd=sub_primary)

        (self.root / ".gitignore").write_text(".manna/\n.zpc/\nsub-pkg/\n")
        self.git("add", ".gitignore")
        self.git("commit", "-m", "ignore sub-pkg")

        self.run_action("prepare")
        nested_wt = self.path / "sub-pkg"
        self.git(
            "worktree",
            "add",
            "-b",
            "manna/" + self.item,
            str(nested_wt),
            cwd=sub_primary,
        )

        # Uncommitted file inside nested linked worktree blocks git_evidence and prune.
        (nested_wt / "lib.py").write_text("v2\n")
        self.assertEqual(cli.git_evidence(str(self.path)), (False, True))
        self.ticket("done")
        with self.assertRaisesRegex(ValueError, "uncommitted|clean_and_merged"):
            self.run_action("prune")

        # Unmerged commit inside nested linked worktree blocks git_evidence and prune.
        self.git("add", "lib.py", cwd=nested_wt)
        self.git("commit", "-m", "sub work", cwd=nested_wt)
        self.assertEqual(cli.git_evidence(str(self.path)), (True, False))
        with self.assertRaisesRegex(ValueError, "clean_and_merged"):
            self.run_action("prune")

        # Once nested linked worktree is merged into sub_primary's main, both git_evidence and prune succeed cleanly.
        self.git("merge", "--ff-only", "manna/" + self.item, cwd=sub_primary)
        self.assertEqual(cli.git_evidence(str(self.path)), (True, True))
        self.assertEqual(self.run_action("prune")["removed"], "true")
        self.assertFalse(self.path.exists())
        self.assertNotIn(str(self.path), bindings.read_text())

    def test_prune_without_zpc_in_gitignore_and_merged_to_integration_branch(self):
        # Remove .zpc/ from .gitignore so provisioned .zpc appears in git status,
        # and merge the worker branch into int/wave-1 instead of main.
        (self.root / ".gitignore").write_text(".manna/\n")
        self.git("add", ".gitignore")
        self.git("commit", "-m", "drop zpc ignore")
        self.run_action("prepare")
        if not (self.path / ".zpc").is_symlink():
            (self.path / ".zpc").symlink_to(self.root / ".zpc")
        (self.path / "feature.txt").write_text("shipped\n")
        self.git("add", "feature.txt", cwd=self.path)
        self.git("commit", "-m", "ship feature", cwd=self.path)
        self.ticket("done")
        with self.assertRaisesRegex(ValueError, "merged"):
            self.run_action("prune")
        self.git("checkout", "-b", "int/wave-1", "main")
        self.git("merge", "--no-ff", "manna/" + self.item, "-m", "integrate wave")
        self.git("checkout", "main")
        self.assertEqual(self.run_action("prune")["removed"], "true")
        self.assertFalse(self.path.exists())

    def test_umbrella_worktree_with_gitignored_nested_linked_subworktrees(self):
        # Model an umbrella repo (e.g. multi-package monorepo) whose .gitignore ignores
        # sub-packages that are themselves linked git worktrees of sibling primary repos.
        sub_primary = self.home / "sub-package-primary"
        sub_primary.mkdir()
        self.git("init", "-b", "main", cwd=sub_primary)
        self.git("config", "user.name", "Worktree fixture", cwd=sub_primary)
        self.git("config", "user.email", "fixture@example.invalid", cwd=sub_primary)
        (sub_primary / "lib.py").write_text("v1\n")
        self.git("add", "lib.py", cwd=sub_primary)
        self.git("commit", "-m", "sub init", cwd=sub_primary)

        (self.root / ".gitignore").write_text(".manna/\n.zpc/\nsub-pkg/\n")
        self.git("add", ".gitignore")
        self.git("commit", "-m", "ignore sub-pkg")

        self.run_action("prepare")
        nested_wt = self.path / "sub-pkg"
        self.git(
            "worktree",
            "add",
            "-b",
            "manna/" + self.item,
            str(nested_wt),
            cwd=sub_primary,
        )

        # Uncommitted file inside nested linked worktree blocks git_evidence and prune.
        (nested_wt / "lib.py").write_text("v2\n")
        self.assertEqual(cli.git_evidence(str(self.path)), (False, True))
        self.ticket("done")
        with self.assertRaisesRegex(ValueError, "uncommitted|clean_and_merged"):
            self.run_action("prune")

        # Unmerged commit inside nested linked worktree blocks git_evidence and prune.
        self.git("add", "lib.py", cwd=nested_wt)
        self.git("commit", "-m", "sub work", cwd=nested_wt)
        self.assertEqual(cli.git_evidence(str(self.path)), (True, False))
        with self.assertRaisesRegex(ValueError, "clean_and_merged"):
            self.run_action("prune")

        # Once nested linked worktree is merged into sub_primary's main, both git_evidence and prune succeed cleanly.
        self.git("merge", "--ff-only", "manna/" + self.item, cwd=sub_primary)
        self.assertEqual(cli.git_evidence(str(self.path)), (True, True))
        self.assertEqual(self.run_action("prune")["removed"], "true")
        self.assertFalse(self.path.exists())

    def test_dirty_occupied_unmerged_active_and_primary_are_preserved(self):
        self.run_action("prepare")
        (self.path / "unfinished").write_text("keep")
        for action in ("prepare", "prune", "rollback"):
            with self.assertRaisesRegex(ValueError, "uncommitted"):
                self.run_action(action)
        self.git("add", "unfinished", cwd=self.path)
        self.git("commit", "-m", "unmerged work", cwd=self.path)
        self.ticket("done")
        with self.assertRaisesRegex(ValueError, "merged"):
            self.run_action("prune")
        self.git("merge", "--ff-only", "manna/" + self.item)
        for key in ("@holy_working_directory", "pane_current_path"):
            with self.assertRaisesRegex(ValueError, "in_use"):
                self.run_action("prune", [{key: str(self.path)}])
        self.ticket("open")
        with self.assertRaisesRegex(ValueError, "not_done"):
            self.run_action("prune")
        with self.assertRaisesRegex(ValueError, "canonical_board_root"):
            cli.worker_worktree(
                str(self.path), self.item, "prune", self.token, lambda: []
            )
        self.assertTrue((self.path / "unfinished").exists())
        self.assertTrue((self.root / ".git").is_dir())

    def test_rollback_is_owned_and_does_not_require_ticket_done(self):
        self.run_action("prepare")
        with self.assertRaisesRegex(ValueError, "changed_since_creation"):
            self.run_action("rollback", token=str(uuid.uuid4()))
        self.assertTrue(self.path.exists())
        self.run_action("rollback")
        self.assertFalse(self.path.exists())

    def test_failed_binding_rolls_back_created_checkout(self):
        with patch.object(
            cli, "worktree_binding", side_effect=ValueError("binding unavailable")
        ):
            with self.assertRaisesRegex(ValueError, "binding unavailable"):
                self.run_action("prepare")
        self.assertFalse(self.path.exists())

    def test_invalid_identifier_and_symlink_are_refused_before_agent_do(self):
        for item in ("mn-123abc/../main", "mn-123abc;touch bad", "mn-123abcd"):
            with self.assertRaises(ValueError):
                cli.worker_worktree(
                    str(self.root), item, "prepare", self.token, lambda: []
                )
        (self.root / ".dev").symlink_to(self.home)
        with self.assertRaisesRegex(ValueError, "symlinked"):
            self.run_action("prepare")

    def test_structured_host_link_provisions_and_prunes_without_shell_interpolation(
        self,
    ):
        tmux = TmuxFixture()
        self.addCleanup(tmux.close)
        # Inspect only this test-owned server. The embedded canonical collector,
        # wire, mutation subprocess, Git and agent-do run their production paths.
        program = reap_program().replace(
            "for entry in directory.iterdir():",
            "for entry in directory.iterdir():\n            if entry.name != "
            + repr(tmux.name)
            + ":\n                continue",
        )
        with patch("test_agent.reap_program", return_value=program):
            source = helper_source()
        helper = AgentProcess(
            environment=dict(os.environ, HOME=str(self.home), ZDOTDIR=str(self.home)),
            source=source,
        )
        self.addCleanup(helper.close)
        args = dict(
            directory=str(self.root), item=self.item, action="prepare", token=self.token
        )
        first = operation_result(
            helper,
            1,
            "worker.worktree",
            args,
            budget=30000,
            operation_id=str(uuid.uuid4()),
            order=1,
        )
        self.assertEqual(first["exit_code"], "0", first.get("stderr"))
        self.assertEqual(json.loads(first["stdout"])["path"], str(self.path))
        tmux.run("set-option", "-t", "test", "@holy_working_directory", str(self.path))
        occupied = operation_result(
            helper,
            2,
            "worker.worktree",
            args,
            budget=30000,
            operation_id=str(uuid.uuid4()),
            order=2,
        )
        self.assertNotEqual(occupied["exit_code"], "0")
        self.assertIn("worktree_in_use_by_live_session", occupied["stderr"])
        tmux.run("set-option", "-u", "-t", "test", "@holy_working_directory")
        self.ticket("done")
        removed = operation_result(
            helper,
            3,
            "worker.worktree",
            dict(args, action="prune"),
            budget=30000,
            operation_id=str(uuid.uuid4()),
            order=3,
        )
        self.assertEqual(removed["exit_code"], "0", removed.get("stderr"))
        self.assertFalse(self.path.exists())

    def test_prune_rechecks_occupancy_after_git_checks(self):
        self.run_action("prepare")
        self.ticket("done")
        reads = []

        def inventory():
            reads.append(True)
            return [] if len(reads) == 1 else [{"pane_current_path": str(self.path)}]

        with self.assertRaisesRegex(ValueError, "in_use"):
            cli.worker_worktree(
                str(self.root), self.item, "prune", self.token, inventory
            )
        self.assertEqual(len(reads), 2)
        self.assertTrue(self.path.exists())

    def test_worktree_inventory_skips_dead_unix_sockets_before_tmux_census(self):
        import socket

        with tempfile.TemporaryDirectory(dir="/tmp") as tmp_tmux_root:
            sock_dir = Path(tmp_tmux_root) / ("tmux-" + str(os.getuid()))
            sock_dir.mkdir(mode=0o700)
            old_cwd = os.getcwd()
            try:
                os.chdir(sock_dir)
                for idx in range(120):
                    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as dead:
                        dead.bind(f"dead-{idx}")
            finally:
                os.chdir(old_cwd)
            calls = []

            def fake_collect(name, collector=None):
                calls.append(name)
                return []

            with (
                patch.dict(os.environ, {"TMUX_TMPDIR": tmp_tmux_root}),
                patch.object(cli, "collect", side_effect=fake_collect),
            ):
                rows = cli.worktree_inventory()
            self.assertEqual(rows, [])
            self.assertEqual(calls, [])

    def test_host_link_reconciles_unapplied_and_applied_worktree_mutations(self):
        helper = AgentProcess(
            environment=dict(os.environ, HOME=str(self.home), ZDOTDIR=str(self.home)),
            source=helper_source(),
        )
        self.addCleanup(helper.close)
        reconcile_args = dict(
            original_op="worker.worktree",
            directory=str(self.root),
            item=self.item,
            action="prepare",
            token=self.token,
        )
        # Before prepare runs (e.g. timed out during inventory), disk proves not_applied.
        unapplied = operation_result(
            helper, 1, "mutation.reconcile", reconcile_args, budget=15000
        )
        self.assertEqual(unapplied, {"status": "not_applied"})
        self.assertFalse((self.root / ".git/holy-worker-worktrees.lock").exists())

        # Once prepare applies, reconcile reports applied with the receipt for matching token.
        self.run_action("prepare")
        applied = operation_result(
            helper, 2, "mutation.reconcile", reconcile_args, budget=15000
        )
        self.assertEqual(applied["status"], "applied")
        self.assertEqual(applied["exit_code"], "0")
        self.assertEqual(json.loads(applied["stdout"])["created"], "true")

        # A subsequent retry with a fresh token sees the clean existing worktree as not_applied for its token.
        other = dict(reconcile_args, token=str(uuid.uuid4()))
        other_res = operation_result(
            helper, 3, "mutation.reconcile", other, budget=15000
        )
        self.assertEqual(other_res, {"status": "not_applied"})

        # Corrupt half-written receipt without worktree fails closed as unknown.
        self.run_action("rollback")
        (self.root / ".git" / f"holy-worker-created-{self.item}.json").write_text(
            '{"token":"bad"}'
        )
        ambiguous = operation_result(
            helper, 4, "mutation.reconcile", reconcile_args, budget=15000
        )
        self.assertEqual(ambiguous, {"status": "unknown"})
