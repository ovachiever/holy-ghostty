"""Recorded native-process evidence and private UNIX socket reachability fixtures."""
import importlib.util
import base64
import json
import io
import os
import subprocess
from contextlib import redirect_stdout, redirect_stderr
import shlex
import socket
import tempfile
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[2] / "Sources/HolyGhostty/Remote/HostLink/holy_host_hook.py"
SPEC = importlib.util.spec_from_file_location("holy_hook", SOURCE)
hook = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(hook)


class HookOwnershipTests(unittest.TestCase):
    def test_new_runtime_sources_require_their_own_native_process(self):
        for source, name in (("droid", "droid"), ("cursor", "cursor-agent"), ("amp", "amp")):
            with self.subTest(source=source):
                self.facts["@holy_runtime"] = source
                self.rows[300]["name"] = name
                identity = "T-019b1234-5678-7abc-9def-0123456789ab" if source == "amp" else "native-session"
                owner = self.bind(source, identity)
                self.assertTrue(owner.startswith("v1|" + source + "|"))
                self.assertTrue(owner.endswith("|" + identity))
                self.rows[300]["name"] = "claude"
                with self.assertRaises(hook.HookRefused):
                    self.bind(source, identity)

    def test_cursor_generic_agent_requires_cursor_installation_path(self):
        self.facts["@holy_runtime"] = "cursor"
        self.rows[300]["name"] = "agent"
        for command in ("agent", "/usr/local/bin/agent", "/unrelated/agent"):
            self.rows[300]["command"] = command
            with self.assertRaises(hook.HookRefused):
                self.bind("cursor")
        self.rows[300]["command"] = "/Users/fixture/.local/share/cursor-agent/versions/2026.12.15/agent"
        self.assertTrue(self.bind("cursor").startswith("v1|cursor|"))

    def test_cursor_identity_precedence_and_bounded_metadata(self):
        with patch.dict(os.environ, {"CURSOR_SESSION_ID": "environment-session"}):
            self.assertEqual(hook.hook_native_metadata({}, "cursor")["conversation"], "environment-session")
            self.assertEqual(hook.hook_native_metadata({"session_id": "session"}, "cursor")["conversation"], "session")
            result = hook.hook_native_metadata({"session_id": "session", "conversation_id": "conversation",
                "prompt": "PRIVATE", "tool_input": {"secret": "PRIVATE"}}, "cursor")
            self.assertEqual(result, {"conversation": "conversation"})
            with self.assertRaises(hook.HookRefused):
                hook.hook_native_metadata({"conversation_id": "bad identity"}, "cursor")
            with self.assertRaises(hook.HookRefused):
                hook.hook_native_metadata({"conversation_id": "child", "parent_session_id": "root"}, "cursor")

    def test_manna_workers_admit_without_options_and_stamp_after_native_ownership(self):
        for source, runtime in (("codex", "codex"), ("gemini", "agy"), ("claude", "claude")):
            for name, path in (("manna-worker-mn-a1b2c3-12345678", "/repo"),
                               ("manual", "/repo/.dev/worktrees/manna-mn-a1b2c3/src")):
                with self.subTest(source=source, name=name):
                    self.facts.update({"@holy_runtime": "", "@holy_agent_state_owner_v1": "",
                                       "session_name": name, "pane_current_path": path})
                    self.rows[300]["name"] = runtime
                    self.admit(source)
                    options = self.published_options()
                    self.assertEqual(options["@holy_agent_state_owner_v1"], "holy")
                    self.assertEqual(options["@holy_runtime"], "antigravity" if source == "gemini" else source)
                    self.assertIn("root-conversation", options["@holy_harness_identity_v1"])
                    self.rows[300]["tty"] = "ttys999"
                    with self.assertRaises(hook.HookRefused):
                        self.admit(source)
                    self.assertEqual(self.transactions, [])
                    self.rows[300]["tty"] = "ttys003"

    def test_unrelated_or_malformed_worker_names_and_worktrees_remain_unmanaged(self):
        self.facts.update({"@holy_runtime": "", "@holy_agent_state_owner_v1": ""})
        for name in ("ordinary", "manna-worker-mn-abcdefg", "manna-worker-mn-123456-oops"):
            for path in ("/repo", "/repo/xdev/worktrees/manna-mn-123456", "/repo/.dev/worktrees/manna-mn-1234567"):
                self.facts.update(session_name=name, pane_current_path=path)
                with self.assertRaises(hook.HookRefused):
                    self.bind()

    def test_antigravity_schedule_is_bounded_and_uses_native_ownership_guard(self):
        self.facts["@holy_runtime"] = "antigravity"
        self.rows[300]["name"] = "agy"
        payload = {"session_id": "root-conversation", "hook_event_name": "PostToolUse",
                   "watcher": {"delaySeconds": 30, "prompt": "PRIVATE"}}
        metadata = hook.hook_native_metadata(payload, "gemini")
        self.assertEqual(metadata["watcher"], {"delaySeconds": 30})
        self.admit("gemini", metadata=metadata)
        self.assertEqual(self.published_options()["@holy_watcher_v1"], "v1|gemini|watching|30300|loop-wakeup")
        self.assertIn("@holy_hook_owner_v1", self.transactions[-1][-3])
        self.assertNotIn("PRIVATE", str(self.transactions))
        payload["watcher"] = {"stop": True}
        self.admit("gemini", metadata=hook.hook_native_metadata(payload, "gemini"))
        self.assertIsNone(self.published_options()["@holy_watcher_v1"])
        for invalid in (True, -1, 0, 86401, float("nan"), float("inf"), "30"):
            payload["watcher"] = {"delaySeconds": invalid}
            self.assertNotIn("watcher", hook.hook_native_metadata(payload, "gemini"))
        self.rows[300]["tty"] = "ttys999"
        with self.assertRaises(hook.HookRefused):
            self.admit("gemini", metadata=metadata)
        self.assertEqual(self.transactions, [])

    def test_tool_context_model_is_not_a_new_cli_selection(self):
        payload = {"session_id": "root", "hook_event_name": "PostToolUse", "model": "old-tool-model"}
        self.assertNotIn("model", hook.hook_native_metadata(payload))
        payload["hook_event_name"] = "UserPromptSubmit"
        self.assertEqual(hook.hook_native_metadata(payload)["model"], "old-tool-model")

    def test_late_startup_cannot_repaint_a_running_conversation(self):
        owner = self.bind()
        running = hook.hook_metadata_wire(owner, "codex", 200,
            {"conversation": "root-conversation", "model": "current", "hook_event_name": "UserPromptSubmit"})
        self.assertIsNone(hook.hook_metadata_wire(owner, "codex", 300,
            {"conversation": "root-conversation", "model": "startup-model", "hook_event_name": "SessionStart"}, running))

    def test_status_line_current_directory_is_bounded_native_metadata(self):
        self.assertEqual(hook.hook_native_metadata({"session_id": "root", "workspace": {
            "current_dir": "/project with spaces", "project_dir": "/not-current"}})["cwd"], "/project with spaces")

    def test_subagent_payload_cannot_be_the_first_root_writer(self):
        for field in ("agent_id", "parent_session_id", "subagent"):
            with self.subTest(field=field), self.assertRaises(hook.HookRefused):
                hook.hook_native_metadata({"session_id": "child", field: "parent"})

    def setUp(self):
        self.environment = {"TMUX": "/fixture/private/socket,100,0", "TMUX_PANE": "%3"}
        self.facts = dict.fromkeys(hook.HOOK_FACTS, "")
        self.facts.update({"pid": "100", "start_time": "1700000000", "pane_pid": "200",
            "pane_tty": "/dev/ttys003", "@holy_runtime": "claude", "@holy_agent_state_owner_v1": "holy"})
        self.rows = {
            400: {"pid": 400, "parent": 300, "tty": "??", "start": "hook", "name": "python3"},
            300: {"pid": 300, "parent": 200, "tty": "ttys003", "start": "native-start", "name": "claude"},
            200: {"pid": 200, "parent": 100, "tty": "ttys003", "start": "pane-start", "name": "zsh"},
            100: {"pid": 100, "parent": 1, "tty": "??", "start": "server-start", "name": "tmux"},
        }

    def bind(self, source="claude", conversation="root-conversation", reason="", metadata=None):
        return hook.hook_binding(source, conversation, self.environment, self.facts, self.rows, 400, reason, metadata)

    def end_root(self):
        owner = self.facts[hook.HOOK_OWNER] = self.bind()
        self.facts[hook.HOOK_METADATA] = hook.hook_metadata_wire(owner, "claude", 200,
            {"conversation": "root-conversation", "hook_event_name": "SessionEnd"})
        return owner

    def admit(self, source="claude", conversation="root-conversation", reason="user-prompt", metadata=None, agrees=True):
        self.transactions = []
        def tmux(arguments, **kwargs):
            if arguments[0] == "ps":
                return SimpleNamespace(stdout="/fixture/codex")
            if arguments[3] == "display-message":
                return SimpleNamespace(stdout="".join(self.facts[field] + "\n" for field in hook.HOOK_FACTS))
            self.transactions.append(arguments)
            return SimpleNamespace(stdout=shlex.split(arguments[-2 if agrees else -1])[-1] + "\n")
        with patch.object(hook, "hook_processes", return_value=self.rows), patch.object(hook.subprocess, "run", side_effect=tmux):
            return hook.hook_admit(source, conversation, self.environment, pid=400, metadata=metadata,
                                   observed_ms=300, reason=reason, lifecycle="ended" if reason == "exit" else "idle")

    def published_options(self):
        result = {}
        words = shlex.split(self.transactions[-1][-2])
        for index, word in enumerate(words):
            if word.startswith("@holy_"):
                result[word] = None if words[index - 3] == "-pu" else words[index + 1]
        return result

    def opencode(self, arguments="/fixture/opencode serve --stdio --port 0"):
        """The recorded process shape of `opencode --standalone` 2.5.1 in a pane."""
        self.facts["@holy_runtime"] = "opencode"
        self.rows[300]["name"] = "opencode"
        self.rows[350] = {"pid": 350, "parent": 300, "tty": "??", "start": "private-server", "name": "opencode"}
        self.rows[400]["parent"] = 350
        def ps(argv, **kwargs):
            self.assertEqual(argv[:4], ["ps", "-ww", "-p", "350"])
            return SimpleNamespace(stdout=arguments + "\n")
        return patch.object(hook, "hook_processes", return_value=self.rows), patch.object(hook.subprocess, "run", side_effect=ps)

    def test_opencode_private_server_publishes_for_the_client_on_the_pane(self):
        processes, ps = self.opencode()
        with processes, ps:
            self.assertEqual(hook.hook_opencode_client(400), 300)
        metadata = hook.hook_native_metadata({"session_id": "ses_root", "cwd": "/project", "hook_event_name": "UserPromptSubmit",
            "model": "gpt-6-astra-pro", "effort": {"level": "xhigh"}})
        with patch.object(hook, "hook_opencode_route", return_value=(self.environment, ["tmux", "-S", "/fixture/private/socket"], 300, None)):
            self.admit("opencode", "ses_root", metadata=metadata)
        options = self.published_options()
        self.assertEqual(options[hook.HOOK_OWNER].split("|")[1], "opencode")
        self.assertEqual(options[hook.HOOK_OWNER].split("|")[5], "300")
        self.assertTrue(options[hook.HOOK_OWNER].endswith("|ses_root"))
        self.assertTrue(options["@holy_harness_identity_v1"].startswith("v1|opencode|idle|"))
        self.assertEqual(options["@holy_model_label"], "gpt-6-astra-pro · xhigh")
        self.assertEqual(options["@holy_model_source"], "opencode")
        self.assertEqual(hook.hook_decode_metadata(options[hook.HOOK_METADATA])["cwd"], "/project")

    def test_opencode_shared_service_never_owns_its_birth_pane(self):
        # A service started by the first client is that client's child until
        # the client exits. Only its arguments tell it from a private server.
        for arguments in ("/fixture/opencode serve --service", "/fixture/opencode serve --port 0", "/fixture/opencode",
                          "/fixture/opencode run serve --stdio --port 0 now"):
            processes, ps = self.opencode(arguments)
            with self.subTest(arguments=arguments), processes, ps, self.assertRaisesRegex(hook.HookRefused, "private server"):
                hook.hook_opencode_client(400)

    def test_opencode_nested_or_detached_private_server_is_refused(self):
        processes, ps = self.opencode()
        self.rows[200]["name"] = "claude"
        with processes, ps:
            with self.assertRaisesRegex(hook.HookRefused, "nested"):
                hook.hook_binding("opencode", "ses_root", self.environment, self.facts, self.rows, hook.hook_opencode_client(400))
            self.rows[200]["name"] = "zsh"
            # A private server whose client runs without a terminal, such as
            # `opencode run --standalone` inside another agent's tool.
            self.rows[300]["tty"] = "??"
            with self.assertRaisesRegex(hook.HookRefused, "terminal"):
                hook.hook_binding("opencode", "ses_root", self.environment, self.facts, self.rows, hook.hook_opencode_client(400))
            self.rows[350]["parent"] = 1
            with self.assertRaisesRegex(hook.HookRefused, "ancestry"):
                hook.hook_binding("opencode", "ses_root", self.environment, self.facts, self.rows, hook.hook_opencode_client(400))
            self.rows[350]["name"] = "claude"
            with self.assertRaisesRegex(hook.HookRefused, "ancestry"):
                hook.hook_opencode_client(400)

    def test_openrouter_alias_model_names_are_admitted(self):
        self.assertTrue(hook.hook_model("~anthropic/claude-opus-latest"))
        self.assertFalse(hook.hook_model("unsafe'label"))

    def test_shoggoth_python_ownership_exit_and_fork(self):
        self.facts["@holy_runtime"] = "shoggoth"
        for name in ("python", "python3", "python3.13", "Python", "holy-shoggoth"):
            with self.subTest(name=name):
                self.rows[300]["name"] = name
                self.assertEqual(self.bind("shoggoth").split("|")[5], "300")
        owner = self.facts[hook.HOOK_OWNER] = self.bind("shoggoth")
        model = "studio-base-31b:base (salon)"
        self.assertTrue(hook.hook_model(model))
        self.facts[hook.HOOK_METADATA] = hook.hook_metadata_wire(owner, "shoggoth", 100,
            {"conversation": "root-conversation", "model": model, "cwd": "/project"})
        with self.assertRaises(hook.HookRefused):
            self.bind("shoggoth", "forked", "turn-complete")
        self.admit("shoggoth", reason="exit")
        ended = self.published_options()[hook.HOOK_METADATA]
        decoded = hook.hook_decode_metadata(ended)
        self.assertTrue(decoded["ended"])
        for field in ("model", "model_observed_ms", "effort"):
            self.assertNotIn(field, decoded)
        self.facts[hook.HOOK_METADATA] = ended
        self.assertTrue(self.bind("shoggoth", "forked", "turn-complete").endswith("|forked"))
        with self.assertRaises(hook.HookRefused):
            self.bind("shoggoth", "forked", "prompt")

    def test_shoggoth_rejects_wrong_tty_nested_runtime_and_helper_only(self):
        self.facts["@holy_runtime"] = "shoggoth"
        self.rows[300]["name"] = "python3"
        self.rows[300]["tty"] = "ttys004"
        with self.assertRaises(hook.HookRefused):
            self.bind("shoggoth")
        self.rows[300]["tty"] = "ttys003"
        self.rows[200]["name"] = "codex"
        with self.assertRaises(hook.HookRefused):
            self.bind("shoggoth")
        self.rows[200]["name"] = "zsh"
        self.rows[300]["name"] = "sh"
        with self.assertRaises(hook.HookRefused):
            self.bind("shoggoth")
        self.facts["@holy_runtime"] = "claude"
        self.rows[300]["name"] = "python3"
        with self.assertRaises(hook.HookRefused):
            self.bind("claude")

    def test_ended_root_can_handover_on_same_process_start_or_prompt(self):
        previous = self.end_root()
        for reason, event in (("session-start", "SessionStart"), ("user-prompt", "UserPromptSubmit")):
            for metadata in (None, {"hook_event_name": event}):
                with self.subTest(reason=reason, metadata=metadata):
                    owner = self.bind(conversation="next", reason=reason, metadata=metadata)
                    self.assertEqual(owner.split("|")[1:7], previous.split("|")[1:7])
                    self.assertTrue(owner.endswith("|next"))

    def test_ended_handover_requires_exact_incarnation(self):
        self.end_root()
        for field in (1, 2, 3, 4):
            with self.subTest(field=field):
                parts = self.bind().split("|")
                parts[field] += "1"
                previous = self.facts[hook.HOOK_OWNER] = "|".join(parts)
                self.facts[hook.HOOK_METADATA] = hook.hook_metadata_wire(previous, "claude", 200,
                    {"conversation": "root-conversation", "hook_event_name": "SessionEnd"})
                with self.assertRaises(hook.HookRefused):
                    self.bind(conversation="next", reason="session-start")
                self.facts[hook.HOOK_OWNER] = ""

    def test_live_other_process_cannot_take_ended_root(self):
        self.end_root()
        self.rows[400]["parent"] = 301
        self.rows[301] = dict(self.rows[300], pid=301, start="other-native-start")
        with self.assertRaises(hook.HookRefused):
            self.bind(conversation="next", reason="session-start")

    def test_live_root_rebinds_authoritative_events_without_session_end(self):
        for source in ("claude", "codex"):
            self.facts["@holy_runtime"] = source
            self.rows[300]["name"] = source
            self.facts[hook.HOOK_OWNER] = ""
            previous = self.facts[hook.HOOK_OWNER] = self.bind(source)
            for reason, event in (("session-start", "SessionStart"), ("user-prompt", "UserPromptSubmit")):
                for wire in ("", hook.hook_metadata_wire(previous, source, 200,
                        {"conversation": "root-conversation", "hook_event_name": "UserPromptSubmit"})):
                    self.facts[hook.HOOK_METADATA] = wire
                    metadata = {"conversation": "next", "hook_event_name": event}
                    with self.subTest(source=source, reason=reason, wire=bool(wire)):
                        self.assertTrue(self.admit(source, "next", reason, metadata)[1])
                        options = self.published_options()
                        self.assertTrue(options[hook.HOOK_OWNER].endswith("|next"))
                        self.assertEqual(hook.hook_decode_metadata(options[hook.HOOK_METADATA])["conversation"], "next")
            for event in ("PreToolUse", "PostToolUse", "SubagentStop"):
                with self.subTest(source=source, event=event), self.assertRaises(hook.HookRefused):
                    self.admit(source, "foreign", "turn-finished", {"hook_event_name": event})
                self.assertEqual(self.transactions, [])
            for field in ("agent_id", "parent_session_id", "subagent"):
                with self.subTest(source=source, field=field), self.assertRaises(hook.HookRefused):
                    self.admit(source, "child", "user-prompt", {"hook_event_name": "UserPromptSubmit", field: "child"})
                self.assertEqual(self.transactions, [])

    def test_foreign_completion_cannot_replace_live_root_or_block_its_tool_progress(self):
        for source in ("claude", "codex"):
            self.facts["@holy_runtime"] = self.rows[300]["name"] = source
            self.facts[hook.HOOK_OWNER] = ""
            owner = self.facts[hook.HOOK_OWNER] = self.bind(source)
            self.facts["@holy_harness_identity_v1"] = f"v1|{source}|idle|100|100-identity|root-conversation|identity"
            for wire in ("", hook.hook_metadata_wire(owner, source, 200,
                    {"conversation": "root-conversation", "hook_event_name": "UserPromptSubmit"})):
                self.facts[hook.HOOK_METADATA] = wire
                for reason in ("stop", "turn-complete", "turn-finished"):
                    for metadata in (None, {"conversation": "subthread", "hook_event_name": "Stop"}):
                        with self.subTest(source=source, reason=reason, metadata=metadata, wire=bool(wire)):
                            before = self.facts.copy()
                            with self.assertRaisesRegex(hook.HookRefused, "different conversation already owns"):
                                self.admit(source, "subthread", reason, metadata)
                            self.assertEqual(self.transactions, [])
                            self.assertEqual(self.facts, before)
                            condition, rebound, _, _ = self.admit(source, reason="tool-complete",
                                metadata={"conversation": "root-conversation", "hook_event_name": "PostToolUse"})
                            self.assertFalse(rebound)
                            self.assertIn(hook.hook_equal(hook.HOOK_OWNER, owner), condition)
                            options = self.published_options()
                            self.assertNotIn(hook.HOOK_OWNER, options)
                            self.assertNotIn("@holy_harness_identity_v1", options)
                            published = hook.hook_decode_metadata(options[hook.HOOK_METADATA])
                            self.assertEqual(published["owner"], owner)
                            self.assertEqual(published["conversation"], "root-conversation")

    def test_same_root_completion_preserves_live_ownership(self):
        for source in ("claude", "codex"):
            self.facts["@holy_runtime"] = self.rows[300]["name"] = source
            self.facts[hook.HOOK_OWNER] = ""
            owner = self.facts[hook.HOOK_OWNER] = self.bind(source)
            for reason in ("stop", "turn-complete", "turn-finished"):
                for metadata in (None, {"conversation": "root-conversation", "hook_event_name": "Stop"}):
                    with self.subTest(source=source, reason=reason, metadata=metadata):
                        condition, rebound, _, _ = self.admit(source, reason=reason, metadata=metadata)
                        self.assertFalse(rebound)
                        self.assertIn(hook.hook_equal(hook.HOOK_OWNER, owner), condition)
                        self.assertNotIn(hook.HOOK_OWNER, self.published_options())
                        self.assertNotIn("@holy_harness_identity_v1", self.published_options())

    def test_mid_session_enablement_can_bind_root_completion_over_legacy_identity(self):
        for source in ("claude", "codex"):
            self.facts["@holy_runtime"] = self.rows[300]["name"] = source
            for legacy in ("", f"v1|{source}|idle|100|100-identity|old|identity"):
                self.facts["@holy_harness_identity_v1"] = legacy
                for reason in ("stop", "turn-complete", "turn-finished"):
                    for metadata in (None, {"conversation": "next", "hook_event_name": "Stop"}):
                        with self.subTest(source=source, legacy=bool(legacy), reason=reason, metadata=metadata):
                            self.assertTrue(self.admit(source, "next", reason, metadata)[1])
                            options = self.published_options()
                            self.assertTrue(options[hook.HOOK_OWNER].endswith("|next"))
                            self.assertEqual(options["@holy_harness_identity_v1"].split("|")[5], "next")

    def test_ended_handover_rejects_nonroot_and_nonstart_callbacks(self):
        self.end_root()
        cases = [("tool-complete", None), ("metadata", {"hook_event_name": "SessionStart"}),
                 ("user-prompt", {}), ("session-start", {"hook_event_name": "PostToolUse"})]
        cases += [("session-start", {"hook_event_name": "SessionStart", key: "child"})
                  for key in ("agent_id", "parent_session_id", "subagent")]
        for reason, metadata in cases:
            with self.subTest(reason=reason, metadata=metadata), self.assertRaises(hook.HookRefused):
                self.bind(conversation="next", reason=reason, metadata=metadata)

    def test_handover_compares_and_replaces_owner_and_ended_metadata_together(self):
        previous = self.end_root()
        ended = self.facts[hook.HOOK_METADATA]
        self.admit(conversation="next", metadata={"conversation": "next", "hook_event_name": "SessionStart"},
                   reason="session-start")
        self.assertEqual(len(self.transactions), 1)
        guard = self.transactions[0][-3]
        self.assertIn(hook.hook_equal(hook.HOOK_OWNER, previous), guard)
        self.assertIn(hook.hook_equal(hook.HOOK_METADATA, ended), guard)
        options = self.published_options()
        decoded = hook.hook_decode_metadata(options[hook.HOOK_METADATA])
        self.assertEqual(decoded["owner"], options[hook.HOOK_OWNER])
        self.assertEqual(decoded["conversation"], "next")
        self.assertNotIn("ended", decoded)
        with self.assertRaisesRegex(hook.HookRefused, "ownership changed"):
            self.admit(conversation="next", reason="session-start", agrees=False)

    def test_late_ended_owner_is_rejected_without_mutation(self):
        self.end_root()
        for reason in ("session-start", "user-prompt", "tool-complete", "turn-finished"):
            with self.subTest(reason=reason), self.assertRaisesRegex(hook.HookRefused, "already ended"):
                self.admit(reason=reason)
            self.assertEqual(self.transactions, [])

    def test_initial_gemini_bind_preserves_and_imports_model_before_state(self):
        self.rows[300]["name"] = "agy"
        self.facts.update({"@holy_runtime": "agy", "@holy_model_source": "gemini", "@holy_model_label": "Gemini 3 Pro"})
        self.admit(source="gemini")
        options = self.published_options()
        self.assertEqual(options["@holy_model_label"], "Gemini 3 Pro")
        self.assertEqual(hook.hook_decode_metadata(options[hook.HOOK_METADATA])["model"], "Gemini 3 Pro")
        self.assertNotIn("set-option -pu", self.transactions[0][-2])
        self.assertIn(hook.hook_equal("@holy_model_label", "Gemini 3 Pro"), self.transactions[0][-3])

    def test_gemini_model_requires_safe_label_matching_source_and_conversation(self):
        self.rows[300]["name"] = "agy"
        self.facts["@holy_runtime"] = "agy"
        for source, label, legacy in (("claude", "other-model", ""), ("gemini", "unsafe#{pane_id}", ""),
                                      ("gemini", "x" * 129, ""), ("gemini", "stale", "v1|gemini|idle|1|1-id|other|identity")):
            self.facts.update({"@holy_model_source": source, "@holy_model_label": label, "@holy_harness_identity_v1": legacy})
            with self.subTest(source=source, label=label[:20], legacy=legacy):
                self.admit(source="gemini")
                self.assertNotIn("model", hook.hook_decode_metadata(self.published_options()[hook.HOOK_METADATA]))
                if source != "gemini" or legacy:
                    self.assertIn("set-option -pu", self.transactions[0][-2])

    def test_matching_legacy_identity_keeps_gemini_model_but_native_input_does_not_import_it(self):
        self.rows[300]["name"] = "agy"
        self.facts.update({"@holy_runtime": "agy", "@holy_model_source": "gemini", "@holy_model_label": "gemini-pro",
            "@holy_harness_identity_v1": "v1|gemini|idle|1|1-id|root-conversation|identity"})
        self.admit(source="gemini")
        self.assertIn("model", hook.hook_decode_metadata(self.published_options()[hook.HOOK_METADATA]))
        self.admit(source="gemini", metadata={"conversation": "root-conversation", "hook_event_name": "SessionStart"})
        self.assertNotIn("model", hook.hook_decode_metadata(self.published_options()[hook.HOOK_METADATA]))

    def test_field_boundaries_do_not_confuse_model_pipes_with_owner(self):
        self.facts["@holy_model_label"] = "unsafe|label"
        self.admit()
        self.assertTrue(self.published_options()[hook.HOOK_OWNER].endswith("|root-conversation"))
        self.facts["@holy_model_label"] = "unsafe\nlabel"
        with self.assertRaisesRegex(hook.HookRefused, "could not be read"):
            self.admit()

    def test_delayed_gemini_hook_does_not_repaint_newer_pane_selection(self):
        self.rows[300]["name"] = "agy"
        self.facts.update({"@holy_runtime": "agy", "@holy_model_source": "gemini", "@holy_model_label": "new-pane-model"})
        owner = self.facts[hook.HOOK_OWNER] = self.bind(source="gemini")
        self.facts[hook.HOOK_METADATA] = hook.hook_metadata_wire(owner, "gemini", 400,
            {"conversation": "root-conversation", "model": "previous-pane-model"})
        # This hook sampled its time at 300, before the stored report at 400
        # and the adapter's latest pane selection. It must not repaint either.
        self.admit(source="gemini", reason="tool-complete")
        self.assertEqual(self.transactions, [])

    def test_each_selected_runtime_binds_its_exact_conversation(self):
        for source, native in hook.HOOK_RUNTIMES.items():
            with self.subTest(source=source):
                self.facts["@holy_runtime"] = "antigravity" if source == "gemini" else source
                self.rows[300]["name"] = native
                owner = self.bind(source)
                self.assertEqual(owner.split("|")[1], source)
                self.assertEqual(owner.split("|")[-1], "root-conversation")

    def test_same_incarnation_is_idempotent(self):
        self.facts[hook.HOOK_OWNER] = self.bind()
        self.assertEqual(self.bind(), self.facts[hook.HOOK_OWNER])

    def test_old_conversation_cannot_replace_current_identity(self):
        self.facts[hook.HOOK_OWNER] = self.bind()
        with self.assertRaisesRegex(hook.HookRefused, "different conversation"):
            self.bind(conversation="old-conversation")

    def test_subagent_on_shared_native_process_cannot_rename_root(self):
        self.facts[hook.HOOK_OWNER] = self.bind()
        with self.assertRaises(hook.HookRefused):
            self.bind(conversation="child-conversation")

    def test_borrowed_pane_terminal_is_refused(self):
        self.facts["pane_tty"] = "/dev/ttys099"
        with self.assertRaisesRegex(hook.HookRefused, "terminal"):
            self.bind()

    def test_borrowed_pane_process_is_refused(self):
        self.facts["pane_pid"] = "999"
        with self.assertRaisesRegex(hook.HookRefused, "ancestor"):
            self.bind()

    def test_restarted_server_is_refused(self):
        self.facts["pid"] = "101"
        with self.assertRaisesRegex(hook.HookRefused, "server incarnation"):
            self.bind()

    def test_shell_after_native_exit_is_not_confirmation(self):
        self.rows[300]["name"] = "zsh"
        with self.assertRaisesRegex(hook.HookRefused, "ancestry"):
            self.bind()

    def test_headless_child_cannot_borrow_parent_terminal(self):
        self.rows[300]["tty"] = "??"
        with self.assertRaises(hook.HookRefused):
            self.bind()

    def test_nested_same_runtime_is_refused(self):
        self.rows[200]["name"] = "claude"
        with self.assertRaisesRegex(hook.HookRefused, "nested runtime"):
            self.bind()

    def test_nested_other_runtime_is_refused(self):
        self.rows[200]["name"] = "codex"
        with self.assertRaisesRegex(hook.HookRefused, "nested runtime"):
            self.bind()

    def test_runtime_source_cannot_copy_another_provider(self):
        self.rows[300]["name"] = "codex"
        with self.assertRaisesRegex(hook.HookRefused, "ancestry"):
            self.bind()

    def test_mismatched_pane_runtime_is_refused(self):
        self.facts["@holy_runtime"] = "codex"
        with self.assertRaisesRegex(hook.HookRefused, "pane runtime"):
            self.bind()

    def test_explicitly_managed_shell_may_admit_native_runtime(self):
        self.facts["@holy_runtime"] = "shell"
        self.assertTrue(self.bind().endswith("|root-conversation"))

    def test_native_runtime_can_be_pane_process_itself(self):
        self.facts["pane_pid"] = "300"
        self.assertTrue(self.bind().endswith("|root-conversation"))

    def test_new_process_can_bind_after_old_producer_exited(self):
        self.facts[hook.HOOK_OWNER] = self.bind()
        self.rows[400]["parent"] = 301
        self.rows[301] = dict(self.rows.pop(300), pid=301, start="new-native-start")
        self.assertTrue(self.bind(conversation="new-conversation").endswith("|new-conversation"))

    def test_reused_pid_is_a_new_incarnation(self):
        self.facts[hook.HOOK_OWNER] = self.bind()
        self.rows[300]["start"] = "new-native-start"
        self.assertTrue(self.bind(conversation="new-conversation").endswith("|new-conversation"))

    def test_second_live_producer_cannot_take_the_pane(self):
        self.facts[hook.HOOK_OWNER] = self.bind()
        self.rows[400]["parent"] = 301
        self.rows[301] = dict(self.rows[300], pid=301, start="new-native-start")
        with self.assertRaisesRegex(hook.HookRefused, "different conversation"):
            self.bind(conversation="new-conversation")

    def test_missing_or_relative_socket_never_falls_back_to_default(self):
        for value in ("", "private,100,0", "/fixture/private/socket", "/fixture/private/socket,no,0"):
            with self.subTest(value=value):
                self.environment["TMUX"] = value
                with self.assertRaises(hook.HookRefused):
                    self.bind()

    def test_malformed_identity_and_owner_fail_closed(self):
        for value in ("", "contains spaces", "foreign|identity", "x" * 129):
            with self.subTest(value=value), self.assertRaises(hook.HookRefused):
                self.bind(conversation=value)
        self.facts[hook.HOOK_OWNER] = "not-a-binding"
        with self.assertRaises(hook.HookRefused):
            self.bind()

    def test_comparison_contains_only_verified_metadata(self):
        owner = self.bind()
        condition = hook.hook_all([hook.hook_equal("pane_pid", "200"), hook.hook_equal(hook.HOOK_OWNER, owner)])
        self.assertIn("#{==:#{pane_pid},200}", condition)
        self.assertIn(owner, condition)
        with self.assertRaises(hook.HookRefused):
            hook.hook_equal(hook.HOOK_OWNER, "#{unsafe}")

    def test_native_metadata_allowlist_discards_prompt_transcript_and_tool_content(self):
        result = hook.hook_native_metadata({"session_id": "exact-id", "cwd": "/project with spaces",
            "model": "gpt-6-astra", "hook_event_name": "PostToolUse", "turn_id": "turn-1",
            "prompt": "SECRET", "transcript_path": "/never/open/this", "tool_input": {"secret": "SECRET"},
            "tool_response": "SECRET", "last_assistant_message": "SECRET"})
        self.assertNotIn("SECRET", json.dumps(result))
        self.assertNotIn("transcript", json.dumps(result))
        self.assertEqual(result["cwd"], "/project with spaces")

    def test_native_metadata_rejects_malformed_optional_fields(self):
        for field, value in (("model", "bad\nmodel"), ("cwd", "relative"), ("status", 3),
                             ("is_interrupt", "true"), ("model", {"id": []})):
            with self.subTest(field=field), self.assertRaises(hook.HookRefused):
                hook.hook_native_metadata({"session_id": "exact-id", field: value})

    def test_delayed_model_change_cannot_replace_newer_model(self):
        owner = self.bind()
        old = hook.hook_metadata_wire(owner, "claude", 200, {"conversation": "root-conversation", "model": "new-model"})
        self.assertIsNone(hook.hook_metadata_wire(owner, "claude", 100,
            {"conversation": "root-conversation", "model": "old-model"}, old))

    def test_late_model_report_survives_newer_progress_without_model_data(self):
        owner = self.bind()
        old = hook.hook_metadata_wire(owner, "claude", 100,
            {"conversation": "root-conversation", "model": "old-model"})
        progress = hook.hook_metadata_wire(owner, "claude", 300,
            {"conversation": "root-conversation", "hook_event_name": "PostToolUse"}, old)
        wire = hook.hook_metadata_wire(owner, "claude", 200,
            {"conversation": "root-conversation", "model": "new-model"}, progress)
        self.assertIsNotNone(wire)
        result = json.loads(base64.b64decode(wire))
        self.assertEqual(result["observed_ms"], 300)
        self.assertEqual(result["model"], "new-model")
        self.assertEqual(result["model_observed_ms"], 200)

    def test_new_incarnation_does_not_inherit_model_or_directory(self):
        owner = self.bind()
        old = hook.hook_metadata_wire(owner, "claude", 200,
            {"conversation": "root-conversation", "model": "old-model", "cwd": "/old"})
        result = json.loads(base64.b64decode(hook.hook_metadata_wire(owner + "-new", "claude", 300,
            {"conversation": "new-conversation"}, old)))
        self.assertNotIn("model", result)
        self.assertNotIn("cwd", result)

    def test_progress_preserves_same_incarnation_model_provenance(self):
        owner = self.bind()
        old = hook.hook_metadata_wire(owner, "claude", 200,
            {"conversation": "root-conversation", "model": "native-model"})
        result = json.loads(base64.b64decode(hook.hook_metadata_wire(owner, "claude", 300,
            {"conversation": "root-conversation"}, old)))
        self.assertEqual(result["model"], "native-model")
        self.assertEqual(result["model_observed_ms"], 200)

    def test_end_clears_current_model_and_rejects_delayed_metadata(self):
        owner = self.bind()
        old = hook.hook_metadata_wire(owner, "claude", 200,
            {"conversation": "root-conversation", "model": "native-model"})
        ended = hook.hook_metadata_wire(owner, "claude", 300,
            {"conversation": "root-conversation", "hook_event_name": "SessionEnd"}, old)
        result = json.loads(base64.b64decode(ended))
        self.assertNotIn("model", result)
        self.assertTrue(result["ended"])
        with self.assertRaisesRegex(hook.HookRefused, "already ended"):
            hook.hook_metadata_wire(owner, "claude", 400,
                {"conversation": "root-conversation", "model": "late-model"}, ended)


class TargetedQueryTests(unittest.TestCase):
    def query(self, previous=999):
        rows = {400: (300, "python3"), 300: (200, "claude"), 200: (100, "zsh"),
                100: (1, "tmux"), 999: (1, "claude")}
        calls = []

        def command(argv):
            self.assertEqual(argv[:2], ["ps", "-p"])
            self.assertTrue(argv[2].isdigit(), "Multi-PID queries can exceed the shared deadline on macOS")
            calls.append(argv)
            return "\n".join(f"{pid} {rows[pid][0]} ttys003 Sat Nov 28 22:00:00 2026 /fixture/{rows[pid][1]}"
                             for pid in map(int, argv[2].split(",")) if pid in rows)

        got = hook.hook_processes(command, pid=400,
            previous_owner=f"v1|claude|100|1|200|{previous}|0123456789abcdef01234567|old")
        return got, calls

    def test_queries_only_ancestry_and_prior_owner(self):
        got, calls = self.query()
        self.assertEqual(set(got), {400, 300, 200, 100, 999})
        self.assertEqual(len(calls), 5)
        self.assertEqual(calls[1][2], "999")

    def test_prior_owner_in_ancestry_does_not_truncate_chain(self):
        got, calls = self.query(300)
        self.assertEqual(set(got), {400, 300, 200, 100})
        self.assertEqual(len(calls), 4)

    def test_prior_owner_is_calling_process(self):
        got, calls = self.query(400)
        self.assertEqual(set(got), {400, 300, 200, 100})
        self.assertEqual(calls[0][2], "400")

    def test_dead_prior_owner_does_not_invent_evidence(self):
        got, _ = self.query(998)
        self.assertNotIn(998, got)

    def test_missing_ancestor_does_not_invent_evidence(self):
        self.assertEqual(hook.hook_processes(lambda _: "", pid=400), {})

    def test_cycle_is_bounded(self):
        calls = []

        def command(argv):
            calls.append(argv)
            return "400 400 ttys003 Sat Nov 28 22:00:00 2026 /fixture/python3"

        self.assertEqual(set(hook.hook_processes(command, pid=400)), {400})
        self.assertEqual(len(calls), 1)

    def test_queries_share_one_two_second_deadline(self):
        responses = [
            SimpleNamespace(returncode=0, stdout="400 300 ttys003 Sat Nov 28 22:00:00 2026 /fixture/python3"),
            SimpleNamespace(returncode=0, stdout="300 1 ttys003 Sat Nov 28 22:00:00 2026 /fixture/claude"),
        ]
        with patch.object(hook.time, "monotonic", side_effect=[100, 100.5, 101.75]), \
                patch.object(hook.subprocess, "run", side_effect=responses) as command:
            self.assertEqual(set(hook.hook_processes(pid=400)), {400, 300})
        self.assertEqual([call.kwargs["timeout"] for call in command.call_args_list], [1.5, 0.25])
        for call in command.call_args_list:
            self.assertEqual(call.args[0][-1], "pid=,ppid=,tty=,lstart=,comm=")

    def test_exhausted_deadline_refuses_partial_evidence(self):
        response = SimpleNamespace(returncode=0,
            stdout="400 300 ttys003 Sat Nov 28 22:00:00 2026 /fixture/python3")
        for owner in ("", "v1|claude|100|1|200|999|0123456789abcdef01234567|old"):
            with self.subTest(owner=owner), \
                    patch.object(hook.time, "monotonic", side_effect=[100, 100.5, 102]), \
                    patch.object(hook.subprocess, "run", return_value=response) as command:
                with self.assertRaises(hook.subprocess.TimeoutExpired):
                    hook.hook_processes(pid=400, previous_owner=owner)
            self.assertEqual(command.call_count, 1)

    def test_prior_owner_query_error_cannot_be_mistaken_for_an_exit(self):
        response = SimpleNamespace(returncode=0,
            stdout="400 300 ttys003 Sat Nov 28 22:00:00 2026 /fixture/python3")
        failure = hook.subprocess.CompletedProcess(["ps"], 2, stdout="", stderr="fixture failure")
        with patch.object(hook.subprocess, "run", side_effect=[response, failure]):
            with self.assertRaises(hook.subprocess.CalledProcessError):
                hook.hook_processes(pid=400,
                    previous_owner="v1|claude|100|1|200|999|0123456789abcdef01234567|old")


class CodexDaemonRoutingTests(unittest.TestCase):
    def setUp(self):
        fixture = HookOwnershipTests()
        fixture.setUp()
        self.facts = fixture.facts
        self.facts.update({"@holy_runtime": "shell", "pane_current_path": "/repo", "pane_current_command": "codex"})
        self.rows = fixture.rows
        self.rows[300]["name"] = "codex"
        self.environment = dict(fixture.environment, TMUX_PANE="%97")
        self.daemon = {
            700: {"pid": 700, "parent": 600, "tty": "??", "start": "hook", "name": "python3"},
            600: {"pid": 600, "parent": 1, "tty": "??", "start": "daemon", "name": "codex"},
        }
        self.panes = [dict(self.facts, pane_id="%3", pane_dead="0", pane_current_command="codex")]
        self.clients = [300]
        self.command = "/fixture/codex app-server"
        self.transactions = []

    def admit(self, metadata=None, conversation="root-conversation", reason="user-prompt", census=None):
        def run(arguments, **kwargs):
            if arguments[0] == "ps":
                return SimpleNamespace(stdout=self.command)
            self.transactions.append(arguments)
            return SimpleNamespace(stdout=shlex.split(arguments[-2])[-1] + "\n")
        with patch.object(hook, "hook_processes", side_effect=lambda **kwargs: self.daemon if kwargs["pid"] == 700 else self.rows), \
             patch.object(hook, "hook_codex_panes", side_effect=census, return_value=self.panes), \
             patch.object(hook, "hook_codex_clients", return_value=self.clients), \
             patch.object(hook, "hook_read_facts", return_value=self.facts), \
             patch.object(hook.subprocess, "run", side_effect=run):
            return hook.hook_admit("codex", conversation, self.environment, pid=700,
                metadata=metadata, observed_ms=300, reason=reason)

    def test_dead_or_missing_inherited_pane_binds_foreground_client_incarnation(self):
        for pane in ("%97", "", "%4"):
            with self.subTest(inherited=pane):
                self.environment["TMUX_PANE"] = pane
                condition, rebound, target, resolved_tmux = self.admit(metadata={"cwd": "/repo", "conversation": "root-conversation"})
                self.assertEqual(target, "%3")
                self.assertTrue(rebound)
                self.assertIn("|200|300|", condition)
                self.assertNotIn("|600|", condition)
                self.assertIn(hook.hook_equal("pane_current_command", "codex"), condition)
                self.assertIn(hook.hook_equal("pane_dead", "0"), condition)
                self.assertEqual(self.transactions[-1][6], "%3")

    def test_thread_identity_routes_completion_without_cwd(self):
        identity = "v1|codex|idle|1|event|root-conversation|identity"
        self.facts["@holy_harness_identity_v1"] = identity
        self.panes[0]["@holy_harness_identity_v1"] = identity
        _, _, target, _ = self.admit(reason="turn-finished")
        self.assertEqual(target, "%3")

    def test_daemon_with_a_birth_terminal_still_resolves_the_client(self):
        self.daemon[600]["tty"] = "ttys097"
        self.assertEqual(self.admit(metadata={"cwd": "/repo"})[2], "%3")

    def test_matching_thread_wins_over_another_panes_cwd(self):
        self.test_thread_identity_routes_completion_without_cwd()
        self.panes.append(dict(self.panes[0], pane_id="%4", pane_current_path="/elsewhere",
                               **{"@holy_harness_identity_v1": "v1|codex|idle|1|event|other|identity"}))
        self.assertEqual(self.admit(metadata={"cwd": "/elsewhere"})[2], "%3")

    def test_same_thread_in_two_live_panes_refuses_before_any_write(self):
        self.panes[0]["@holy_harness_identity_v1"] = "v1|codex|idle|1|event|root-conversation|identity"
        self.panes.append(dict(self.panes[0], pane_id="%4"))
        with self.assertRaisesRegex(hook.HookRefused, "multiple panes"):
            self.admit()
        self.assertEqual(self.transactions, [])

    def test_same_cwd_with_two_clients_refuses_before_any_write(self):
        self.panes.append(dict(self.panes[0], pane_id="%4"))
        with self.assertRaisesRegex(hook.HookRefused, "one foreground client"):
            self.admit(metadata={"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_foreign_conversation_does_not_make_shared_cwd_unambiguous(self):
        self.panes.append(dict(self.panes[0], pane_id="%4",
            **{"@holy_harness_identity_v1": "v1|codex|idle|1|event|other-thread|identity"}))
        with self.assertRaises(hook.HookAmbiguous):
            self.admit(metadata={"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_in_process_command_arguments_are_not_parsed_as_shell_syntax(self):
        for command in ("/fixture/codex What's next?", '/fixture/codex --prompt "unbalanced',
                        "/fixture/codex explain /other/codex app-server"):
            with patch.object(hook, "hook_processes", return_value=self.rows), \
                 patch.object(hook.subprocess, "run", return_value=SimpleNamespace(stdout=command)):
                environment, pid, routing = hook.hook_codex_route("root-conversation", self.environment,
                    ["tmux", "-S", "/fixture/socket"], 400, {}, "user-prompt")
            self.assertEqual(environment, self.environment)
            self.assertEqual(pid, 400)
            self.assertIsNone(routing)

    def test_no_identity_or_cwd_is_not_an_inherited_pane_fallback(self):
        with self.assertRaisesRegex(hook.HookRefused, "no pane identity"):
            self.admit()
        self.assertEqual(self.transactions, [])

    def test_headless_exec_or_other_provider_cannot_use_daemon_routing(self):
        for command in ("/fixture/codex exec prompt", "/fixture/claude app-server", "/fixture/codex"):
            self.command = command
            with self.assertRaisesRegex(hook.HookRefused, "not an app-server"):
                self.admit(metadata={"cwd": "/repo"})
        self.daemon[600]["name"] = "claude"
        with self.assertRaisesRegex(hook.HookRefused, "ancestry"):
            self.admit(metadata={"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_dead_unmanaged_other_runtime_or_shell_foreground_cannot_receive(self):
        original = dict(self.panes[0])
        for changes in ({"pane_dead": "1"}, {"@holy_runtime": "claude"},
                        {"pane_current_command": "zsh"}, {"@holy_runtime": "", "@holy_agent_state_owner_v1": ""}):
            self.panes = [dict(original, **changes)]
            with self.subTest(changes=changes), self.assertRaises(hook.HookRefused):
                self.admit(metadata={"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_client_must_pass_existing_terminal_ancestry_and_conversation_checks(self):
        for change in ({"tty": "ttys999"}, {"parent": 1}, {"name": "claude"}):
            original = dict(self.rows[300])
            self.rows[300].update(change)
            with self.subTest(change=change), self.assertRaises(hook.HookRefused):
                self.admit(metadata={"cwd": "/repo"})
            self.rows[300] = original
        self.facts[hook.HOOK_OWNER] = "v1|codex|100|1700000000|200|300|" + hook.hook_start_token(self.rows[300]) + "|other"
        with self.assertRaises(hook.HookRefused):
            self.admit(metadata={"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_changed_census_does_not_publish_to_a_stale_selection(self):
        with self.assertRaisesRegex(hook.HookRefused, "routing changed"):
            self.admit(metadata={"cwd": "/repo"}, census=[self.panes, []])
        self.assertEqual(self.transactions, [])

    def test_no_foreground_client_refuses(self):
        self.clients = []
        with self.assertRaisesRegex(hook.HookRefused, "one foreground client"):
            self.admit(metadata={"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_client_query_excludes_background_shell_and_node_processes(self):
        output = "300 300 300 /fixture/codex\n301 301 300 /fixture/codex\n200 300 300 /bin/zsh\n302 300 300 /bin/node\n"
        with patch.object(hook.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=output)) as run:
            self.assertEqual(hook.hook_codex_clients(self.panes[0]), [300])
        self.assertEqual(run.call_args.args[0], ["ps", "-t", "ttys003", "-o", "pid=,pgid=,tpgid=,comm="])

    def test_census_refuses_broken_fields_and_duplicate_panes(self):
        valid = "\t".join(self.panes[0][key] for key in hook.HOOK_CODEX_PANE_FACTS) + "\n"
        for output in (valid + valid, valid.replace("/repo", "/repo\nwith-newline"), valid.replace("%3", "bad")):
            with patch.object(hook.subprocess, "run", return_value=SimpleNamespace(stdout=output)):
                with self.assertRaises(hook.HookRefused):
                    hook.hook_codex_panes(["tmux", "-S", "/fixture/socket"])


class OpenCodeServiceRoutingTests(unittest.TestCase):
    def setUp(self):
        fixture = CodexDaemonRoutingTests()
        fixture.setUp()
        self.facts, self.rows, self.daemon = fixture.facts, fixture.rows, fixture.daemon
        self.rows[300]["name"] = self.daemon[600]["name"] = "opencode"
        self.facts["pane_current_command"] = "opencode"
        self.environment = {}
        self.sockets = ["/fixture/live/socket"]
        self.panes = [dict(self.facts, pane_id="%3", pane_dead="0", pane_current_command="opencode")]
        self.clients = [300]
        self.command = "/fixture/opencode serve --service"
        self.transactions = []

    def admit(self, metadata=None, census=None, clients=None, sockets=None):
        def run(arguments, **kwargs):
            if arguments[0] == "ps":
                return SimpleNamespace(stdout=self.command)
            self.transactions.append(arguments)
            return SimpleNamespace(stdout=shlex.split(arguments[-2])[-1] + "\n")
        with patch.object(hook, "hook_processes", side_effect=lambda **kw: self.daemon if kw["pid"] == 700 else self.rows), \
             patch.object(hook, "hook_opencode_sockets", side_effect=sockets, return_value=self.sockets), \
             patch.object(hook, "hook_codex_panes", side_effect=census, return_value=self.panes), \
             patch.object(hook, "hook_opencode_clients", side_effect=clients, return_value=self.clients), \
             patch.object(hook, "hook_read_facts", return_value=self.facts), \
             patch.object(hook.subprocess, "run", side_effect=run):
            return hook.hook_admit("opencode", "ses_root", self.environment, pid=700,
                metadata=metadata, observed_ms=300, reason="user-prompt")

    def test_missing_or_stale_socket_routes_to_foreground_client_and_returns_resolved_socket(self):
        for environment in ({}, {"TMUX": "/dead/socket,999,0", "TMUX_PANE": "%97"},
                            {"TMUX": "/fixture/live/socket,999,0", "TMUX_PANE": "%3"}):
            self.environment = environment
            condition, rebound, pane, socket = self.admit({"cwd": "/repo/../repo"})
            self.assertEqual((pane, socket), ("%3", "/fixture/live/socket,100,0"))
            self.assertTrue(rebound)
            self.assertIn("|200|300|", condition)
            self.assertIn(hook.hook_equal("pane_current_command", "opencode"), condition)
            self.assertIn(hook.hook_equal("pane_dead", "0"), condition)
            self.assertEqual(self.transactions[-1][:3], ["tmux", "-S", "/fixture/live/socket"])

    def test_identity_routes_without_cwd_and_ambiguity_across_sockets_refuses(self):
        identity = "v1|opencode|idle|1|event|ses_root|identity"
        self.facts["@holy_harness_identity_v1"] = self.panes[0]["@holy_harness_identity_v1"] = identity
        self.assertEqual(self.admit()[2], "%3")
        self.sockets.append("/fixture/other/socket")
        with self.assertRaisesRegex(hook.HookAmbiguous, "multiple panes"):
            self.admit()

    def test_dead_unix_socket_files_do_not_block_a_live_holy_socket(self):
        discovery = hook.hook_opencode_sockets
        with tempfile.TemporaryDirectory(prefix="holy-sockets-", dir="/tmp") as directory:
            paths = []
            # Orphans cannot exhaust the live census bound, whatever their name.
            for index in range(17):
                path = str(Path(directory) / f"orphan-{index}")
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as orphan:
                    orphan.bind(path)
                self.assertTrue(hook.stat.S_ISSOCK(Path(path).stat().st_mode))
                paths.append(path)
            live = str(Path(directory) / "holy")
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
                server.bind(live)
                server.listen(16)
                with patch.object(hook.glob, "glob", return_value=paths + [live]):
                    condition, rebound, pane, resolved = self.admit({"cwd": "/repo"}, sockets=discovery)
            self.assertEqual((pane, resolved), ("%3", f"{Path(live).resolve()},100,0"))
            self.assertTrue(rebound)
            self.assertIn(hook.hook_equal("pane_current_command", "opencode"), condition)

    def test_socket_exiting_between_discovery_and_census_is_skipped(self):
        dead, live = "/fixture/dead", self.sockets[0]
        failure = hook.subprocess.CalledProcessError(1, ["tmux", "-S", dead, "list-panes"], stderr="Connection refused")
        self.assertEqual(self.admit({"cwd": "/repo"},
            census=[failure, self.panes, self.panes], sockets=[[dead, live], [live], [live]])[2], "%3")

    def test_reachable_server_failure_or_malformed_census_is_not_skipped(self):
        for failure in (hook.subprocess.CalledProcessError(1, ["tmux"]),
                        hook.HookRefused("malformed census")):
            with self.subTest(failure=failure), self.assertRaises(type(failure)):
                self.admit({"cwd": "/repo"}, census=[failure])
        self.assertEqual(self.transactions, [])

    def test_wrapper_shells_require_foreground_client_and_guard_observed_command(self):
        for command in ("sh", "bash", "zsh"):
            with self.subTest(command=command):
                self.facts["pane_current_command"] = self.panes[0]["pane_current_command"] = command
                condition = self.admit({"cwd": "/repo"})[0]
                expected = hook.hook_equal("pane_current_command", command)
                self.assertIn(expected, condition)
                self.assertIn(expected, self.transactions[-1][-3])
                self.transactions.clear()
                with self.assertRaises(hook.HookRefused):
                    self.admit({"cwd": "/repo"}, clients=[[]])
                self.assertEqual(self.transactions, [])

    def test_command_change_after_routing_refuses_before_write(self):
        self.panes[0]["pane_current_command"] = "bash"
        with self.assertRaisesRegex(hook.HookRefused, "changed before admission"):
            self.admit({"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_unrelated_foreground_command_cannot_route(self):
        self.facts["pane_current_command"] = self.panes[0]["pane_current_command"] = "python3"
        with self.assertRaises(hook.HookRefused):
            self.admit({"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_shared_cwd_is_ambiguous_even_if_other_pane_has_another_identity(self):
        for identity in ("", "v1|opencode|idle|1|event|ses_other|identity"):
            self.panes = [self.panes[0], dict(self.panes[0], pane_id="%4", **{"@holy_harness_identity_v1": identity})]
            with self.assertRaisesRegex(hook.HookAmbiguous, "more than one foreground client"):
                self.admit({"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_foreign_identity_or_no_foreground_client_refuses(self):
        self.panes[0]["@holy_harness_identity_v1"] = "v1|opencode|idle|1|event|ses_other|identity"
        with self.assertRaisesRegex(hook.HookRefused, "different conversation"):
            self.admit({"cwd": "/repo"})
        self.panes[0]["@holy_harness_identity_v1"] = ""
        self.clients = []
        with self.assertRaises(hook.HookRefused):
            self.admit({"cwd": "/repo"})
        self.assertEqual(self.transactions, [])

    def test_explicitly_ended_root_can_hand_over_but_live_root_cannot(self):
        owner = "v1|opencode|100|1700000000|200|300|" + hook.hook_start_token(self.rows[300]) + "|ses_old"
        identity = "v1|opencode|idle|1|event|ses_old|identity"
        self.facts[hook.HOOK_OWNER] = owner
        self.facts["@holy_harness_identity_v1"] = self.panes[0]["@holy_harness_identity_v1"] = identity
        self.facts[hook.HOOK_METADATA] = hook.hook_metadata_wire(owner, "opencode", 200,
            {"conversation": "ses_old", "hook_event_name": "SessionEnd"})
        self.assertEqual(self.admit({"cwd": "/repo", "hook_event_name": "UserPromptSubmit"})[2], "%3")

    def test_manna_worktree_adopts_atomically_without_prior_holy_options(self):
        path = "/repo/.dev/worktrees/manna-mn-abcdef"
        for facts in (self.facts, self.panes[0]):
            facts.update({"@holy_runtime": "", "@holy_agent_state_owner_v1": "", "pane_current_path": path})
        self.admit({"cwd": path})
        transaction = self.transactions[-1][-2]
        self.assertIn("@holy_agent_state_owner_v1 holy", transaction)
        self.assertIn("@holy_runtime 'opencode'", transaction)

    def test_census_socket_or_foreground_change_refuses_before_writes(self):
        for kwargs in ({"census": [self.panes, []]}, {"clients": [[300], []]},
                       {"sockets": [self.sockets, []]}):
            with self.subTest(kwargs=kwargs), self.assertRaises(hook.HookRefused):
                self.admit({"cwd": "/repo"}, **kwargs)
        self.assertEqual(self.transactions, [])

    def test_private_server_still_requires_its_explicit_environment(self):
        self.command = "/fixture/opencode serve --stdio --port 0"
        with self.assertRaisesRegex(hook.HookRefused, "explicit"):
            self.admit({"cwd": "/repo"})
        for command in ("/fixture/opencode", "/fixture/opencode serve --port 0", "/fixture/opencode run serve --service"):
            self.command = command
            with self.assertRaisesRegex(hook.HookRefused, "private or shared service"):
                self.admit({"cwd": "/repo"})

    def test_only_foreground_clients_without_private_child_servers_are_eligible(self):
        foreground = "300 300 300 /bin/opencode\n301 301 300 /bin/opencode\n302 300 300 /bin/zsh\n"
        for child, expected in (("300 /bin/opencode serve --stdio --port 0\n", []),
                                ("301 /bin/opencode serve --stdio --port 0\n", [300]),
                                ("300 /bin/opencode serve --service\n", [300])):
            with patch.object(hook.subprocess, "run", side_effect=[
                    SimpleNamespace(returncode=0, stdout=foreground), SimpleNamespace(stdout=child)]):
                self.assertEqual(hook.hook_opencode_clients(self.panes[0]), expected)
        with patch.object(hook, "hook_opencode_clients", return_value=[]) as clients:
            # A standalone pane excluded by the real client classifier cannot receive routing.
            self.clients = clients.return_value
            with self.assertRaises(hook.HookRefused):
                self.admit({"cwd": "/repo"})

    def test_socket_discovery_deduplicates_aliases_ignores_tests_and_checks_socket_type(self):
        paths = ["/tmp/tmux-1/live", "/tmp/tmux-1/verify-test", "/tmp/tmux-1/file", "/tmp/tmux-1/mn-abcdef-test"]
        def canonical(path):
            return path.replace("/private/tmp/", "/tmp/")
        with patch.object(hook.glob, "glob", side_effect=[paths, [p.replace("/tmp/", "/private/tmp/") for p in paths]]), \
             patch.object(hook.socket, "socket"), \
             patch.object(hook.os.path, "realpath", side_effect=canonical), \
             patch.object(hook.os, "stat", side_effect=lambda path: SimpleNamespace(st_mode=hook.stat.S_IFREG if path.endswith("file") else hook.stat.S_IFSOCK)):
            self.assertEqual(hook.hook_opencode_sockets({}), ["/tmp/tmux-1/live"])
        with patch.object(hook.glob, "glob", return_value=[]), \
             patch.object(hook.socket, "socket"), \
             patch.object(hook.os, "stat", return_value=SimpleNamespace(st_mode=hook.stat.S_IFSOCK)):
            self.assertEqual(hook.hook_opencode_sockets({"TMUX": "/fixture/verify-test,1,0"}), ["/fixture/verify-test"])
            self.assertEqual(hook.hook_opencode_sockets({"TMUX": "/fixture/mn-abcdef-test,1,0"}), ["/fixture/mn-abcdef-test"])
        with patch.object(hook.glob, "glob", return_value=[f"/fixture/socket-{n}" for n in range(17)]), \
             patch.object(hook.socket, "socket"), \
             patch.object(hook.os, "stat", return_value=SimpleNamespace(st_mode=hook.stat.S_IFSOCK)):
            with self.assertRaisesRegex(hook.HookRefused, "bound"):
                hook.hook_opencode_sockets({})




class HookObserverTests(unittest.TestCase):
    def invoke(self, error, observer=True, payload=None):
        stdout, stderr = io.StringIO(), io.StringIO()
        argv = ["hook", "claude", "--native" if payload is not None else "root", "turn-finished", "finished"]
        if observer:
            argv.append("--observer")
        with patch.object(hook.sys, "argv", argv), patch.object(hook.sys, "stdin", io.TextIOWrapper(io.BytesIO(
                json.dumps(payload).encode() if payload is not None else b""))), \
                patch.object(hook, "hook_admit", side_effect=error) as admit, \
                redirect_stdout(stdout), redirect_stderr(stderr):
            status = hook.hook_main()
        return status, stdout.getvalue(), stderr.getvalue(), admit

    def test_observer_refusal_transient_and_subagent_are_silent_and_bounded(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, {"HOME": home}):
            path = Path(home, ".local/share/holy-ghostty/hook-diagnostics.log")
            for error in (hook.HookRefused("root ownership refused"), hook.HookAmbiguous("multiple clients"),
                          OSError("PRIVATE_ERROR"), subprocess.TimeoutExpired("PRIVATE_COMMAND", 1)):
                status, out, err, _ = self.invoke(error)
                self.assertEqual((status, err), (0, ""))
                self.assertTrue(out.startswith("REFUSED|"))
                self.assertEqual(len(out.splitlines()), 1)
                self.assertNotIn("PRIVATE", out + path.read_text())
            status, out, err, admit = self.invoke(None, payload={"session_id": "child", "hook_event_name": "SubagentStop", "prompt": "PRIVATE_PROMPT"})
            self.assertEqual((status, err), (0, ""))
            admit.assert_not_called()
            self.assertNotIn("PRIVATE", out + path.read_text())
            path.write_bytes(b"x" * 65530)
            self.invoke(hook.HookRefused("bounded"))
            self.assertLessEqual(path.stat().st_size, 65536)
            self.assertRegex(path.read_text(), r"^\d{4}-\d{2}-\d{2}T.*Z REFUSED\|bounded\n$")

    def test_default_strict_contract_and_unwritable_diagnostics(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, {"HOME": home}):
            status, out, err, _ = self.invoke(hook.HookRefused("refused"), observer=False)
            self.assertEqual((status, out), (1, ""))
            self.assertIn("refused", err)
            with patch.object(hook.os, "makedirs", side_effect=OSError("unwritable")):
                status, out, err, _ = self.invoke(hook.HookRefused("refused"))
            self.assertEqual((status, out, err), (0, "REFUSED|refused\n", ""))

    def test_generated_shell_observer_stops_before_tmux_writes_and_strict_mode_fails(self):
        import textwrap
        swift = SOURCE.parents[2] / "AgentState/HolyAgentStateBridge.swift"
        template = swift.read_text().split('static let helperScript = #"""\n', 1)[1].split('\n    """#', 1)[0]
        script = textwrap.dedent(template).replace(r'\#(helperOwnershipMarker)', '# fixture')
        script = script.replace(r'\#(HolyHostStateMirror.quote(admissionScript))',
            shlex.quote(SOURCE.read_text() + '\nraise SystemExit(hook_main())\n'))
        # The mirror is never reached on refusal. Keep its interpolation syntactically valid.
        script = script.replace(r'\#(HolyHostStateMirror.quote(HolyHostStateMirror.script))', "'raise SystemExit(99)'")
        script = script.replace(r'\#(HolyHostStateMirror.quote(HolyHostStateMirror.busyTimeoutSecondsArgument))', "'1'")
        self.assertNotIn(r'\#(', script)
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home)
            helper = folder / 'hook.sh'
            helper.write_text(script)
            tmux = folder / 'tmux'
            log = folder / 'calls'
            tmux.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$HOME/calls"\nprintf "holy\\n"\n')
            tmux.chmod(0o700)
            payload = json.dumps({"session_id": "child", "agent_id": "child", "prompt": "PRIVATE"})
            for strict in (False, True):
                env = dict(os.environ, HOME=home, TMUX='/fixture/socket,100,0', TMUX_PANE='%3',
                           PATH=home + ':' + os.environ['PATH'], HOLY_HOOK_STRICT_EXIT='1' if strict else '0')
                result = subprocess.run(['/bin/sh', str(helper), 'claude', 'finished', 'turn-finished', '--native'],
                    input=payload, text=True, capture_output=True, env=env, timeout=10)
                self.assertEqual(result.returncode, 1 if strict else 0)
                self.assertEqual(result.stdout, '')
                self.assertEqual(bool(result.stderr), strict)
            self.assertNotIn('set-option', log.read_text())
            self.assertNotIn('PRIVATE', (folder / '.local/share/holy-ghostty/hook-diagnostics.log').read_text())

    def test_macos_existing_application_support_diagnostic_destination(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, {"HOME": home}), patch.object(hook.sys, "platform", "darwin"):
            folder = Path(home, "Library/Application Support/Holy Ghostty")
            folder.mkdir(parents=True)
            self.invoke(hook.HookRefused("refused"))
            self.assertTrue((folder / "hook-diagnostics.log").exists())


if __name__ == "__main__":
    unittest.main()
