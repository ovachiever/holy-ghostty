"""Bridge transaction faults execute only in private fixture HOME directories."""

import json
from contextlib import closing
import fcntl
import os
from pathlib import Path
import tempfile
import unittest
import uuid

from test_agent import AgentProcess, agent, helper_source
from test_operations import operation_result, operation_start


GUARDED_LINE = 'notify = ["fixture-adapter"]'


def manifest(home, generation=1, guarded=False):
    """The fixture adapter set. `generation` restamps every ownership marker,
    as a Holy upgrade does; `guarded` adds the one text file Holy shares with
    the user, whose marker also names the generation that wrote it."""
    helper = str(Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh")
    quote = "'" + helper.replace("'", "'\"'\"'") + "'"
    guarded_documents = (
        [
            {
                "relativePath": ".codex/config.toml",
                "guardedTopLevelKey": "notify",
                "ownershipMarker": "# fixture-config v%d" % generation,
                "ownershipMarkerPrefix": "# fixture-config v",
                "desiredLine": GUARDED_LINE,
            }
        ]
        if guarded
        else []
    )
    return {
        "protocolVersion": 1,
        "generationVersion": generation,
        "lifecycleValues": ["idle"],
        "helper": {
            "relativePath": ".local/share/holy-ghostty/agent-state-hook.sh",
            "mode": 0o700,
            "content": "#!/bin/sh\n# fixture v%d\nexit 0\n" % generation,
            "ownershipMarkerPrefix": "# fixture v",
        },
        "hookDocuments": [
            {
                "source": "claude",
                "relativePath": ".claude/settings.json",
                "manualTrust": False,
                "desiredRoot": {
                    "hooks": {
                        "SessionStart": [
                            {
                                "hooks": [
                                    {
                                        "type": "command",
                                        "command": quote + " claude idle fixture",
                                    }
                                ]
                            }
                        ]
                    }
                },
            }
        ],
        "guardedTextDocuments": guarded_documents,
        "exactFiles": [
            {
                "relativePath": ".local/share/holy-ghostty/fixture-adapter.py",
                "mode": 0o600,
                "content": "# fixture v%d\n" % generation,
                "ownershipMarkerPrefix": "# fixture v",
                "ownershipMarkerLine": 0,
                "acceptPriorGeneration": False,
            }
        ],
    }


def request(helper, home, action="install", generation=1, guarded=False, number=1):
    identity = operation_result(helper, number, "bridge.home", {})
    args = {
        "expected_home": identity["home"],
        "uid": identity["uid"],
        "host_boot_id": identity["host_boot_id"],
    }
    if action != "inspect":
        args["action_id"] = str(uuid.uuid4())
    body = json.dumps(
        {
            "action": action,
            "expectedHome": identity["home"],
            "manifest": manifest(identity["home"], generation, guarded),
        }
    ).encode()
    return args, body


def source_with_fault(code):
    original = agent.BRIDGE_PROGRAM
    changed = original.replace(
        '            restore(entry["path"], after)',
        '            restore(entry["path"], after)\n' + code,
    )
    assert changed != original
    source = helper_source()
    assert source.count(repr(original).encode()) == 1
    return source.replace(repr(original).encode(), repr(changed).encode())


class BridgeTests(unittest.TestCase):
    def test_install_replay_remove_preserve_foreign_configuration_and_permissions(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-") as home:
            config = Path(home) / ".claude/settings.json"
            config.parent.mkdir()
            original = {
                "secret": "fixture-private-value",
                "hooks": {
                    "SessionStart": [
                        {"hooks": [{"type": "command", "command": "echo foreign"}]}
                    ]
                },
            }
            config.write_text(json.dumps(original))
            config.chmod(0o640)
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                args, body = request(helper, home)
                identity = str(uuid.uuid4())
                first = operation_result(
                    helper,
                    2,
                    "bridge.install",
                    args,
                    operation_id=identity,
                    order=1,
                    body=body,
                )
                self.assertEqual(
                    json.loads(first["stdout"])["state"], "installed", first
                )
                self.assertNotIn(original["secret"], first["stdout"])
                again = operation_result(
                    helper,
                    3,
                    "bridge.install",
                    args,
                    operation_id=identity,
                    order=1,
                    body=body,
                )
                self.assertEqual(first, again)
                self.assertEqual(config.stat().st_mode & 0o777, 0o640)
                self.assertEqual(
                    len(json.loads(config.read_text())["hooks"]["SessionStart"]), 2
                )
                ledger = json.loads(
                    (Path(home) / ".holy-host-link/bridge-transaction.json").read_text()
                )
                self.assertEqual(ledger["state"], "committed")
                self.assertEqual(
                    ledger["entries"], []
                )  # Backups retire once a terminal receipt is durable.
                with self.assertRaises(agent.LinkError) as conflict:
                    operation_result(
                        helper,
                        4,
                        "bridge.install",
                        args,
                        operation_id=identity,
                        order=1,
                        body=body + b" ",
                    )
                self.assertEqual(conflict.exception.code, "conflict")
                remove = json.loads(body)
                remove["action"] = "remove"
                reply = operation_result(
                    helper,
                    5,
                    "bridge.remove",
                    dict(args, action_id=str(uuid.uuid4())),
                    operation_id=str(uuid.uuid4()),
                    order=2,
                    body=json.dumps(remove).encode(),
                )
                self.assertEqual(
                    json.loads(reply["stdout"])["state"], "not-installed", reply
                )
                self.assertEqual(json.loads(config.read_text()), original)
                self.assertFalse(
                    (
                        Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh"
                    ).exists()
                )
            finally:
                helper.close()

    def test_prior_generation_upgrades_in_place_and_foreign_content_still_blocks(self):
        # A helper change ships as a new generation. A host that already runs
        # the previous one must upgrade through this same transaction: its
        # exact-content adapter and its guarded block both carry the older
        # generation in their marker and used to read as someone else's.
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-upgrade-") as home:
            config = Path(home) / ".codex/config.toml"
            config.parent.mkdir()
            original = 'model = "keep"\n'
            config.write_text(original)
            adapter = Path(home) / ".local/share/holy-ghostty/fixture-adapter.py"
            installed = Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh"
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                args, body = request(helper, home, generation=1, guarded=True)
                first = operation_result(
                    helper,
                    2,
                    "bridge.install",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=1,
                    body=body,
                )
                self.assertEqual(
                    json.loads(first["stdout"])["state"], "installed", first
                )
                self.assertEqual(
                    config.read_text(),
                    "# fixture-config v1\n" + GUARDED_LINE + "\n\n" + original,
                )

                args, body = request(
                    helper, home, action="inspect", generation=2, guarded=True, number=3
                )
                probed = operation_result(helper, 4, "bridge.probe", args, body=body)
                self.assertEqual(
                    json.loads(probed["stdout"])["state"], "partial", probed
                )

                args, body = request(helper, home, generation=2, guarded=True, number=5)
                upgraded = operation_result(
                    helper,
                    6,
                    "bridge.install",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=2,
                    body=body,
                )
                self.assertEqual(
                    json.loads(upgraded["stdout"])["state"], "installed", upgraded
                )
                self.assertEqual(
                    installed.read_text(), "#!/bin/sh\n# fixture v2\nexit 0\n"
                )
                self.assertEqual(adapter.read_text(), "# fixture v2\n")
                self.assertEqual(
                    config.read_text(),
                    "# fixture-config v2\n" + GUARDED_LINE + "\n\n" + original,
                )

                # The older marker is not a licence to overwrite: an adapter
                # is executed, so its body must match byte for byte.
                edited = "# fixture v1\nimport os  # not Holy's line\n"
                adapter.write_text(edited)
                args, body = request(helper, home, generation=3, guarded=True, number=7)
                blocked = operation_result(
                    helper,
                    8,
                    "bridge.install",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=3,
                    body=body,
                )
                reply = json.loads(blocked["stdout"])
                self.assertEqual(
                    (reply["ok"], reply["state"]), (False, "blocked"), blocked
                )
                self.assertEqual(adapter.read_text(), edited)
                self.assertEqual(
                    installed.read_text(), "#!/bin/sh\n# fixture v2\nexit 0\n"
                )

                # Nor is an older marker over a line Holy did not write.
                adapter.write_text("# fixture v2\n")
                foreign = (
                    '# fixture-config v1\nnotify = ["someone-else"]\n\n' + original
                )
                config.write_text(foreign)
                args, body = request(helper, home, generation=3, guarded=True, number=9)
                blocked = operation_result(
                    helper,
                    10,
                    "bridge.install",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=4,
                    body=body,
                )
                reply = json.loads(blocked["stdout"])
                self.assertEqual(
                    (reply["ok"], reply["state"]), (False, "blocked"), blocked
                )
                self.assertEqual(config.read_text(), foreign)

                # Removal by the newer manifest restores the user's file.
                config.write_text(
                    "# fixture-config v2\n" + GUARDED_LINE + "\n\n" + original
                )
                args, body = request(
                    helper, home, action="remove", generation=3, guarded=True, number=11
                )
                removed = operation_result(
                    helper,
                    12,
                    "bridge.remove",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=5,
                    body=body,
                )
                self.assertEqual(
                    json.loads(removed["stdout"])["state"], "not-installed", removed
                )
                self.assertEqual(config.read_text(), original)
                self.assertFalse(adapter.exists())
                self.assertFalse(installed.exists())
            finally:
                helper.close()

    def test_killed_transaction_recovers_from_durable_backups_after_helper_restart(
        self,
    ):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-crash-") as home:
            config = Path(home) / ".claude/settings.json"
            config.parent.mkdir()
            original = b'{"secret":"fixture-rollback-secret"}\n'
            config.write_bytes(original)
            identity = str(uuid.uuid4())
            helper = AgentProcess(
                environment=dict(os.environ, HOME=home),
                source=source_with_fault(
                    "            if index == 2: os.kill(os.getpid(), 9)"
                ),
            )
            try:
                args, body = request(helper, home)
                with self.assertRaises(agent.LinkError) as interrupted:
                    operation_result(
                        helper,
                        2,
                        "bridge.install",
                        args,
                        operation_id=identity,
                        order=1,
                        body=body,
                    )
                self.assertEqual(interrupted.exception.code, "outcome_unknown")
                ledger_path = Path(home) / ".holy-host-link/bridge-transaction.json"
                self.assertEqual(
                    json.loads(ledger_path.read_text())["state"], "prepared"
                )
            finally:
                helper.close()
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                repaired = operation_result(
                    helper,
                    1,
                    "mutation.reconcile",
                    dict(
                        args,
                        original_op="bridge.install",
                        original_operation_id=identity,
                    ),
                    body=body,
                )
                self.assertEqual(repaired["status"], "not_applied")
                self.assertEqual(config.read_bytes(), original)
                self.assertFalse(
                    (
                        Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh"
                    ).exists()
                )
                self.assertEqual(
                    json.loads(ledger_path.read_text())["state"], "rolled_back"
                )
                next_result = operation_result(
                    helper,
                    2,
                    "bridge.install",
                    dict(args, action_id=str(uuid.uuid4())),
                    operation_id=str(uuid.uuid4()),
                    order=2,
                    body=body,
                )
                self.assertEqual(
                    json.loads(next_result["stdout"])["state"], "installed"
                )
            finally:
                helper.close()

    def test_lost_completion_reply_proves_the_committed_result_without_reapplying(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-reply-") as home:
            identity = str(uuid.uuid4())
            helper = AgentProcess(
                environment=dict(os.environ, HOME=home),
                source=source_with_fault(
                    "            if index == 3: os.kill(os.getpid(), 9)"
                ),
            )
            try:
                args, body = request(helper, home)
                with self.assertRaises(agent.LinkError) as interrupted:
                    operation_result(
                        helper,
                        2,
                        "bridge.install",
                        args,
                        operation_id=identity,
                        order=1,
                        body=body,
                    )
                self.assertEqual(interrupted.exception.code, "outcome_unknown")
            finally:
                helper.close()
            config = Path(home) / ".claude/settings.json"
            committed_bytes = config.read_bytes()
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                result = operation_result(
                    helper,
                    1,
                    "mutation.reconcile",
                    dict(
                        args,
                        original_op="bridge.install",
                        original_operation_id=identity,
                    ),
                    body=body,
                )
                self.assertEqual(result["status"], "applied")
                self.assertEqual(config.read_bytes(), committed_bytes)
                self.assertEqual(
                    len(json.loads(config.read_text())["hooks"]["SessionStart"]), 1
                )
                ledger = json.loads(
                    (Path(home) / ".holy-host-link/bridge-transaction.json").read_text()
                )
                self.assertEqual(ledger["state"], "committed")
                self.assertEqual(ledger["entries"], [])
            finally:
                helper.close()

    def test_blocked_transaction_cancels_reaps_and_keeps_read_operations_available(
        self,
    ):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-cancel-") as home:
            folder = Path(home) / ".holy-host-link"
            folder.mkdir(mode=0o700)
            descriptor = os.open(folder / "bridge.lock", os.O_CREAT | os.O_RDWR, 0o600)
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                args, body = request(helper, home)
                operation_start(
                    helper,
                    2,
                    "bridge.install",
                    args,
                    budget=10000,
                    operation_id=str(uuid.uuid4()),
                    order=1,
                    body=body,
                )
                while True:
                    frame, _ = helper.frame()
                    if frame.get("children", {}).get("live") == "1":
                        break
                result = operation_result(
                    helper, 3, "worker.preflight", {"directory": home}
                )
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
                        self.assertEqual(
                            frame["children"]["started"], frame["children"]["reaped"]
                        )
                        break
                self.assertFalse((folder / "bridge-transaction.json").exists())
                self.assertFalse(
                    (
                        Path(home) / ".local/share/holy-ghostty/agent-state-hook.sh"
                    ).exists()
                )
            finally:
                helper.close()
                os.close(descriptor)

    def test_interrupted_recovery_does_not_overwrite_a_later_foreign_edit(self):
        with tempfile.TemporaryDirectory(prefix="holy-p4-bridge-conflict-") as home:
            config = Path(home) / ".claude/settings.json"
            config.parent.mkdir()
            config.write_text('{"foreign":"before"}')
            identity = str(uuid.uuid4())
            helper = AgentProcess(
                environment=dict(os.environ, HOME=home),
                source=source_with_fault(
                    "            if index == 2: os.kill(os.getpid(), 9)"
                ),
            )
            try:
                args, body = request(helper, home)
                with self.assertRaises(agent.LinkError):
                    operation_result(
                        helper,
                        2,
                        "bridge.install",
                        args,
                        operation_id=identity,
                        order=1,
                        body=body,
                    )
            finally:
                helper.close()
            later = b'{"foreign":"later-edit"}'
            config.write_bytes(later)
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                with self.assertRaises(agent.LinkError) as unresolved:
                    operation_result(
                        helper,
                        1,
                        "mutation.reconcile",
                        dict(
                            args,
                            original_op="bridge.install",
                            original_operation_id=identity,
                        ),
                        body=body,
                    )
                self.assertEqual(unresolved.exception.code, "outcome_unknown")
                self.assertEqual(config.read_bytes(), later)
                ledger = json.loads(
                    (Path(home) / ".holy-host-link/bridge-transaction.json").read_text()
                )
                self.assertEqual(ledger["state"], "prepared")
                self.assertTrue(ledger["entries"])
                read = operation_result(
                    helper, 2, "worker.preflight", {"directory": home}
                )
                self.assertEqual(read["exists"], "true")
            finally:
                helper.close()


class ShoggothBridgeTests(unittest.TestCase):
    def test_selected_setup_and_readiness_use_wrappers_without_model_or_auth_calls(
        self,
    ):
        from unittest.mock import patch
        from test_readiness import bridge

        with tempfile.TemporaryDirectory(prefix="holy-shoggoth-bridge-") as home:
            home = str(Path(home).resolve())
            with closing(
                AgentProcess(environment=dict(os.environ, HOME=home))
            ) as helper:
                args, body = request(helper, home)
                document = json.loads(body)
                manifest = document["manifest"]
                manifest.update(
                    selectedRuntime="shoggoth",
                    hookDocuments=[],
                    guardedTextDocuments=[],
                    exactFiles=[],
                    nativeCapabilities=[
                        dict(
                            runtime="shoggoth",
                            executable="holy-shoggoth",
                            release="bundled CLI",
                            unavailable=["backend-authentication-and-live-events"],
                        )
                    ],
                )
                for relative in (
                    ".local/bin/holy-shoggoth",
                    ".local/bin/shoggoth",
                    ".local/share/holy-ghostty/holy-agent-state",
                ):
                    manifest["exactFiles"].append(
                        dict(
                            id="shoggoth",
                            relativePath=relative,
                            mode=0o700,
                            content="#!/bin/sh\n# Holy Shoggoth wrapper generation 1\nexit 0\n",
                            ownershipMarkerPrefix="# Holy Shoggoth wrapper generation ",
                            ownershipMarkerLine=1,
                            acceptPriorGeneration=True,
                        )
                    )
                installed = operation_result(
                    helper,
                    2,
                    "bridge.install",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=1,
                    body=json.dumps(document).encode(),
                )
                self.assertEqual(json.loads(installed["stdout"])["state"], "installed")
                probe = dict(
                    manifest=manifest,
                    directory=home,
                    budgetMs=16000,
                    readinessExecutables={
                        "holy-shoggoth": home + "/.local/bin/holy-shoggoth"
                    },
                )
                calls = []

                def help_only(argv, *_args, **_kwargs):
                    calls.append(argv)
                    return 0, b"usage: holy-shoggoth --session --loom"

                with patch.object(bridge, "readiness_run", side_effect=help_only):
                    row = bridge.readiness_snapshot(probe, home)["runtimes"][0]
                self.assertEqual(
                    calls, [[home + "/.local/bin/holy-shoggoth", "--help"]]
                )
                self.assertEqual(row["integration"]["state"], "healthy")
                self.assertEqual(row["binary"]["code"], "cli_help_verified")
                self.assertEqual(row["authentication"]["state"], "unavailable")
                self.assertEqual(row["hooks"]["state"], "unavailable")
                Path(home + "/.local/bin/shoggoth").write_text("foreign")
                refused = operation_result(
                    helper,
                    3,
                    "bridge.install",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=2,
                    body=json.dumps(document).encode(),
                )
                self.assertFalse(json.loads(refused["stdout"])["ok"])
                self.assertEqual(
                    Path(home + "/.local/bin/shoggoth").read_text(), "foreign"
                )


class OpenCodeBridgeTests(unittest.TestCase):
    PLUGIN = ".config/opencode/plugins/holy-agent-state.ts"

    def run_bridge(
        self, home, action="install", generation=2, environment=None, content=None
    ):
        home = str(Path(home).resolve())
        # The suite's own private home names an XDG folder; this one uses the defaults.
        environment = {
            "XDG_CONFIG_HOME": "",
            "OPENCODE_CONFIG_DIR": "",
            **(environment or {}),
        }
        with closing(
            AgentProcess(environment=dict(os.environ, HOME=home, **environment))
        ) as helper:
            args, body = request(helper, home, action=action, generation=generation)
            document = json.loads(body)
            document["manifest"].update(
                selectedRuntime="opencode",
                hookDocuments=[],
                guardedTextDocuments=[],
                exactFiles=[
                    dict(
                        id="opencode",
                        relativePath=self.PLUGIN,
                        mode=0o600,
                        content=content
                        or "// opencode fixture v%d\nexport default {}\n" % generation,
                        ownershipMarkerPrefix="// opencode fixture v",
                        ownershipMarkerLine=0,
                        acceptPriorGeneration=True,
                    )
                ],
            )
            identity = (
                {}
                if action == "inspect"
                else {"operation_id": str(uuid.uuid4()), "order": 1}
            )
            operation = "bridge.probe" if action == "inspect" else "bridge." + action
            result = operation_result(
                helper,
                2,
                operation,
                args,
                **identity,
                body=json.dumps(document).encode(),
            )
            return json.loads(result["stdout"])

    def test_selected_setup_replaces_the_previous_plugin_and_removal_leaves_other_configuration(
        self,
    ):
        with tempfile.TemporaryDirectory(prefix="holy-opencode-bridge-") as home:
            plugin = Path(home) / self.PLUGIN
            plugin.parent.mkdir(parents=True)
            plugin.write_text(
                "// opencode fixture v1\nexport const previousPluginInterface = 1\n"
            )
            plugin.chmod(0o600)
            foreign = {
                Path(home) / ".config/opencode/opencode.json": '{"model":"keep"}',
                plugin.parent / "someone-else.ts": "export default 1\n",
                Path(home) / ".claude/settings.json": '{"keep":true}',
            }
            for path, text in foreign.items():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            self.assertEqual(self.run_bridge(home)["state"], "installed")
            self.assertEqual(
                plugin.read_text(), "// opencode fixture v2\nexport default {}\n"
            )
            self.assertEqual(plugin.stat().st_mode & 0o777, 0o600)
            self.assertTrue(self.run_bridge(home, action="remove")["ok"])
            self.assertFalse(plugin.exists())
            self.assertEqual({path: path.read_text() for path in foreign}, foreign)

    def test_current_generation_alternate_helper_is_owned_but_edits_are_not(self):
        with tempfile.TemporaryDirectory(prefix="holy-opencode-bridge-") as home:
            home = str(Path(home).resolve())
            plugin = Path(home) / self.PLUGIN
            plugin.parent.mkdir(parents=True)
            remote = home + "/.local/share/holy-ghostty/agent-state-hook.sh"
            local = (
                home + "/Library/Application Support/Holy Ghostty/agent-state-hook.sh"
            )
            expected = (
                "// opencode fixture v2\nconst helperPath = "
                + json.dumps(remote)
                + "\n"
            )
            alternate = expected.replace(remote, local)
            plugin.write_text(alternate)
            inspected = self.run_bridge(home, action="inspect", content=expected)
            self.assertTrue(inspected["ok"], inspected)
            self.assertEqual(plugin.read_text(), alternate)
            self.assertEqual(
                self.run_bridge(home, content=expected)["state"], "installed"
            )
            self.assertEqual(plugin.read_text(), expected)
            plugin.write_text(alternate + "// custom\n")
            refused = self.run_bridge(home, content=expected)
            self.assertFalse(refused["ok"])
            self.assertEqual(plugin.read_text(), alternate + "// custom\n")

    def test_a_foreign_plugin_or_custom_configuration_folder_is_never_written(self):
        with tempfile.TemporaryDirectory(prefix="holy-opencode-bridge-") as home:
            plugin = Path(home) / self.PLUGIN
            for variable in ("OPENCODE_CONFIG_DIR", "XDG_CONFIG_HOME"):
                with self.subTest(variable=variable):
                    reply = self.run_bridge(
                        home, environment={variable: home + "/elsewhere"}
                    )
                    self.assertEqual(
                        (reply["ok"], reply["outcome"]), (False, "not_applied")
                    )
                    self.assertIn("Custom CLI configuration", reply["message"])
                    self.assertFalse(plugin.exists())
                    self.assertFalse((Path(home) / "elsewhere").exists())
            plugin.parent.mkdir(parents=True)
            plugin.write_text("export default 1\n")
            reply = self.run_bridge(home)
            self.assertFalse(reply["ok"])
            self.assertIn("contains a different file", reply["message"])
            self.assertEqual(plugin.read_text(), "export default 1\n")


class AntigravityBridgeTests(unittest.TestCase):
    def test_install_upgrade_remove_preserves_foreign_groups_and_retires_disabled_legacy(
        self,
    ):
        with tempfile.TemporaryDirectory(prefix="holy-agy-bridge-") as home:
            home = str(Path(home).resolve())
            config = Path(home) / ".gemini/config/hooks.json"
            config.parent.mkdir(parents=True)
            foreign = {
                "agent-do": {"Stop": [{"command": "keep-agent-do"}]},
                "personal-hooks": {
                    "enabled": False,
                    "PreInvocation": [{"command": "keep-personal"}],
                },
            }
            legacy = {
                "enabled": False,
                "SessionStart": [{"command": "python3 /old/gemini-hook-bridge.py"}],
            }
            config.write_text(
                json.dumps(dict(foreign, **{"holy-and-agent-do": legacy}))
            )
            config.chmod(0o640)
            with closing(
                AgentProcess(environment=dict(os.environ, HOME=home))
            ) as helper:
                args, body = request(helper, home)
                document = json.loads(body)
                adapter = (
                    Path(home) / ".local/share/holy-ghostty/antigravity-state-hook.py"
                )
                command = "/usr/bin/python3 '" + str(adapter) + "'"
                handler = {"type": "command", "command": command}
                group = {
                    event: [handler]
                    for event in ("SessionStart", "PreInvocation", "Stop")
                }
                group.update(
                    PreToolUse=[{"matcher": ".*", "hooks": [handler]}],
                    PostToolUse=[{"matcher": "*", "hooks": [handler]}],
                )
                spec = document["manifest"]
                spec.update(
                    selectedRuntime="antigravity",
                    hookDocuments=[
                        {
                            "source": "gemini",
                            "relativePath": ".gemini/config/hooks.json",
                            "desiredRoot": {"holy-ghostty": group},
                            "manualTrust": False,
                        }
                    ],
                    exactFiles=[
                        {
                            "relativePath": ".local/share/holy-ghostty/antigravity-state-hook.py",
                            "mode": 0o700,
                            "content": "#!/usr/bin/python3\n# fixture-agy v1\nprint('{}')\n",
                            "ownershipMarkerPrefix": "# fixture-agy v",
                            "ownershipMarkerLine": 1,
                            "acceptPriorGeneration": False,
                        }
                    ],
                )
                for generation in (1, 2):
                    if generation == 2:
                        adapter.chmod(0o600)
                    spec["generationVersion"] = generation
                    spec["helper"]["content"] = (
                        "#!/bin/sh\n# fixture v%d\nexit 0\n" % generation
                    )
                    spec["exactFiles"][0]["content"] = (
                        "#!/usr/bin/python3\n# fixture-agy v%d\nprint('{}')\n"
                        % generation
                    )
                    response = operation_result(
                        helper,
                        generation + 1,
                        "bridge.install",
                        args,
                        operation_id=str(uuid.uuid4()),
                        order=generation,
                        body=json.dumps(document).encode(),
                    )
                    self.assertEqual(
                        json.loads(response["stdout"])["state"], "installed", response
                    )
                    self.assertEqual(
                        json.loads(config.read_text()),
                        dict(foreign, **{"holy-ghostty": group}),
                    )
                    self.assertEqual(adapter.stat().st_mode & 0o777, 0o700)
                    self.assertEqual(config.stat().st_mode & 0o777, 0o640)
                document["action"] = "remove"
                response = operation_result(
                    helper,
                    4,
                    "bridge.remove",
                    dict(args, action_id=str(uuid.uuid4())),
                    operation_id=str(uuid.uuid4()),
                    order=3,
                    body=json.dumps(document).encode(),
                )
                self.assertEqual(
                    json.loads(response["stdout"])["state"], "not-installed"
                )
                self.assertEqual(json.loads(config.read_text()), foreign)
                self.assertFalse(adapter.exists())

    def test_active_legacy_and_foreign_named_groups_are_not_removed(self):
        from test_readiness import bridge

        helper = "/fixture/.local/share/holy-ghostty/agent-state-hook.sh"
        for legacy in (
            {"enabled": True, "Stop": [{"command": "gemini-hook-bridge.py"}]},
            {"enabled": False, "Stop": [{"command": "personal-command"}]},
        ):
            root = {"holy-and-agent-do": legacy, "agent-do": {"arbitrary": "keep"}}
            self.assertEqual(
                bridge.merge_hook_document(root, {}, helper, "gemini", [], True), root
            )
        with self.assertRaises(bridge.Blocked):
            bridge.merge_hook_document(
                {"holy-ghostty": {"Stop": [{"command": "foreign"}]}},
                {},
                helper,
                "gemini",
                [],
                True,
            )

    def test_sibling_application_support_and_local_share_hooks_migrate_without_stacking_or_accepting_foreign(
        self,
    ):
        from test_readiness import bridge

        app_helper = (
            "/Users/studio/Library/Application Support/Holy Ghostty/agent-state-hook.sh"
        )
        xdg_helper = "/Users/studio/.local/share/holy-ghostty/agent-state-hook.sh"
        other_helper = (
            "/Users/other/Library/Application Support/Holy Ghostty/agent-state-hook.sh"
        )

        self.assertEqual(bridge.alternate_helper_path(xdg_helper), app_helper)
        self.assertEqual(bridge.alternate_helper_path(app_helper), xdg_helper)
        self.assertEqual(
            bridge.alternate_helper_path(
                "/Users/studio/foo/../.local/share/holy-ghostty/agent-state-hook.sh"
            ),
            app_helper,
        )
        self.assertIsNone(bridge.alternate_helper_path("/tmp/Holy/agent-state-hook.sh"))
        self.assertIsNone(
            bridge.alternate_helper_path(
                "/.local/share/holy-ghostty/agent-state-hook.sh"
            )
        )
        self.assertIsNone(
            bridge.alternate_helper_path(
                "/Library/Application Support/Holy Ghostty/agent-state-hook.sh"
            )
        )

        # owned_hook accepts both sibling helper paths for the same home, while rejecting another home or foreign command.
        lifecycles = {"idle", "working", "finished"}
        app_claude_cmd = "'" + app_helper + "' claude working user-prompt --native"
        xdg_claude_cmd = "'" + xdg_helper + "' claude working user-prompt --native"
        other_claude_cmd = "'" + other_helper + "' claude working user-prompt --native"
        self.assertTrue(
            bridge.owned_hook(app_claude_cmd, xdg_helper, "claude", lifecycles)
        )
        self.assertTrue(
            bridge.owned_hook(xdg_claude_cmd, app_helper, "claude", lifecycles)
        )
        self.assertFalse(
            bridge.owned_hook(other_claude_cmd, xdg_helper, "claude", lifecycles)
        )
        self.assertFalse(
            bridge.owned_hook(
                "echo " + app_claude_cmd, xdg_helper, "claude", lifecycles
            )
        )

        existing_claude = {
            "hooks": {
                "UserPromptSubmit": [
                    {
                        "hooks": [
                            {"type": "command", "command": app_claude_cmd},
                            {"type": "command", "command": "keep-foreign"},
                        ]
                    }
                ]
            }
        }
        desired_claude = {
            "hooks": {
                "UserPromptSubmit": [
                    {"hooks": [{"type": "command", "command": xdg_claude_cmd}]}
                ]
            }
        }
        merged_claude = bridge.merge_hook_document(
            existing_claude, desired_claude, xdg_helper, "claude", lifecycles, False
        )
        commands = [
            h["command"]
            for g in merged_claude["hooks"]["UserPromptSubmit"]
            for h in g["hooks"]
        ]
        self.assertEqual(commands, [xdg_claude_cmd, "keep-foreign"])

        # merge_antigravity_document upgrades Application Support -> .local/share (and vice versa),
        # while still requiring canonical command in desired["holy-ghostty"] and rejecting foreign existing commands.
        app_agy_cmd = "/usr/bin/python3 '/Users/studio/Library/Application Support/Holy Ghostty/antigravity-state-hook.py'"
        xdg_agy_cmd = "/usr/bin/python3 '/Users/studio/.local/share/holy-ghostty/antigravity-state-hook.py'"
        other_agy_cmd = "/usr/bin/python3 '/Users/other/Library/Application Support/Holy Ghostty/antigravity-state-hook.py'"
        existing_agy = {
            "agent-do": {"Stop": [{"command": "keep-agent-do"}]},
            "holy-ghostty": {"Stop": [{"type": "command", "command": app_agy_cmd}]},
        }
        desired_agy = {
            "holy-ghostty": {"Stop": [{"type": "command", "command": xdg_agy_cmd}]}
        }
        merged_agy = bridge.merge_antigravity_document(
            existing_agy, desired_agy, xdg_helper, False
        )
        self.assertEqual(merged_agy["holy-ghostty"], desired_agy["holy-ghostty"])
        self.assertEqual(merged_agy["agent-do"], existing_agy["agent-do"])
        removed_agy = bridge.merge_antigravity_document(
            existing_agy, desired_agy, xdg_helper, True
        )
        self.assertEqual(removed_agy, {"agent-do": existing_agy["agent-do"]})

        with self.assertRaises(bridge.Blocked) as non_canonical_desired:
            bridge.merge_antigravity_document(
                {},
                {
                    "holy-ghostty": {
                        "Stop": [{"type": "command", "command": app_agy_cmd}]
                    }
                },
                xdg_helper,
                False,
            )
        self.assertEqual(non_canonical_desired.exception.code, "invalid-manifest")

        with self.assertRaises(bridge.Blocked) as foreign_existing:
            bridge.merge_antigravity_document(
                {
                    "holy-ghostty": {
                        "Stop": [{"type": "command", "command": other_agy_cmd}]
                    }
                },
                desired_agy,
                xdg_helper,
                False,
            )
        self.assertEqual(foreign_existing.exception.code, "invalid-hooks")

        # End-to-end AgentProcess inspect + install when hooks on disk point to Application Support.
        with tempfile.TemporaryDirectory(prefix="holy-dual-role-bridge-") as raw_home:
            home = str(Path(raw_home).resolve())
            agy_config = Path(home) / ".gemini/config/hooks.json"
            agy_config.parent.mkdir(parents=True)
            local_adapter = (
                Path(home)
                / "Library/Application Support/Holy Ghostty/antigravity-state-hook.py"
            )
            local_cmd = "/usr/bin/python3 '" + str(local_adapter) + "'"
            agy_config.write_text(
                json.dumps(
                    {
                        "holy-ghostty": {
                            "Stop": [{"type": "command", "command": local_cmd}]
                        }
                    }
                )
            )
            with closing(AgentProcess(environment=dict(os.environ, HOME=home))) as proc:
                args, body = request(proc, home, action="inspect")
                document = json.loads(body)
                remote_adapter = (
                    Path(home) / ".local/share/holy-ghostty/antigravity-state-hook.py"
                )
                remote_cmd = "/usr/bin/python3 '" + str(remote_adapter) + "'"
                handler = {"type": "command", "command": remote_cmd}
                group = {"Stop": [handler]}
                document["manifest"].update(
                    selectedRuntime="antigravity",
                    hookDocuments=[
                        {
                            "source": "gemini",
                            "relativePath": ".gemini/config/hooks.json",
                            "desiredRoot": {"holy-ghostty": group},
                            "manualTrust": False,
                        }
                    ],
                    exactFiles=[
                        {
                            "relativePath": ".local/share/holy-ghostty/antigravity-state-hook.py",
                            "mode": 0o700,
                            "content": "#!/usr/bin/python3\n# fixture-agy v1\nprint('{}')\n",
                            "ownershipMarkerPrefix": "# fixture-agy v",
                            "ownershipMarkerLine": 1,
                            "acceptPriorGeneration": False,
                        }
                    ],
                )
                probed = operation_result(
                    proc, 2, "bridge.probe", args, body=json.dumps(document).encode()
                )
                self.assertEqual(
                    json.loads(probed["stdout"])["state"], "partial", probed
                )
                document["action"] = "install"
                install_args = dict(args, action_id=str(uuid.uuid4()))
                installed = operation_result(
                    proc,
                    3,
                    "bridge.install",
                    install_args,
                    operation_id=str(uuid.uuid4()),
                    order=1,
                    body=json.dumps(document).encode(),
                )
                self.assertEqual(
                    json.loads(installed["stdout"])["state"], "installed", installed
                )
                self.assertEqual(
                    json.loads(agy_config.read_text()), {"holy-ghostty": group}
                )


class CodexNotifyPreservationTests(unittest.TestCase):
    def setUp(self):
        from test_readiness import bridge

        self.bridge = bridge
        self.adapter = '/Users/fixture/"Holy"\\星/holy-codex-turn-complete.py'
        self.declaration = {
            "id": "codex-notify-config",
            "guardedTopLevelKey": "notify",
            "ownershipMarker": "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify-config.v20",
            "desiredLine": "notify = [" + bridge.notify_json(self.adapter) + "]",
        }

    def merge(self, text, remove=False):
        return self.bridge.merge_guarded_text(text, self.declaration, remove, 20)[0]

    def test_generic_and_computer_use_round_trip_without_touching_tables_or_multiline_strings(
        self,
    ):
        for line in (
            'notify = ["terminal-notifier"]',
            'notify = ["mine"] # holy-codex-turn-complete.py',
            "  'notify' = [ 'my notifier', '', 'arg', ] # keep this",
            r'"notify" = ["/x/\u0041\U0001F31F/prog", "a\\b\"c"] # keep',
            'notify = ["/x/OtherClient", "turn-ended"]',
            'notify = ["/x/SkyComputerUseClient", "turn-ended"]',
            "  'notify' = [ '/x/SkyComputerUseClient', 'turn-ended', ] # keep",
        ):
            for suffix in (
                "",
                "\n",
                "\r\n[tui]\r\nnotify = ['table-only']\r\n",
                "\n[tui]\nnotify = ['table-only']\n",
            ):
                with self.subTest(line=line, suffix=suffix):
                    prefix = (
                        'developer_instructions = """\n' + line + '\n"""\n# user\r\n'
                    )
                    original = prefix + line + suffix
                    installed = self.merge(original)
                    self.assertTrue(installed.startswith(prefix))
                    self.assertEqual(self.merge(installed), installed)
                    self.assertEqual(self.merge(installed, remove=True), original)

    def test_modified_wrappers_and_invalid_assignments_fail_closed(self):
        original = "notify = ['my-notifier', 'keep'] # exact"
        installed = self.merge(original)
        for changed in (
            installed.replace("--previous-notify", "--other"),
            installed.replace("holy-codex-turn-complete.py", "foreign.py"),
            installed.replace("wrap.v1 (", "wrap.v1 (!"),
            installed.replace("keep", "changed"),
        ):
            with self.subTest(changed=changed), self.assertRaises(self.bridge.Blocked):
                self.merge(changed, remove=True)
        for line in (
            "notify = []",
            'notify = ["", "arg"]',
            'notify = ["a", 42]',
            'notify = ["a" "b"]',
            'notify = ["a"] junk',
            'notify = ["a", "holy-codex-turn-complete.py"]',
            r'notify = ["holy\u002dcodex-turn-complete.py"]',
            'notify.command = "mine"',
            '[notify]\ncommand = "mine"',
            'notify = [\n"a"\n]',
            'notify = ["a"]\nnotify = ["b"]',
            r'notify = ["a\q"]',
        ):
            with self.subTest(line=line), self.assertRaises(self.bridge.Blocked):
                self.merge(line)

    def test_remote_transaction_installs_and_restores_user_notifier(self):
        with tempfile.TemporaryDirectory(prefix="holy-notify-config-") as home:
            config = Path(home, ".codex/config.toml")
            config.parent.mkdir()
            original = "# user\n  'notify' = ['custom notifier', 'argument', ] # preserve\n[tui]\nnotifications = true\n"
            config.write_text(original)
            helper = AgentProcess(environment=dict(os.environ, HOME=home))
            try:
                args, raw = request(helper, home, generation=20)
                body = json.loads(raw)
                body["manifest"]["guardedTextDocuments"] = [
                    dict(self.declaration, relativePath=".codex/config.toml")
                ]
                reply = operation_result(
                    helper,
                    2,
                    "bridge.install",
                    args,
                    operation_id=str(uuid.uuid4()),
                    order=1,
                    body=json.dumps(body).encode(),
                )
                self.assertEqual(
                    json.loads(reply["stdout"])["state"], "installed", reply
                )
                self.assertIn("codex-notify-wrap.v1", config.read_text())
                body["action"] = "remove"
                reply = operation_result(
                    helper,
                    3,
                    "bridge.remove",
                    dict(args, action_id=str(uuid.uuid4())),
                    operation_id=str(uuid.uuid4()),
                    order=2,
                    body=json.dumps(body).encode(),
                )
                self.assertEqual(
                    json.loads(reply["stdout"])["state"], "not-installed", reply
                )
                self.assertEqual(config.read_text(), original)
            finally:
                helper.close()

    def test_external_sky_delegation_is_preserved(self):
        line = (
            'notify = ["/x/SkyComputerUseClient", "turn-ended", "--previous-notify", '
            + self.bridge.notify_json(self.bridge.notify_json([self.adapter]))
            + "]"
        )
        self.assertEqual(self.merge(line), line)
        self.assertEqual(self.merge(line, remove=True), line)

    def test_droid_importer_metadata_and_shared_matcher_group_readiness(self):
        helper = "/Users/fixture/.local/share/holy-ghostty/agent-state-hook.sh"
        holy_cmd = "'" + helper + "' droid idle session-start --native --observer"
        desired = {
            "hooks": {
                "SessionStart": [
                    {"hooks": [{"type": "command", "command": holy_cmd, "timeout": 5}]}
                ]
            }
        }
        existing = {
            "hooks": {
                "SessionStart": [
                    {
                        "hooks": [
                            {
                                "type": "command",
                                "command": "agent-do-session-start.py",
                                "timeout": 10,
                            }
                        ]
                    }
                ],
                "PostToolUse": [
                    {"matcher": "Write|Edit", "hooks": [{"type": "command"}]}
                ],
                "claudeHooksImported": True,
                "importedClaudeHooks": ["echo imported"],
            }
        }
        merged = self.bridge.merge_hook_document(
            existing,
            desired,
            helper,
            "droid",
            {"idle", "working", "finished", "ended"},
            False,
        )
        self.assertIs(merged["hooks"]["claudeHooksImported"], True)
        self.assertEqual(merged["hooks"]["importedClaudeHooks"], ["echo imported"])
        self.assertEqual(
            self.bridge.merge_hook_document(
                merged,
                desired,
                helper,
                "droid",
                {"idle", "working", "finished", "ended"},
                True,
            ),
            existing,
        )
        with tempfile.TemporaryDirectory(prefix="holy-droid-readiness-") as raw_home:
            home = str(Path(raw_home).resolve())
            settings = Path(home, ".factory/settings.json")
            settings.parent.mkdir()
            # agent-do appends its command into an existing empty-matcher group when installed second.
            shared = {
                "hooks": {
                    "SessionStart": [
                        {
                            "hooks": [
                                {"type": "command", "command": holy_cmd, "timeout": 5},
                                {
                                    "type": "command",
                                    "command": "python3 ~/.agent-do/hooks/droid/agent-do-session-start.py",
                                    "timeout": 10,
                                },
                            ]
                        }
                    ],
                    "claudeHooksImported": True,
                    "importedClaudeHooks": ["echo imported"],
                }
            }
            settings.write_text(json.dumps(shared))
            declaration = {
                "source": "droid",
                "relativePath": ".factory/settings.json",
                "desiredRoot": desired,
            }
            self.assertTrue(self.bridge.readiness_hook_document(declaration, home))
        for invalid in (
            {"hooks": {"claudeHooksImported": 1}},
            {"hooks": {"importedClaudeHooks": [1]}},
        ):
            with self.assertRaises(self.bridge.Blocked):
                self.bridge.checked_hook_root(invalid, "Droid config", "droid")
        with self.assertRaises(self.bridge.Blocked):
            self.bridge.checked_hook_root(
                {"hooks": {"claudeHooksImported": True}}, "Claude config", "claude"
            )


if __name__ == "__main__":
    unittest.main()
