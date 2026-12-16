"""Hermetic CLI acceptance: ephemeral HTTP fixtures, no providers or live tmux."""

import base64
from dataclasses import replace
import importlib.util
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "scripts/holy-shoggoth.py"
spec = importlib.util.spec_from_file_location("holy_shoggoth", SCRIPT)
app = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = app
spec.loader.exec_module(app)


class EndpointConfigurationTests(unittest.TestCase):
    def test_user_config_aliases_custom_backends_and_helper_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config = root / ".config/holy-shoggoth/config.json"
            config.parent.mkdir(parents=True)
            serve = root / "serve"
            serve.write_text("#!/bin/sh\nexit 0\n")
            serve.chmod(0o700)
            config.write_text(json.dumps({
                "serve_bin": "~/serve",
                "solo_lease_file": "~/solo.json",
                "busy_lease_file": "~/busy.json",
                "wake_keys": {"local-31b-base": "resident", "lab-model": "lab"},
                "backend_aliases": {"my-rig": "local-31b-base", "my-lab": "lab-model"},
                "backends": [{"name": "lab-model", "url": "https://models.example.com/api/",
                              "kind": "chat", "model": "lab-v1"}],
            }))
            client = app.Client(environment={"HOME": directory}, respect_busy_lease=True)
            self.assertEqual(client._serve_path(), serve)
            self.assertEqual(client._solo_lease_path(), root / "solo.json")
            self.assertEqual(client._busy_lease_path(), root / "busy.json")
            self.assertEqual(client.polite_wake_keys["local-31b-base"], "resident")
            self.assertEqual(client.polite_wake_keys["lab-model"], "lab")
            backend = client.resolve("my-rig")
            self.assertEqual(backend.name, "local-31b-base")
            custom = client.resolve("my-lab")
            self.assertEqual(custom.endpoint, "https://models.example.com/api/v1/chat/completions")
            self.assertFalse(custom.remote)
            client.run = Mock(return_value=subprocess.CompletedProcess([], 0, "", ""))
            client.probe = Mock(side_effect=[False, True])
            self.assertTrue(client.wake_polite(custom))
            self.assertEqual(client.run.call_args.args[0], [str(serve), "wake-polite", "lab"])
            # Aliases retain the canonical identity used by the lease guard.
            (root / "busy.json").write_text(json.dumps({"pid": 12345}))
            client.pid_alive = lambda pid: True
            with self.assertRaises(app.PoliteYield):
                client._await_busy_lease(backend)

    def test_environment_overrides_config_and_data_home_selects_config_root(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config = root / ".config/holy-shoggoth/config.json"
            config.parent.mkdir(parents=True)
            config.write_text(json.dumps({"serve_bin": "/unused/helper",
                                          "solo_lease_file": "/unused/solo",
                                          "busy_lease_file": "/unused/busy"}))
            helper = root / "configured-helper"
            helper.write_text("#!/bin/sh\nexit 0\n")
            helper.chmod(0o700)
            environment = {"HOLY_SHOGGOTH_HOME": str(root / "data"),
                           "HOLY_SHOGGOTH_SERVE": str(helper),
                           "HOLY_SHOGGOTH_SOLO_LEASE_FILE": str(root / "solo"),
                           "HOLY_SHOGGOTH_BUSY_LEASE_FILE": str(root / "busy")}
            client = app.Client(environment=environment)
            self.assertEqual(client.config["serve_bin"], "/unused/helper")
            self.assertEqual(client._serve_path(), helper)
            self.assertEqual(client._solo_lease_path(), root / "solo")
            self.assertEqual(client._busy_lease_path(), root / "busy")
            explicit = root / "explicit.json"
            explicit.write_text('{"backend_aliases": {"chosen": "local-128b-solo"}}')
            client = app.Client(environment={**environment, "HOLY_SHOGGOTH_CONFIG": str(explicit)})
            self.assertEqual(client.resolve("chosen").name, "local-128b-solo")

    def test_bad_config_refuses_before_network_or_helper_execution(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "config.json"
            custom = {"name": "lab", "url": "http://models.example.com", "kind": "raw", "model": "v1"}
            invalid = [[], {"unknown": True}, {"serve_bin": 42}, {"busy_lease_file": ""},
                       {"backend_aliases": {"alias": "missing"}},
                       {"backend_aliases": {"local-31b-base": "local-70b-base"}},
                       {"backend_aliases": {"one": "two", "two": "one"}},
                       {"wake_keys": {"missing": "key"}}, {"wake_keys": {"local-31b-base": "--bad"}},
                       {"backends": {}}, {"backends": [custom, custom]},
                       {"backends": [{**custom, "name": "local-31b-base"}]},
                       {"backends": [{**custom, "remote": True}]},
                       {"backends": [{**custom, "url": "https://user:secret@example.com"}]},
                       {"backends": [{**custom, "kind": "invalid"}]}]
            with patch.object(app.urllib.request, "build_opener") as opener, patch.object(app.subprocess, "run") as run:
                for data in invalid:
                    with self.subTest(data=data):
                        config.write_text(json.dumps(data))
                        with self.assertRaises(app.Refused):
                            app.Client(environment={"HOLY_SHOGGOTH_CONFIG": str(config)})
                config.write_text("{invalid")
                with self.assertRaises(app.Refused):
                    app.Client(environment={"HOLY_SHOGGOTH_CONFIG": str(config)})
                config.unlink()
                with self.assertRaises(app.Refused):
                    app.Client(environment={"HOLY_SHOGGOTH_CONFIG": str(config)})
                opener.assert_not_called()
                run.assert_not_called()

    def test_unconfigured_backends_are_loopback_except_explicit_cloud_models(self):
        for environment in ({}, {"HOLY_SHOGGOTH_REMOTE_URL": "  "}):
            for backend in app.Client(environment=environment).backends:
                if not backend.remote:
                    self.assertEqual(app.urllib.parse.urlsplit(backend.url).hostname, "127.0.0.1")

    def test_explicit_remote_url_applies_only_to_remote_kobold_models(self):
        client = app.Client(environment={"HOLY_SHOGGOTH_REMOTE_URL": " https://models.example.com/kobold/// "})
        for original, configured in zip(app.BACKENDS, client.backends):
            if original.name.startswith("remote-"):
                self.assertEqual(configured.endpoint, "https://models.example.com/kobold/api/v1/generate")
            else:
                self.assertEqual(configured, original)

    def test_invalid_configuration_fails_before_any_probe(self):
        for value in ("models.example.com", "file:///model", "http://", "http://host:bad",
                      "http://host:0", "http://host:65536", "http://user:secret@example.com",
                      "http://host/?token=secret", "http://host/#fragment", "http://bad host"):
            with self.subTest(value=value), self.assertRaises(app.Refused):
                app.Client(environment={"HOLY_SHOGGOTH_REMOTE_URL": value})


class Server:
    def __init__(self):
        self.requests = []
        self.lock = threading.Lock()
        self.active = self.peak = self.sequence = 0
        self.responses = {}
        self.stream = False
        self.broken_stream = False
        self.delay = 0
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                with fixture.lock:
                    fixture.requests.append(
                        ("GET", self.path, None, dict(self.headers))
                    )
                code, value = fixture.responses.get(
                    self.path, (404, {"error": "missing"})
                )
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(value).encode())

            def do_POST(self):
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                with fixture.lock:
                    fixture.requests.append(
                        ("POST", self.path, data, dict(self.headers))
                    )
                    fixture.sequence += 1
                    number = fixture.sequence
                    fixture.active += 1
                    fixture.peak = max(fixture.peak, fixture.active)
                try:
                    time.sleep(fixture.delay)
                    if self.path in fixture.responses:
                        code, value = fixture.responses[self.path]
                        self.send_response(code)
                        self.send_header("Content-Type", "application/json")
                        self.end_headers()
                        self.wfile.write(json.dumps(value).encode())
                        return
                    kobold = self.path.startswith("/api/")
                    if self.path.endswith("/generate/stream") and not fixture.stream:
                        self.send_response(404)
                        self.end_headers()
                        return
                    self.send_response(200)
                    self.send_header(
                        "Content-Type",
                        "text/event-stream" if fixture.stream else "application/json",
                    )
                    self.end_headers()
                    text = f"branch-{number}\u2014end\n[operator]:must trim"
                    if fixture.stream:
                        for chunk in (text[:5], text[5:]):
                            value = (
                                {"token": chunk}
                                if kobold
                                else {
                                    "choices": [
                                        {"delta": {"content": chunk}}
                                        if "/chat/" in self.path
                                        else {"text": chunk}
                                    ]
                                }
                            )
                            self.wfile.write(
                                b"data: " + json.dumps(value).encode() + b"\n\n"
                            )
                            self.wfile.flush()
                        if not fixture.broken_stream:
                            ending = (
                                b'data: {"token":"","finish_reason":"stop"}\n\n'
                                if kobold
                                else b"data: [DONE]\n\n"
                            )
                            self.wfile.write(ending)
                    else:
                        value = (
                            {"results": [{"text": text}]}
                            if kobold
                            else {
                                "choices": [
                                    {"message": {"content": text}}
                                    if "/chat/" in self.path
                                    else {"text": text}
                                ]
                            }
                        )
                        self.wfile.write(json.dumps(value).encode())
                finally:
                    with fixture.lock:
                        fixture.active -= 1

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()


class ShoggothTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = Server()

    @classmethod
    def tearDownClass(cls):
        cls.server.close()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="holy-shoggoth-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.workspace = self.root / "workspace"
        self.workspace.mkdir()
        self.home = self.root / "data"
        self.backend = app.Backend("fixture", self.server.url, "raw", "fixture-model")
        self.client = app.Client(environment={})
        self.server.requests.clear()
        self.server.responses.clear()
        self.server.stream = self.server.broken_stream = False
        self.server.delay = self.server.peak = self.server.sequence = 0
        self.sessions = []
        self.addCleanup(self.close_sessions)

    def close_sessions(self):
        for session in self.sessions:
            if not session.stream.closed:
                session.close()

    def session(self, frame="salon"):
        session = app.Session(self.home, self.workspace, self.backend, frame)
        self.sessions.append(session)
        return session

    def harness(self, frame="salon", choices=("1",)):
        output = []
        hooks = Mock()
        harness = app.Harness(
            self.session(frame),
            self.client,
            self.backend,
            hooks=hooks,
            input_fn=Mock(side_effect=choices),
            output=output.append,
        )
        harness.output_lines = output
        return harness

    def test_catalogue_exact_priority_and_routes(self):
        self.assertEqual(
            [b.name for b in app.BACKENDS],
            [
                "local-70b-base",
                "local-31b-base",
                "local-128b-solo",
                "local-31b-creative",
                "local-31b-instruct",
                "local-31b-literary",
                "local-31b-voice",
                "remote-gpu",
                "remote-27b",
                "remote-24b-base",
                "remote-24b-dialogue",
                "or-llama-405b-base",
                "or-hermes-405b",
                "or-r1-zero",
            ],
        )
        self.assertEqual(
            app.BACKENDS[0].endpoint, "http://127.0.0.1:5001/v1/completions"
        )
        self.assertEqual(
            app.BACKENDS[1].endpoint, "http://127.0.0.1:5006/v1/completions"
        )
        or_backend = next(b for b in app.BACKENDS if b.name == "or-llama-405b-base")
        self.assertEqual(
            or_backend.endpoint, "https://openrouter.ai/api/v1/completions"
        )

    def test_auto_uses_model_identity_and_falls_back_in_priority(self):
        backends = [
            replace(b, url=self.server.url + f"/{i}")
            for i, b in enumerate(app.BACKENDS)
        ]
        self.server.responses["/0/v1/models"] = (200, {"data": [{"id": "wrong-model"}]})
        self.server.responses["/1/v1/models"] = (200, {"data": [{"id": "wrong-model"}]})
        self.server.responses["/2/api/extra/version"] = (200, {"version": "1.0"})
        client = app.Client(environment={}, backends=backends)
        self.assertEqual(client.resolve("auto"), backends[2])
        self.assertEqual(
            [r[1] for r in self.server.requests],
            ["/0/v1/models", "/1/v1/models", "/2/api/extra/version"],
        )
        self.server.responses["/0/v1/models"] = (
            200,
            {"data": [{"id": f"/local/models/{backends[0].model}"}]},
        )
        self.assertEqual(client.resolve("auto"), backends[0])

    def test_auto_openrouter_requires_key_and_model_presence(self):
        backends = [
            replace(b, url=self.server.url + f"/{i}")
            for i, b in enumerate(app.BACKENDS)
        ]
        or_idx = next(i for i, b in enumerate(backends) if b.remote)
        self.server.responses[f"/{or_idx}/v1/models"] = (
            200,
            {"data": [{"id": backends[or_idx].model}]},
        )
        with self.assertRaises(app.Refused):
            app.Client(environment={}, backends=backends).resolve("auto")
        self.assertFalse(
            any(r[1].startswith(f"/{or_idx}/") for r in self.server.requests)
        )
        client = app.Client(
            environment={"OPENROUTER_API_KEY": "test-only-token"}, backends=backends
        )
        self.assertEqual(client.resolve("auto"), backends[or_idx])
        self.assertEqual(
            self.server.requests[-1][3]["Authorization"], "Bearer test-only-token"
        )

    def test_probe_timeout_is_400ms(self):
        with patch.object(self.client, "request", side_effect=TimeoutError) as request:
            self.assertFalse(self.client.probe(self.backend))
        self.assertEqual(request.call_args.kwargs["timeout"], 0.4)

    def test_explicit_url_identifies_kobold_and_mlx(self):
        self.server.responses["/api/extra/version"] = (200, {"version": "1.0"})
        self.server.responses["/api/v1/model"] = (200, {"result": "fixture-kobold"})
        self.assertEqual(self.client.resolve(self.server.url).model, "fixture-kobold")
        self.server.responses.clear()
        self.server.responses["/v1/models"] = (200, {"data": [{"id": "fixture-mlx"}]})
        backend = self.client.resolve(self.server.url)
        self.assertEqual((backend.kind, backend.model), ("raw", "fixture-mlx"))
        self.assertEqual(self.client.resolve(self.server.url + "/").kind, "raw")
        self.assertEqual(
            self.client.resolve(self.server.url + "/v1/completions").endpoint,
            self.server.url + "/v1/completions",
        )
        for url in (
            "file:///etc/passwd",
            "https://key:secret@example.com",
            "https://host?key=secret",
        ):
            with self.subTest(url=url), self.assertRaises(app.Refused):
                self.client.resolve(url)

    def test_kobold_exact_samplers_stream_fallback_and_stop_trim(self):
        backend = replace(self.backend, kind="kobold")
        text = self.client.generate(backend, "document", app.stops_for("salon"))
        self.assertRegex(text, r"^branch-\d+,end$")
        posts = [r for r in self.server.requests if r[0] == "POST"]
        self.assertEqual(
            [p[1] for p in posts], ["/api/extra/generate/stream", "/api/v1/generate"]
        )
        body = posts[-1][2]
        self.assertEqual(
            body,
            {
                "prompt": "document",
                "max_length": 280,
                "temperature": 0.95,
                "min_p": 0.06,
                "top_p": 1.0,
                "top_k": 0,
                "dry_multiplier": 0.8,
                "dry_base": 1.75,
                "dry_allowed_length": 2,
                "xtc_threshold": 0.10,
                "xtc_probability": 0.45,
                "banned_tokens": ["\u2014", " \u2014"],
                "stop_sequence": app.stops_for("salon"),
                "trim_stop": True,
            },
        )

    def test_raw_and_amnesia_payloads_over_real_http(self):
        client = app.Client(environment={"OPENROUTER_API_KEY": "test-only-token"})
        for kind, remote in (("raw", False), ("raw", True), ("chat", True)):
            with self.subTest(kind=kind, remote=remote):
                backend = replace(self.backend, kind=kind, remote=remote)
                text = client.generate(
                    backend, "original raw dossier", ["\n[operator]:"], 0.7, 32
                )
                self.assertNotIn("\u2014", text)
                _, path, payload, headers = self.server.requests[-1]
                self.assertEqual(payload["min_p"], 0.06)
                self.assertEqual(payload["temperature"], 0.7)
                self.assertEqual(payload["max_tokens"], 32)
                if kind == "chat":
                    self.assertEqual(
                        payload["messages"],
                        [
                            {"role": "system", "content": ""},
                            {"role": "user", "content": "original raw dossier"},
                        ],
                    )
                else:
                    self.assertEqual(payload["prompt"], "original raw dossier")
                    self.assertNotIn("messages", payload)
                    if not remote:
                        self.assertEqual(payload["xtc_threshold"], 0.10)
                        self.assertEqual(payload["xtc_probability"], 0.0)
                        self.assertEqual(payload["repetition_penalty"], 1.08)
                        self.assertEqual(payload["repetition_context_size"], 64)
                    else:
                        self.assertNotIn("xtc_threshold", payload)
                        self.assertNotIn("repetition_penalty", payload)
                for tag in ("<start_of_turn>", "<|im_start|>", "[INST]"):
                    self.assertNotIn(tag, json.dumps(payload))
                self.assertEqual("Authorization" in headers, remote)
                self.assertEqual("model" in payload, remote)

    def test_sse_for_all_protocols_and_broken_stream_does_not_retry(self):
        self.server.stream = True
        for kind in ("kobold", "raw", "chat"):
            with self.subTest(kind=kind):
                self.assertRegex(
                    self.client.generate(
                        replace(self.backend, kind=kind), "p", ["\n[operator]:"]
                    ),
                    r"^branch-\d+,end$",
                )
        self.server.requests.clear()
        self.server.broken_stream = True
        with self.assertRaisesRegex(app.Refused, "without completion"):
            self.client.generate(self.backend, "p", [])
        self.assertEqual(len(self.server.requests), 1)

    def test_generation_failure_does_not_retry_or_expose_response_body(self):
        for code in (401, 429, 500):
            self.server.requests.clear()
            self.server.responses["/v1/completions"] = (code, {"error": "secret-token"})
            with self.assertRaises(app.Refused) as error:
                self.client.generate(self.backend, "p", [])
            self.assertNotIn("secret-token", str(error.exception))
            self.assertEqual(len(self.server.requests), 1)

    def test_frames_and_pure_raw_continuation(self):
        for frame, who in (
            ("salon", "counterpart"),
            ("adversary", "redteam"),
            ("council", "architect"),
            ("dmt", "psychonaut"),
            ("thoth", "logos"),
            ("marginalia", "folio"),
            ("collider", "savant"),
            ("blindseer", "blindseer"),
            ("retrospect", "archivist-2036"),
            ("raw", ""),
        ):
            session = self.session(frame)
            session.add("user", "seed", self.backend)
            prompt = session.prompt()
            if frame == "raw":
                self.assertEqual(prompt, "seed")
                self.assertEqual(app.stops_for(frame), [])
            else:
                self.assertIn("workspace", prompt)
                self.assertIn("[operator]: seed", prompt)
                self.assertTrue(prompt.endswith(f"[{who}]:"))
            session.add("shoggoth", "tail", self.backend)
            self.assertTrue(session.prompt().endswith("tail"))

    def test_file_mentions_dossiers_and_transactional_validation(self):
        (self.workspace / "notes.txt").write_text("workspace facts")
        harness = self.harness("raw")
        harness.user("@notes.txt")
        self.assertEqual(
            harness.session.buffer(),
            "=== FILE: notes.txt ===\nworkspace facts\n=== END FILE ===",
        )
        self.assertEqual(harness.session.active()[0]["attachment"], "notes.txt")
        before = harness.session.path.read_bytes()
        with self.assertRaises(FileNotFoundError):
            harness.user("@notes.txt @missing.txt ask")
        self.assertEqual(harness.session.path.read_bytes(), before)
        harness.user("@notes.txt explain")
        self.assertEqual(harness.session.active()[-1]["text"], "explain")

    def test_attachments_reject_escape_symlinks_binary_large_and_device(self):
        (self.workspace / "binary").write_bytes(b"one\0two")
        (self.workspace / "large").write_bytes(b"x" * (app.FILE_LIMIT + 1))
        (self.workspace / "bad-utf8").write_bytes(b"\xff")
        (self.workspace / "link").symlink_to(self.root)
        os.mkfifo(self.workspace / "fifo")
        workspace = app.Workspace(self.workspace)
        for name in (
            "../outside",
            "/etc/passwd",
            "binary",
            "large",
            "bad-utf8",
            "link",
            "fifo",
        ):
            with self.subTest(name=name), self.assertRaises((app.Refused, OSError)):
                workspace.read(name)

    def test_read_commands_allowlist_runs_without_shell(self):
        (self.workspace / "notes.txt").write_text("alpha\nbeta\ngamma\n")
        workspace = app.Workspace(self.workspace)
        self.assertIn("notes.txt", workspace.command("ls -la"))
        self.assertEqual(workspace.command("head -n 1 notes.txt"), "alpha\n")
        self.assertEqual(workspace.command("tail -n 1 notes.txt"), "gamma\n")
        self.assertEqual(workspace.command("sed -n '2,2p' notes.txt"), "beta\n")
        if app.shutil.which("rg", path="/opt/homebrew/bin:/usr/bin:/bin"):
            self.assertIn("beta", workspace.command("rg -n beta notes.txt"))
        subprocess.run(
            ["git", "init", "-q", str(self.workspace)],
            check=True,
            capture_output=True,
            env={
                "PATH": "/usr/bin:/bin",
                "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": os.devnull,
            },
        )
        self.assertIn("notes.txt", workspace.command("git status --short"))

    def test_read_commands_reject_mutations_injection_traversal_and_dangerous_options(
        self,
    ):
        (self.workspace / "notes.txt").write_text("alpha\n")
        workspace = app.Workspace(self.workspace)
        for command in (
            "rm notes.txt",
            "ls; rm x",
            "ls | cat",
            "ls && cat x",
            "ls $(pwd)",
            "head ../outside",
            "head /etc/passwd",
            "git -c alias.x=bad status",
            "git log -n 2 --output=x",
            "git status --porcelain=v2 --untracked-files=all",
            "rg --pre=evil alpha",
            "rg --files /",
            "sed -n '1w x' notes.txt",
            "sed -n 'e' notes.txt",
            "tail -f notes.txt",
            "head -n -1 notes.txt",
            "ls -R /",
            "curl https://example.com",
        ):
            with (
                self.subTest(command=command),
                self.assertRaises((app.Refused, ValueError)),
            ):
                workspace.command(command)
        self.assertEqual((self.workspace / "notes.txt").read_text(), "alpha\n")

    def test_tools_off_by_default_and_bounded_opt_in(self):
        harness = self.harness()
        (self.workspace / "notes.txt").write_text("ground truth\n")
        harness.client = Mock()
        harness.client.generate.return_value = "$ head -n 1 notes.txt"
        harness.user("inspect")
        harness.generate()
        self.assertEqual(harness.session.active()[-1]["role"], "shoggoth")
        harness.command("/tools on")
        harness.generate()
        self.assertEqual(harness.session.active()[-1]["role"], "tool")
        self.assertIn("ground truth", harness.session.active()[-1]["text"])
        harness.client.generate.return_value = "$ rm notes.txt"
        with self.assertRaises(app.Refused):
            harness.generate()
        self.assertTrue((self.workspace / "notes.txt").exists())

    def test_four_way_loom_parallel_selection_edit_undo_and_reload(self):
        self.server.delay = 0.08
        harness = self.harness(choices=("0", "3"))
        harness.user("seed")
        harness.command("/loom 4")
        self.assertEqual(self.server.peak, 4)
        chosen = harness.session.active()[-1]
        self.assertEqual(len(chosen["candidates"]), 4)
        self.assertEqual(chosen["selected_index"], 2)
        self.assertEqual(chosen["text"], chosen["candidates"][2])
        harness.command("/edit replacement tail")
        self.assertTrue(harness.session.prompt().endswith("replacement tail"))
        self.assertIn(chosen["turn_id"], harness.session.turns)
        harness.command("/undo")
        self.assertEqual(harness.session.active()[-1]["role"], "user")
        expected, ident = harness.session.buffer(), harness.session.id
        original_events = harness.session.path.read_text()
        harness.session.close()
        resumed = app.Session(self.home, self.workspace, session_id=ident)
        self.sessions.append(resumed)
        self.assertEqual(resumed.buffer(), expected)
        self.assertEqual(
            resumed.turns[chosen["turn_id"]]["candidates"], chosen["candidates"]
        )
        self.assertEqual(resumed.path.read_text(), original_events)
        self.assertEqual(app.Session.latest(self.home, self.workspace), ident)

    def test_reroll_preserves_alternates_and_failed_reroll_restores_head(self):
        harness = self.harness()
        harness.user("seed")
        harness.generate()
        original = harness.session.head
        harness.command("/reroll")
        reroll = harness.session.head
        self.assertNotEqual(original, reroll)
        self.assertEqual(
            harness.session.turns[original]["parent_turn_id"],
            harness.session.turns[reroll]["parent_turn_id"],
        )
        self.server.responses["/v1/completions"] = (500, {})
        with self.assertRaises(app.Refused):
            harness.command("/reroll")
        self.assertEqual(harness.session.head, reroll)

    def test_cancelled_picker_retains_all_candidates(self):
        harness = self.harness(choices=(EOFError(),))
        harness.user("seed")
        with self.assertRaises(EOFError):
            harness.generate(4)
        self.assertEqual(len(harness.session.active()[-1]["candidates"]), 4)
        self.assertEqual(
            harness.hooks.state.call_args.args[:2], ("idle", "turn-complete")
        )

    def test_partial_loom_failure_preserves_successful_siblings_without_advancing_head(
        self,
    ):
        harness = self.harness()
        harness.user("seed")
        previous = harness.session.head
        harness.client = Mock()
        harness.client.generate.side_effect = [
            "one",
            app.Refused("HTTP 500"),
            "three",
            "four",
        ]
        with self.assertRaisesRegex(app.Refused, "1 of 4"):
            harness.generate(4)
        self.assertEqual(harness.session.head, previous)
        saved = list(harness.session.turns.values())[-1]
        self.assertEqual(len(saved["candidates"]), 3)
        self.assertEqual(set(saved["candidates"]), {"one", "three", "four"})
        self.assertEqual(len(saved["candidate_slots"]), 3)
        self.assertEqual(saved["candidate_slots"], sorted(saved["candidate_slots"]))
        self.assertEqual(len(saved["candidate_errors"]), 1)
        self.assertEqual(saved["candidate_errors"][0]["error"], "HTTP 500")
        self.assertEqual(
            set(saved["candidate_slots"]) | {saved["candidate_errors"][0]["index"]},
            {0, 1, 2, 3},
        )

    def test_empty_model_turn_keeps_speaker_after_selection_and_edit(self):
        harness = self.harness(choices=("2",))
        harness.user("seed")
        harness.client = Mock()
        harness.client.generate.side_effect = ["", "chosen"]
        harness.generate(2)
        self.assertTrue(harness.session.buffer().endswith("\n[counterpart]:chosen"))
        harness.command("/edit")
        harness.command("/edit steered")
        self.assertTrue(harness.session.buffer().endswith("\n[counterpart]:steered"))

    def test_backend_swap_frame_and_temp_persist_and_publish_metadata(self):
        harness = self.harness()
        replacement = replace(self.backend, name="other", model="other-model")
        harness.client = Mock()
        harness.client.resolve.return_value = replacement
        harness.command("/backend other")
        harness.command("/frame adversary")
        harness.command("/temp 0.6")
        self.assertEqual(harness.backend, replacement)
        self.assertEqual(harness.session.settings["backend"], "other")
        self.assertEqual(harness.session.settings["frame"], "adversary")
        self.assertEqual(harness.session.settings["temp"], 0.6)
        self.assertEqual(harness.hooks.metadata.call_count, 2)

    def test_frame_change_between_continuations_records_new_speaker(self):
        harness = self.harness()
        harness.user("seed")
        harness.generate()
        harness.command("/frame adversary")
        self.assertTrue(harness.session.prompt().endswith("[redteam]:"))
        harness.generate()
        self.assertIn("\n[redteam]: ", harness.session.buffer())

    def test_tree_is_bounded_and_excludes_git_and_symlinks(self):
        (self.workspace / "notes.txt").write_text("notes")
        (self.workspace / ".git").mkdir()
        (self.workspace / ".git/config").write_text("private metadata")
        (self.workspace / "external").symlink_to(self.root)
        harness = self.harness()
        harness.command("/tree")
        tree = harness.session.active()[-1]["text"]
        self.assertIn("notes.txt", tree)
        self.assertNotIn("config", tree)
        self.assertNotIn("external", tree)
        (self.workspace / "two.txt").write_text("two")
        with self.assertRaisesRegex(app.Refused, "exceeds 1 files"):
            harness.workspace.files(limit=1)

    def test_empty_edit_and_raw_branch_do_not_duplicate_prompt_tags(self):
        harness = self.harness("raw", choices=("2",))
        harness.user("seed")
        harness.generate(2)
        harness.command("/edit")
        self.assertEqual(harness.session.buffer(), "seed")
        harness.generate(1)
        self.assertNotIn("[counterpart]", harness.session.buffer())

    def test_session_lock_malformed_event_and_foreign_workspace_fail_closed(self):
        session = self.session()
        with self.assertRaises(app.Refused):
            app.Session(self.home, self.workspace, session_id=session.id)
        session.close()
        with self.assertRaises(app.Refused):
            app.Session(self.home, self.root, session_id=session.id)
        with session.path.open("a") as stream:
            stream.write('{"type":')
        with self.assertRaisesRegex(app.Refused, "partial"):
            app.Session(self.home, self.workspace, session_id=session.id)
        with self.assertRaises(app.Refused):
            app.Session(self.home, self.workspace, session_id="../../escape")

    def test_resume_restores_settings_but_requires_fresh_tool_opt_in(self):
        session = self.session()
        session.configure(frame="council", temp=0.5, loom=4, read_tools=True)
        session.add("user", "seed", self.backend)
        expected, ident = session.buffer(), session.id
        session.close()
        resumed = app.Session(self.home, self.workspace, session_id=ident)
        self.sessions.append(resumed)
        self.assertEqual(resumed.buffer(), expected)
        self.assertEqual(resumed.settings["temp"], 0.5)
        self.assertEqual(resumed.settings["loom"], 4)
        self.assertFalse(resumed.settings["read_tools"])

    def test_fork_keeps_whole_tree_and_config(self):
        harness = self.harness()
        harness.user("seed")
        harness.generate()
        harness.command("/edit alternate")
        original = harness.session
        expected = original.buffer()
        harness.command("/fork")
        fork = harness.session
        self.sessions.append(fork)
        self.assertNotEqual(fork.id, original.id)
        self.assertEqual(fork.turns, original.turns)
        self.assertEqual(fork.buffer(), expected)
        self.assertTrue(original.stream.closed)

    def test_completion_slash_commands_and_safe_workspace_paths(self):
        harness = self.harness()
        (self.workspace / "nested").mkdir()
        (self.workspace / "nested/notes.txt").write_text("notes")
        (self.workspace / "external").symlink_to(self.root)
        self.assertEqual(harness.complete("/lo", 0), "/loom ")
        self.assertEqual(harness.complete("@nest", 0), "@nested/")
        self.assertEqual(harness.complete("@nested/no", 0), "@nested/notes.txt ")
        self.assertIsNone(harness.complete("@external", 0))
        self.assertIsNone(harness.complete("@../", 0))

    def test_mocked_holy_metadata_owner_and_lifecycle(self):
        session = self.session()
        helper = self.root / ".local/share/holy-ghostty/holy-agent-state"
        helper.parent.mkdir(parents=True)
        helper.write_text("#!/bin/sh\nexit 0\n")
        helper.chmod(0o755)
        owner = f"v1|shoggoth|100|1|200|300|0123456789abcdef01234567|{session.id}"
        calls = []

        def run(argv, **kwargs):
            calls.append(argv)
            return subprocess.CompletedProcess(
                argv, 0, owner + "\n" if "display-message" in argv else "", ""
            )

        hooks = app.HolyHooks(
            {
                "HOME": str(self.root),
                "TMUX": "/fixture/socket,100,0",
                "TMUX_PANE": "%2",
            },
            run,
        )
        harness = app.Harness(
            session, self.client, self.backend, hooks=hooks, output=lambda x: None
        )
        harness.start()
        harness.user("seed")
        harness.generate()
        harness.command("/frame council")
        harness.hook("state", "ended", "exit", session)
        states = [c[2:4] for c in calls if c[0] == str(helper)]
        self.assertEqual(
            states,
            [
                ["idle", "turn-complete"],
                ["working", "prompt"],
                ["idle", "turn-complete"],
                ["ended", "exit"],
            ],
        )
        published = [c for c in calls if "if-shell" in c]
        self.assertEqual(len(published), 2)
        wire = json.loads(base64.b64decode(shlex.split(published[-1][-2])[-1]))
        self.assertEqual(wire["owner"], owner)
        self.assertEqual(wire["source"], "shoggoth")
        self.assertEqual(wire["conversation"], session.id)
        self.assertEqual(wire["model"], "fixture:fixture-model (council)")
        self.assertEqual(wire["model_observed_ms"], wire["observed_ms"])

    def test_holy_refuses_unadmitted_owner_and_is_noop_outside_tmux(self):
        session = self.session()
        run = Mock(
            return_value=subprocess.CompletedProcess([], 0, "v1|codex|foreign", "")
        )
        hooks = app.HolyHooks(
            {
                "HOME": str(self.root),
                "TMUX": "/fixture/socket,100,0",
                "TMUX_PANE": "%2",
            },
            run,
        )
        with self.assertRaisesRegex(app.Refused, "not admitted"):
            hooks.metadata(session, self.backend)
        self.assertEqual(run.call_count, 1)
        run.reset_mock()
        hooks = app.HolyHooks({}, run)
        hooks.metadata(session, self.backend)
        hooks.state("working", "prompt", session)
        run.assert_not_called()

    def cli(self, *args):
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPT), *args],
            cwd=self.workspace,
            env={
                "PATH": os.defpath,
                "HOME": str(self.root),
                "HOLY_SHOGGOTH_HOME": str(self.home),
            },
            capture_output=True,
            text=True,
            timeout=10,
        )

    def test_real_cli_once_resume_continue_help_version_and_validation(self):
        self.server.responses["/v1/models"] = (200, {"data": [{"id": "fixture-model"}]})
        first = self.cli(
            "--backend", self.server.url, "--frame", "raw", "--once", "seed"
        )
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertIn("=== Holy Shoggoth (backend=", first.stdout)
        ident = first.stdout.split("Session: ")[1].splitlines()[0]
        second = self.cli("--session", ident, "--once", "more")
        self.assertEqual(second.returncode, 0, second.stderr)
        third = self.cli("-c", "--once", "last", "--loom", "4")
        self.assertEqual(third.returncode, 0, third.stderr)
        self.assertIn("[4]", third.stdout)
        self.assertEqual(self.cli("--version").stdout.strip(), "Holy Shoggoth 1.0.0")
        self.assertEqual(self.cli("--help").returncode, 0)
        for args in (("--temp", "nan"), ("--loom", "0"), ("--max-tokens", "-1")):
            with self.subTest(args=args):
                self.assertEqual(self.cli(*args).returncode, 2)
        self.assertNotIn(
            "test-only-token",
            "".join(p.read_text() for p in (self.home / "sessions").glob("*.jsonl")),
        )

    def test_terminal_controls_are_escaped(self):
        self.assertEqual(app.visible("a\x1b[2Jb\x07\n"), "a\\x1b[2Jb\\x07\n")

    def _make_executable(self, path: Path, body: str) -> Path:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body, encoding="utf-8")
        path.chmod(0o755)
        return path

    def test_polite_auto_wake_recovers_offline_31b_and_deduplicates_loom_wake(self):
        dead_server = Server()
        dead_url = dead_server.url
        dead_server.close()

        serve = self._make_executable(
            self.root / ".local/bin/shoggoth-serve",
            "#!/bin/sh\nexit 0\n",
        )
        backend = app.Backend(
            "local-31b-base", dead_url, "raw", "gemma-4-31b-base-mlx"
        )
        woke = {"online": False}
        env = {"HOME": str(self.root)}

        def fake_run(argv, **_kwargs):
            self.assertEqual(argv, [str(serve), "wake-polite", "local-31b-base"])
            woke["online"] = True
            return subprocess.CompletedProcess(argv, 0, "READY\n", "")

        client = app.Client(environment=env, backends=(backend,), run=fake_run)
        real_request = client.request

        def switched_request(url, payload=None, remote=False, timeout=120):
            if woke["online"] and url.startswith(dead_url):
                url = self.server.url + url[len(dead_url) :]
            return real_request(url, payload=payload, remote=remote, timeout=timeout)

        self.server.responses["/v1/models"] = (
            200,
            {"data": [{"id": "/local/models/gemma-4-31b-base-mlx"}]},
        )
        run_spy = Mock(side_effect=fake_run)
        client.run = run_spy
        with patch.object(client, "request", side_effect=switched_request):
            session = app.Session(self.home, self.workspace, backend, "salon")
            self.sessions.append(session)
            harness = app.Harness(
                session,
                client,
                backend,
                hooks=Mock(),
                input_fn=Mock(return_value="1"),
                output=lambda _line: None,
            )
            harness.user("wake test")
            harness.generate(4)
        self.assertEqual(run_spy.call_count, 1)
        self.assertEqual(len(session.active()[-1]["candidates"]), 4)

    def test_polite_auto_wake_yields_on_solo_lease_and_exit_75(self):
        dead_server = Server()
        dead_url = dead_server.url
        dead_server.close()

        serve = self._make_executable(
            self.root / ".local/bin/shoggoth-serve",
            "#!/bin/sh\nexit 75\n",
        )
        backend = app.Backend(
            "local-31b-base", dead_url, "raw", "gemma-4-31b-base-mlx"
        )
        fallback = app.Backend("remote-gpu", self.server.url, "kobold", "remote-gpu-24b")
        self.server.responses["/api/extra/version"] = (200, {"version": "1.125.1"})

        lease = self.root / ".local/share/holy-shoggoth/leases/solo_lease.json"
        lease.parent.mkdir(parents=True, exist_ok=True)
        lease.write_text('{"port": 5002}\n', encoding="utf-8")

        run_spy = Mock(
            return_value=subprocess.CompletedProcess(
                [str(serve), "wake-polite", "local-31b-base"], 75, "", "POLITE_YIELD"
            )
        )
        client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(backend, fallback),
            run=run_spy,
        )
        # Lease file yields immediately without spawning shoggoth-serve; auto falls through to remote-gpu.
        self.assertEqual(client.resolve("auto"), fallback)
        run_spy.assert_not_called()
        with self.assertRaisesRegex(app.Refused, "POLITE_YIELD.*128B"):
            client.generate(backend, "prompt", ["\n[operator]:"])
        run_spy.assert_not_called()

        # Without lease file, exit 75 from shoggoth-serve wake-polite also yields cleanly.
        lease.unlink()
        self.assertEqual(client.resolve("auto"), fallback)
        self.assertEqual(run_spy.call_count, 1)
        with self.assertRaisesRegex(app.Refused, "POLITE_YIELD.*128B"):
            client.generate(backend, "prompt", ["\n[operator]:"])
        self.assertEqual(run_spy.call_count, 2)

    def test_json_no_hooks_and_raw_frame_preserve_em_dash(self):
        self.server.responses["/v1/models"] = (200, {"data": [{"id": "fixture-model"}]})
        # Server fixture emits an em-dash ("branch-N\u2014end"): raw must preserve it, salon must scrub it.
        raw_run = subprocess.run(
            [
                sys.executable,
                "-B",
                str(SCRIPT),
                "--backend",
                self.server.url,
                "--frame",
                "raw",
                "--loom",
                "2",
                "--no-hooks",
                "--json",
                "--once",
                "<title>",
            ],
            cwd=self.workspace,
            env={
                "PATH": os.defpath,
                "HOME": str(self.root),
                "HOLY_SHOGGOTH_HOME": str(self.home),
                "TMUX": "/tmp/fake-tmux,999,0",
                "TMUX_PANE": "%99",
            },
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(raw_run.returncode, 0, raw_run.stderr)
        self.assertEqual(raw_run.stderr, "")
        payload = json.loads(raw_run.stdout)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["schema"], "holy-shoggoth-turn/1")
        self.assertEqual(payload["frame"], "raw")
        self.assertEqual(len(payload["candidates"]), 2)
        self.assertIn("\u2014", payload["text"])

        salon_run = self.cli(
            "--backend",
            self.server.url,
            "--frame",
            "salon",
            "--no-hooks",
            "--json",
            "--once",
            "seed",
        )
        self.assertEqual(salon_run.returncode, 0, salon_run.stderr)
        salon_payload = json.loads(salon_run.stdout)
        self.assertNotIn("\u2014", salon_payload["text"])
        self.assertEqual(self.cli("--json").returncode, 2)

    def test_cli_json_polite_yield_exits_75_and_wait_polite_recovers(self):
        dead_server = Server()
        dead_url = dead_server.url
        dead_server.close()

        lease = self.root / ".local/share/holy-shoggoth/leases/solo_lease.json"
        lease.parent.mkdir(parents=True, exist_ok=True)
        lease.write_text('{"port": 5002}\n', encoding="utf-8")

        backend = app.Backend(
            "local-31b-base", dead_url, "raw", "gemma-4-31b-base-mlx"
        )
        serve = self._make_executable(
            self.root / ".local/bin/shoggoth-serve", "#!/bin/sh\nexit 0\n"
        )
        slept = []

        def fake_sleep(seconds):
            slept.append(seconds)
            if lease.exists():
                lease.unlink()

        woke = {"online": False}

        def fake_run(argv, **_kwargs):
            self.assertEqual(argv, [str(serve), "wake-polite", "local-31b-base"])
            woke["online"] = True
            return subprocess.CompletedProcess(argv, 0, "READY\n", "")

        client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(backend,),
            run=fake_run,
            wait_polite_seconds=9.0,
            sleep_fn=fake_sleep,
        )
        real_request = client.request
        self.server.responses["/v1/models"] = (
            200,
            {"data": [{"id": "/local/models/gemma-4-31b-base-mlx"}]},
        )

        def switched_request(url, payload=None, remote=False, timeout=120):
            if woke["online"] and url.startswith(dead_url):
                url = self.server.url + url[len(dead_url) :]
            return real_request(url, payload=payload, remote=remote, timeout=timeout)

        with patch.object(client, "request", side_effect=switched_request):
            out = client.generate(backend, "<title>", [], 0.9, 16, scrub_dashes=False)
        self.assertTrue(len(slept) >= 1)
        self.assertIn("\u2014", out)
        # Also verify main() JSON envelope + exit 75 when PoliteYield is raised.
        lease.write_text('{"port": 5002}\n', encoding="utf-8")
        no_wait_client = app.Client(
            environment={"HOME": str(self.root)}, backends=(backend,)
        )
        with (
            patch.dict(os.environ, {"HOLY_SHOGGOTH_HOME": str(self.home)}),
            patch.object(app, "Client", return_value=no_wait_client),
            patch("sys.stdout") as fake_stdout,
        ):
            chunks = []
            fake_stdout.write.side_effect = chunks.append
            rc = app.main(
                [
                    "--backend",
                    "local-31b-base",
                    "--frame",
                    "raw",
                    "--no-hooks",
                    "--json",
                    "--once",
                    "seed",
                ]
            )
        self.assertEqual(rc, 75)
        err_json = json.loads("".join(chunks))
        self.assertEqual(err_json["ok"], False)
        self.assertEqual(err_json["code"], "polite_yield")
        self.assertEqual(err_json["retry_after_seconds"], 5)

    def test_busy_lease_protects_kv_cache_and_ignores_stale_pid(self):
        # :5006 mock server is ONLINE — without busy_lease.json check, generate would hit HTTP and evict KV cache.
        backend = app.Backend(
            "local-31b-base", self.server.url, "raw", "gemma-4-31b-base-mlx"
        )
        busy = self.root / ".local/share/holy-shoggoth/leases/busy_lease.json"
        busy.parent.mkdir(parents=True, exist_ok=True)
        busy.write_text('{"pid": 424242, "started_at": "2026-12-04T12:00:00Z"}\n')
        self.server.requests.clear()

        # 1. Live PID + respect_busy_lease=True -> PoliteYield BEFORE any HTTP request reaches :5006.
        live_client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(backend,),
            respect_busy_lease=True,
            pid_alive_fn=lambda pid: pid == 424242,
        )
        with self.assertRaisesRegex(app.PoliteYield, "batch-generation.*KV cache"):
            live_client.generate(backend, "<title>", [], 0.9, 16, scrub_dashes=False)
        self.assertEqual(self.server.requests, [])

        # 2. Interactive TUI (respect_busy_lease=False) is NOT blocked.
        interactive_client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(backend,),
            respect_busy_lease=False,
            pid_alive_fn=lambda pid: pid == 424242,
        )
        self.assertTrue(interactive_client.generate(backend, "<title>", [], 0.9, 16))
        self.assertEqual(len(self.server.requests), 1)

        # 3. Dead/stale PID in busy_lease.json is ignored automatically.
        self.server.requests.clear()
        stale_client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(backend,),
            respect_busy_lease=True,
            pid_alive_fn=lambda _pid: False,
        )
        self.assertTrue(stale_client.generate(backend, "<title>", [], 0.9, 16))
        self.assertEqual(len(self.server.requests), 1)

        # 4. wait_polite_seconds waits until busy_lease.json clears, then runs cleanly.
        self.server.requests.clear()
        waited = []

        def clear_on_sleep(seconds):
            waited.append(seconds)
            if busy.exists():
                busy.unlink()

        wait_client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(backend,),
            wait_polite_seconds=6.0,
            sleep_fn=clear_on_sleep,
            respect_busy_lease=True,
            pid_alive_fn=lambda pid: pid == 424242,
        )
        self.assertTrue(wait_client.generate(backend, "<title>", [], 0.9, 16))
        self.assertEqual(len(waited), 1)
        self.assertEqual(len(self.server.requests), 1)

    def test_framed_turns_seed_voices_and_never_snowball_leading_spaces(self):
        for frame, expected_speakers in (
            ("salon", ("[operator]:", "[counterpart]:")),
            ("adversary", ("[operator]:", "[redteam]:")),
            ("council", ("[operator]:", "[architect]:", "[heretic]:")),
            ("dmt", ("[operator]:", "[psychonaut]:")),
            ("thoth", ("[operator]:", "[logos]:", "Trap:", "Wait:", "Invert:", "Weave:")),
            ("marginalia", ("[operator]:", "[folio]:", "Wait:")),
            ("collider", ("[operator]:", "[savant]:")),
            ("blindseer", ("[operator]:", "[blindseer]:")),
            ("retrospect", ("[operator]:", "[archivist-2036]:")),
        ):
            prefix = app.frame_prefix(frame, self.workspace)
            self.assertNotIn("\u2014", prefix)
            for tag in expected_speakers:
                self.assertIn(tag, prefix)

        dmt_harness = self.harness("salon")
        dmt_harness.command("/DMT")
        self.assertEqual(dmt_harness.session.settings["frame"], "dmt")
        self.assertEqual(dmt_harness.session.settings["temp"], 1.12)
        dmt_harness.command("/frame DMT")
        self.assertEqual(dmt_harness.session.settings["frame"], "dmt")

        for shortcut, expected_temp, expected_tokens in (
            ("thoth", 1.00, 520),
            ("marginalia", 0.92, 520),
            ("collider", 1.00, 480),
            ("blindseer", 0.98, 440),
            ("retrospect", 0.94, 440),
        ):
            dmt_harness.command(f"/{shortcut.upper()}")
            self.assertEqual(dmt_harness.session.settings["frame"], shortcut)
            self.assertEqual(dmt_harness.session.settings["temp"], expected_temp)
            self.assertEqual(app.frame_default_max_tokens(shortcut), expected_tokens)
            self.assertEqual(
                dmt_harness.complete(f"/{shortcut[:4]}", 0), f"/{shortcut} "
            )

        thoth_harness = self.harness("thoth")
        thoth_harness.client = Mock()
        thoth_harness.client.generate.return_value = (
            "naive. Wait: boundary. Invert: dual. Weave: exact."
        )
        thoth_harness.user("invert a non-bijective phase map")
        thoth_turn = thoth_harness.generate()
        self.assertTrue(
            thoth_harness.client.generate.call_args.args[1].endswith("\n[logos]: Trap:")
        )
        self.assertEqual(thoth_harness.client.generate.call_args.args[4], 520)
        self.assertTrue(thoth_turn["text"].startswith("Trap: naive."))

        # macOS libedit readline raises ENOENT/EINVAL on a 0-byte history file.
        empty_history = dmt_harness.session.home / "history"
        empty_history.write_bytes(b"")
        dmt_harness.input = Mock(side_effect=["/quit"])
        dmt_harness.interactive()

        # Verify local-70b-base is registered and local-128b-solo auto-wakes directly (never in auto).
        names = [b.name for b in app.BACKENDS]
        self.assertIn("local-70b-base", names)
        self.assertEqual(app.POLITE_WAKE_KEYS["local-70b-base"], "local-70b-base")
        solo = next(b for b in app.BACKENDS if b.name == "local-128b-solo")
        serve = self._make_executable(
            self.root / ".local/bin/shoggoth-serve", "#!/bin/sh\nexit 0\n"
        )
        wake_calls = []

        def fake_solo_wake(argv, **_kwargs):
            wake_calls.append(argv)
            self.server.responses["/api/extra/version"] = (200, {"version": "1.0"})
            return subprocess.CompletedProcess(argv, 0, "READY\n", "")

        dead_solo = replace(solo, url=self.server.url)
        b_client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(dead_solo,),
            run=fake_solo_wake,
        )
        self.assertFalse(b_client.wake_polite(dead_solo, quiet_yield=True))
        self.assertEqual(wake_calls, [])
        self.assertTrue(b_client.wake_polite(dead_solo, quiet_yield=False))
        self.assertEqual(wake_calls, [[str(serve), "local-128b-solo"]])
        self.assertTrue(b_client.release_solo(dead_solo, restore_resident=True))
        self.assertEqual(
            wake_calls,
            [
                [str(serve), "local-128b-solo"],
                [str(serve), "stop", "5002"],
                [str(serve), "all"],
            ],
        )

        # Verify Remote GPU model-matched swaps verify /api/v1/model and wake via shoggoth-serve.
        win_shoggoth = replace(
            next(b for b in app.BACKENDS if b.name == "remote-24b-base"),
            url=self.server.url,
        )
        self.server.responses["/api/v1/model"] = (
            200,
            {"result": "koboldcpp/Qwen3.8-27B-UD-Q5_K_XL"},
        )
        swap_calls = []

        def fake_win_swap(argv, **_kwargs):
            swap_calls.append(argv)
            self.server.responses["/api/v1/model"] = (
                200,
                {"result": "koboldcpp/Mistral-Small-3.1-24B-Base-2503"},
            )
            return subprocess.CompletedProcess(argv, 0, "READY\n", "")

        w_client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(win_shoggoth,),
            run=fake_win_swap,
        )
        self.assertFalse(w_client.probe(win_shoggoth))
        self.assertTrue(w_client.wake_polite(win_shoggoth, quiet_yield=False))
        self.assertEqual(swap_calls, [[str(serve), "remote-24b-base"]])
        self.assertTrue(w_client.probe(win_shoggoth))

        harness = self.harness("salon")
        harness.client = Mock()
        harness.client.generate.side_effect = ["   first reply  ", "     second reply"]
        harness.user("hello")
        first = harness.generate()
        self.assertEqual(first["text"], "first reply")
        self.assertEqual(first["rendered"], "\n[counterpart]: first reply")
        harness.user("again")
        second = harness.generate()
        self.assertEqual(second["text"], "second reply")
        self.assertEqual(second["rendered"], "\n[counterpart]: second reply")

        # Raw continuations preserve exact leading whitespace.
        raw_harness = self.harness("raw")
        raw_harness.client = Mock()
        raw_harness.client.generate.return_value = "  exact raw"
        raw_harness.user("seed")
        raw_turn = raw_harness.generate()
        self.assertEqual(raw_turn["text"], "  exact raw")
        self.assertEqual(raw_turn["rendered"], "  exact raw")

    def test_raw_and_low_temp_zero_xtc_dry_and_remote_gpu_live_qwen3_guards(self):
        mlx = app.Backend(
            "local-31b-base", self.server.url, "raw", "gemma-4-31b-base-mlx"
        )
        kobold = app.Backend(
            "remote-gpu", self.server.url, "kobold", "Qwen3.8-27B-UD-Q5_K_XL"
        )

        # 1. --frame raw (scrub_dashes=False) and low-temp (<=0.3) zero XTC/DRY.
        mlx_raw = app.Client.payload(
            mlx, "<!doctype html>", [], 0.88, 64, scrub_dashes=False
        )
        self.assertEqual(mlx_raw["xtc_probability"], 0.0)
        self.assertEqual(mlx_raw["repetition_penalty"], 1.08)

        mlx_low = app.Client.payload(mlx, "prompt", ["\n"], 0.2, 64, scrub_dashes=True)
        self.assertEqual(mlx_low["xtc_probability"], 0.0)

        kobold_raw = app.Client.payload(
            kobold, '{"ok":', [], 0.88, 64, scrub_dashes=False
        )
        self.assertEqual(kobold_raw["xtc_probability"], 0.0)
        self.assertEqual(kobold_raw["dry_multiplier"], 0.0)

        kobold_base = app.Backend(
            "remote-24b-base",
            self.server.url,
            "kobold",
            "Mistral-Small-3.1-24B-Base-2503",
        )
        kobold_base_creative = app.Client.payload(
            kobold_base, "seed", ["\n[operator]:"], 0.95, 64, scrub_dashes=True
        )
        self.assertEqual(kobold_base_creative["xtc_probability"], 0.0)

        self.assertEqual(
            app.Harness._clean_stage_slop(
                "*inhalation triggers honeyed circuits spiraling out* Zero is an edge.",
                "dmt",
            ),
            "Zero is an edge.",
        )
        self.assertEqual(
            app.Harness._clean_stage_slop("F = E - T * S + J * M", "thoth"),
            "F = E - T * S + J * M",
        )

        kobold_low = app.Client.payload(
            kobold, "audit", ["\n[operator]:"], 0.1, 64, scrub_dashes=True
        )
        self.assertEqual(kobold_low["xtc_probability"], 0.0)
        self.assertEqual(kobold_low["dry_multiplier"], 0.0)
        self.assertNotIn("<|im_start|>", kobold_low["prompt"])

        # 2. Qwen3 ChatML prompts pre-close <think> without doubling existing </think>.
        chatml = "<|im_start|>user\nReturn JSON<|im_end|>\n<|im_start|>assistant\n"
        qwen_payload = app.Client.payload(
            kobold, chatml, [], 0.1, 64, scrub_dashes=False
        )
        self.assertTrue(
            qwen_payload["prompt"].endswith(
                "<|im_start|>assistant\n<think>\n\n</think>\n"
            )
        )
        self.assertIn("<|im_end|>", qwen_payload["stop_sequence"])
        already_closed = qwen_payload["prompt"]
        re_payload = app.Client.payload(
            kobold, already_closed, [], 0.1, 64, scrub_dashes=False
        )
        self.assertEqual(re_payload["prompt"].count("<think>"), 1)

        # 3. Framed turns on Qwen3 strip leaked leading <think>...</think>.
        self.server.responses["/api/v1/generate"] = (
            200,
            {
                "results": [
                    {"text": "<think>\nscratchpad\n</think>\n\nclean answer\u2014ok"}
                ]
            },
        )
        cleaned = self.client.generate(kobold, "p", ["\n[operator]:"], 0.88, 64)
        self.assertEqual(cleaned, "clean answer,ok")
        self.server.responses.pop("/api/v1/generate", None)

        # 4. Generic remote-gpu reads live /api/v1/model; match_model swaps BEFORE generate() when wrong model is online.
        self.server.responses["/api/extra/version"] = (200, {"version": "1.125.1"})
        self.server.responses["/api/v1/model"] = (
            200,
            {"result": "koboldcpp/Mistral-Small-3.1-24B-Base-2503.i1-Q6_K"},
        )
        dyn_win = app.Backend(
            "remote-gpu", self.server.url, "kobold", "Qwen3.8-27B-UD-Q5_K_XL"
        )
        qwen_swap = app.Backend(
            "remote-27b",
            self.server.url,
            "kobold",
            "Qwen3.8-27B-UD-Q5_K_XL",
            match_model="Qwen3.8-27B",
        )
        serve = self._make_executable(
            self.root / ".local/bin/shoggoth-serve", "#!/bin/sh\nexit 0\n"
        )
        swaps = []

        def fake_swap(argv, **_kwargs):
            swaps.append(argv)
            self.server.responses["/api/v1/model"] = (
                200,
                {"result": "koboldcpp/Qwen3.8-27B-UD-Q5_K_XL"},
            )
            return subprocess.CompletedProcess(argv, 0, "READY\n", "")

        swap_client = app.Client(
            environment={"HOME": str(self.root)},
            backends=(dyn_win, qwen_swap),
            run=fake_swap,
        )
        resolved = swap_client.resolve("remote-gpu")
        self.assertEqual(resolved.model, "Mistral-Small-3.1-24B-Base-2503.i1-Q6_K")
        out = swap_client.generate(qwen_swap, "seed", [], 0.8, 32)
        self.assertTrue(out)
        self.assertEqual(swaps, [[str(serve), "remote-27b"]])

    def test_five_post_chatbot_kiss_modes_and_undo_timescrub(self):
        # 1. Triad: 2-inside sparring + 1-outside Witness Chalkboard across distinct live backends.
        counter_srv = Server()
        self.addCleanup(counter_srv.close)
        witness_srv = Server()
        self.addCleanup(witness_srv.close)
        counter_srv.responses["/api/extra/version"] = (200, {"version": "1.0"})
        witness_srv.responses["/api/extra/version"] = (200, {"version": "1.0"})
        witness_srv.responses["/api/v1/model"] = (
            200,
            {"result": "koboldcpp/Qwen3.8-27B-UD-Q5_K_XL"},
        )
        witness_srv.responses["/api/v1/generate"] = (
            200,
            {
                "results": [
                    {
                        "text": "BEDROCK: dual winding holds phase\nFAULT LINE: boundary gauge choice\nUNASKED: discrete vs continuous limit"
                    }
                ]
            },
        )
        b_base = app.Backend(
            "local-31b-base", self.server.url, "raw", "gemma-4-31b-base-mlx"
        )
        b_counter = app.Backend(
            "local-31b-instruct", counter_srv.url, "kobold", "gemma-4-31b-q8"
        )
        b_witness = app.Backend(
            "remote-gpu", witness_srv.url, "kobold", "Qwen3.8-27B-UD-Q5_K_XL"
        )
        triad_client = app.Client(
            environment={}, backends=(b_base, b_counter, b_witness)
        )
        triad_session = app.Session(self.home, self.workspace, b_base, "thoth")
        self.sessions.append(triad_session)
        out_lines = []
        triad_harness = app.Harness(
            triad_session, triad_client, b_base, hooks=Mock(), output=out_lines.append
        )
        triad_harness.command("/triad invert rank-deficient operator")
        self.assertEqual(triad_session.settings["mode"], "triad")
        self.assertIn("BEDROCK:", triad_session.settings["chalkboard"])
        last_triad = triad_session.turns[triad_session.head]
        self.assertEqual(last_triad["witness_backend"], "remote-gpu")
        self.assertEqual(last_triad["counter_backend"], "local-31b-instruct")
        self.assertEqual(len(last_triad["volleys"]), 3)

        # 2. Slate: O(1) anti-scroll morphing in place + /undo time-scrubbing.
        slate_harness = self.harness("salon")
        slate_harness.client = Mock()
        slate_harness.client.backends = ()
        slate_harness.client.generate.side_effect = [
            "Axiom 1: Flow is conserved.\nAxiom 2: Throat stiffens quadratically.",
            "Axiom 1: Flow is conserved.\nAxiom 2: Bypass bleeds excess momentum.",
        ]
        slate_harness.command("/slate draft two axioms")
        self.assertEqual(slate_harness.session.settings["slate_rev"], 1)
        rev1 = slate_harness.session.settings["slate"]
        slate_harness.user("replace axiom 2 with bypass loop")
        slate_turn2 = slate_harness.generate()
        self.assertEqual(slate_harness.session.settings["slate_rev"], 2)
        self.assertIn("+ Axiom 2: Bypass bleeds excess momentum.", slate_turn2["text"])
        # Prompt for rev 2 must contain ONLY rev 1 slate + whisper, never earlier user seed ("draft two axioms").
        rev2_prompt = slate_harness.client.generate.call_args_list[1].args[1]
        self.assertNotIn("draft two axioms", rev2_prompt)
        # /undo rewinds Slate back to rev 1, and rewinding past rev 1 clears Slate cleanly.
        slate_harness.command("/undo")
        slate_harness.command("/undo")
        self.assertEqual(slate_harness.session.settings["slate_rev"], 1)
        self.assertEqual(slate_harness.session.settings["slate"], rev1)
        slate_harness.command("/undo")
        slate_harness.command("/undo")
        self.assertEqual(slate_harness.session.settings["slate_rev"], 0)
        self.assertEqual(slate_harness.session.settings["slate"], "")

        # 3. Geiger: Space=hot, m=mutate (bumps temp), custom splice, u=undo, q=done.
        geiger_harness = self.harness(
            "salon", choices=("m", " ", "manual vector.", "u", " ", "q")
        )
        geiger_harness.client = Mock()
        geiger_harness.client.backends = ()
        geiger_harness.client.generate.side_effect = [
            "Boring first sentence. Trailing extra.",
            "Sharp mutated opener! Second ignored.",
            "After opener preview.",
            "After splice preview.",
            "Final locked closer.",
            "Unused next preview.",
        ]
        geiger_harness.command("/geiger start surfing")
        geiger_turn = geiger_harness.session.turns[geiger_harness.session.head]
        self.assertEqual(
            geiger_turn["steps"],
            ["Sharp mutated opener!", "Final locked closer."],
        )
        # Mutation call bumped temperature above 0.95.
        self.assertGreater(
            geiger_harness.client.generate.call_args_list[1].args[3], 0.95
        )

        # 4. Ratchet: constant-size N-rung wild Loom -> Witness compression loop.
        ratchet_harness = self.harness("thoth")
        ratchet_harness.client = Mock()
        ratchet_harness.client.backends = ()
        ratchet_harness.client.generate.side_effect = [
            "wild1-a",
            "wild1-b",
            "wild1-c",
            "Crystal Rung 1: boundary holonomy stores lost phase.",
            "wild2-a",
            "wild2-b",
            "wild2-c",
            "Crystal Rung 2: dual commutator closes exact inverse.",
        ]
        ratchet_harness.command("/ratchet 2 initial messy hunch")
        self.assertEqual(ratchet_harness.session.settings["ratchet_steps"], 2)
        self.assertEqual(
            ratchet_harness.session.settings["crystal"],
            "Crystal Rung 2: dual commutator closes exact inverse.",
        )
        # Rung 2 expansion prompts must NOT carry Rung 1's discarded wild branches.
        rung2_expand_prompt = ratchet_harness.client.generate.call_args_list[4].args[1]
        self.assertNotIn("wild1-a", rung2_expand_prompt)
        self.assertIn("Crystal Rung 1", rung2_expand_prompt)

        # 5. Socratic: silent Spec Crystal + FORK/PROBE binary scalpel, plus CLI --mode JSON envelope.
        soc_harness = self.harness("salon")
        soc_harness.client = Mock()
        soc_harness.client.backends = ()
        soc_harness.client.generate.side_effect = [
            "- Information lives on the boundary.",
            "[A] additive merge vs [B] destructive interference\nPROBE: Merge two identical regions; does rank double or stay 1?",
        ]
        soc_harness.command("/socratic information hides on the boundary")
        soc_turn = soc_harness.session.turns[soc_harness.session.head]
        self.assertIn("- Information lives on the boundary.", soc_turn["crystal"])
        self.assertIn("FORK:", soc_turn["probe"])
        soc_harness.command("/board")
        self.assertTrue(
            any("SPEC CRYSTAL" in line for line in soc_harness.output_lines)
        )

        self.server.responses["/v1/models"] = (200, {"data": [{"id": "fixture-model"}]})
        cli_geiger = self.cli(
            "--backend",
            self.server.url,
            "--mode",
            "geiger",
            "--no-hooks",
            "--json",
            "--once",
            "seed",
        )
        self.assertEqual(cli_geiger.returncode, 0, cli_geiger.stderr)
        env_json = json.loads(cli_geiger.stdout)
        self.assertEqual(env_json["mode"], "geiger")
        self.assertEqual(len(env_json["steps"]), 1)

        # 6. Selection guide covers every mode, frame, and backend with tok/s + RAM specs.
        for b in app.BACKENDS:
            self.assertIn(b.name, app.BACKEND_SPECS)
            self.assertTrue("tok/s" in app.BACKEND_SPECS[b.name][0] or app.BACKEND_SPECS[b.name][0] == "server-dependent")
        for m in app.MODES:
            self.assertIn(m, app.MODE_GUIDES)
        for f in app.FRAMES:
            self.assertIn(f, app.FRAME_GUIDES)
        guide_harness = self.harness("salon")
        guide_harness.command("/guide")
        guide_text = "\n".join(guide_harness.output_lines)
        self.assertIn("HOLY SHOGGOTH SELECTION GUIDE", guide_text)
        self.assertIn("server-dependent", guide_text)
        self.assertIn("Remote server", guide_text)
        cli_guide = self.cli("--guide")
        self.assertEqual(cli_guide.returncode, 0, cli_guide.stderr)
        self.assertIn("MODEL ENGINES", cli_guide.stdout)

    def test_pty_raw_line_editor_absorbs_csiu_osc11_focus_paste_completion_and_history(
        self,
    ):
        import pty
        import select

        child_code = f"""
import importlib.util, json, sys, tempfile
spec = importlib.util.spec_from_file_location("hs", {str(SCRIPT)!r})
hs = importlib.util.module_from_spec(spec)
sys.modules["hs"] = hs
spec.loader.exec_module(hs)

with tempfile.TemporaryDirectory() as td:
    b = hs.BACKENDS[0]
    sess = hs.Session(td, td, b, "collider")
    h = hs.Harness(sess, hs.Client(environment={{}}), b)
    r1 = h._read_interactive_input("[p1]: ", history_entries=["prior axiom"])
    r2 = h._read_interactive_input("[p2]: ", history_entries=["prior axiom", r1])
    r3 = h._read_interactive_input("[p3]: ", history_entries=["prior axiom", r1, r2])
    r4 = h._read_interactive_input("[p4]: ", history_entries=["prior axiom"])
    g1 = h._read_geiger_action()
    sys.stdout.write("\\nRESULT_JSON:" + json.dumps([r1, r2, r3, r4, list(g1)]) + "\\n")
    sys.stdout.flush()
    sess.close()
"""
        master, slave = pty.openpty()
        os.set_blocking(master, False)
        proc = subprocess.Popen(
            [sys.executable, "-c", child_code],
            stdin=slave,
            stdout=slave,
            stderr=slave,
            close_fds=True,
        )
        os.close(slave)
        captured = bytearray()

        def drain_until(marker, timeout=4.0):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if marker in captured:
                    return True
                if select.select([master], [], [], 0.05)[0]:
                    try:
                        chunk = os.read(master, 65536)
                        if chunk:
                            captured.extend(chunk)
                    except OSError:
                        break
            return marker in captured

        try:
            # 1. OSC-11 reply + focus in/out + stray ST + CSI-u Shift+a + Kitty key-release + CSI-u backspace + text
            self.assertTrue(drain_until(b"[p1]: "))
            os.write(
                master,
                b"\x1b]11;rgb:1c1c/1e1e/2626\x1b\\"
                b"\x1b[I\x1b[O\x1b\\"
                b"\x1b[97;2u\x1b[97;2:3u"
                b"x\x1b[127;1u"
                b"ware\r",
            )
            # 2. Multi-line bracketed paste without leaking 00~ / 01~
            self.assertTrue(drain_until(b"[p2]: "))
            os.write(master, b"\x1b[200~alpha line\nbeta line\x1b[201~\r")
            # 3. Slash-command Tab completion
            self.assertTrue(drain_until(b"[p3]: "))
            os.write(master, b"/gui\t\r")
            # 4. Up-arrow history recall
            self.assertTrue(drain_until(b"[p4]: "))
            os.write(master, b"\x1b[A\r")
            # 5. Geiger raw key reader must ignore OSC-11, focus, and Kitty key-release before CSI-u Space
            self.assertTrue(drain_until(b"q=done] "))
            os.write(
                master,
                b"\x1b]11;rgb:0000/0000/0000\x1b\\\x1b[I\x1b[113;1:3u\x1b[32;1u",
            )
            self.assertTrue(drain_until(b"RESULT_JSON:"))
            deadline = time.monotonic() + 3.0
            while proc.poll() is None and time.monotonic() < deadline:
                if select.select([master], [], [], 0.05)[0]:
                    try:
                        chunk = os.read(master, 65536)
                        if chunk:
                            captured.extend(chunk)
                    except OSError:
                        break
            self.assertEqual(proc.wait(timeout=2), 0)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            os.close(master)

        raw_out = captured.decode("utf-8", errors="replace")
        json_line = [line for line in raw_out.splitlines() if "RESULT_JSON:" in line][
            -1
        ]
        parsed = json.loads(json_line.split("RESULT_JSON:", 1)[1])
        self.assertEqual(
            parsed,
            [
                "Aware",
                "alpha line\nbeta line",
                "/guide ",
                "prior axiom",
                ["hot", ""],
            ],
        )

    def test_slate_and_socratic_preserve_pure_base_engine_resolve_choices_and_scrub_placeholders(
        self,
    ):
        witness_srv = Server()
        self.addCleanup(witness_srv.close)
        self.server.responses["/v1/models"] = (
            200,
            {"data": [{"id": "gemma-4-31b-base-mlx"}]},
        )
        witness_srv.responses["/api/v1/model"] = (
            200,
            {"result": "Qwen3.8-27B-UD-Q5_K_XL"},
        )
        b_base = app.Backend(
            "local-31b-base", self.server.url, "raw", "gemma-4-31b-base-mlx"
        )
        b_witness = app.Backend(
            "remote-gpu", witness_srv.url, "kobold", "Qwen3.8-27B-UD-Q5_K_XL"
        )
        cat_client = app.Client(environment={}, backends=(b_base, b_witness))

        # 1. Living Slate on Pure Base must generate directly on b_base with DMT frame_prefix (never hijacking to remote-gpu).
        self.server.responses["/v1/completions"] = (
            200,
            {
                "choices": [
                    {
                        "text": "# THESIS: NONLOCAL RESONANCE\n- Boundary standing waves couple distant nodes.",
                        "finish_reason": "stop",
                    }
                ]
            },
        )
        slate_sess = app.Session(self.home, self.workspace, b_base, "dmt")
        self.sessions.append(slate_sess)
        slate_out = []
        slate_h = app.Harness(
            slate_sess, cat_client, b_base, hooks=Mock(), output=slate_out.append
        )
        slate_h.command("/slate awareness is non-local")
        base_posts = [r for r in self.server.requests if r[0] == "POST"]
        witness_posts = [r for r in witness_srv.requests if r[0] == "POST"]
        self.assertEqual(len(base_posts), 1)
        self.assertEqual(len(witness_posts), 0)
        self.assertIn("Ontological Foundry", base_posts[0][2]["prompt"])
        self.assertIn("NONLOCAL RESONANCE", slate_sess.settings["slate"])

        # 2. Shorthand A/B resolution handles [A]/[B] and (a)/(b) without hijacking normal 'A ...' sentences.
        prev_fork = "FORK: (a) Topological holonomy transport vs (b) Spectral eigenmode coupling\nPROBE: Perturb defect loop."
        self.assertIn(
            "Chose [A] Topological holonomy transport",
            app.Harness._resolve_socratic_choice("a", prev_fork),
        )
        self.assertIn(
            "Chose [B] Spectral eigenmode coupling",
            app.Harness._resolve_socratic_choice("[B] under low damping", prev_fork),
        )
        self.assertEqual(
            app.Harness._resolve_socratic_choice("A local sensor saturates", prev_fork),
            "A local sensor saturates",
        )
        self.assertTrue(
            app.Harness._has_placeholder_slop(
                "FORK: [A] <distinct mechanism A> vs [B] <distinct mechanism B>"
            )
        )
        self.assertTrue(
            app.Harness._has_placeholder_slop(
                "FORK: [A] awareness is non-local vs [B] awareness is non-local"
            )
        )

        # 3. Catalogue Pure Base Socratic deduplicates redundant Crystal bullets, uses native speaker prompt on b_base,
        # normalizes (a)/(b) to [A]/[B], strips inline '===', and restores last_probe on /undo.
        soc_sess = app.Session(self.home, self.workspace, b_base, "collider")
        self.sessions.append(soc_sess)
        soc_h = app.Harness(
            soc_sess, cat_client, b_base, hooks=Mock(), output=[].append
        )
        soc_h.client = Mock()
        soc_h.client.backends = (b_base, b_witness)
        soc_h.client.probe.return_value = True
        soc_h.client._with_live_kobold_model.side_effect = lambda b: b
        soc_h.client.generate.side_effect = [
            "- Awareness is non-local\n- awareness is   non-local\n",
            "Mechanism 1 uses gauge holonomy; mechanism 2 uses critical spin-glass synchronization.",
            "FORK: (a) Non-abelian gauge holonomy vs (b) Critical spin-glass synchronization\nPROBE: Partition boundary flux and check quantized jump. === SOCRATIC ===",
            "- Awareness is non-local\n- Non-abelian gauge holonomy governs phase lock",
            "Next mechanism pair.",
            "FORK: [A] Chern-Simons level k=2 vs [B] Fractional Hall edge modes\nPROBE: Measure Hall conductance plateau.",
        ]
        soc_h.command("/socratic awareness is non-local")
        self.assertEqual(soc_sess.settings["crystal"], "- Awareness is non-local")
        self.assertIn(
            "FORK: [A] Non-abelian gauge holonomy vs [B] Critical spin-glass synchronization",
            soc_sess.settings["last_probe"],
        )
        self.assertNotIn("===", soc_sess.settings["last_probe"])
        # Call 2 (index 1) went to Pure Base b_base using native #isomorphism-collider [savant]: continuation.
        base_call_backend, base_call_prompt = soc_h.client.generate.call_args_list[
            1
        ].args[:2]
        self.assertEqual(base_call_backend.name, "local-31b-base")
        self.assertIn("#isomorphism-collider", base_call_prompt)
        self.assertTrue(base_call_prompt.endswith("[savant]:"))

        first_probe = soc_sess.settings["last_probe"]
        soc_h.user("A")
        soc_h.generate()
        # Witness material on Turn 2 received expanded 'Chose [A] Non-abelian gauge holonomy'
        turn2_witness_prompt = soc_h.client.generate.call_args_list[3].args[1]
        self.assertIn("Chose [A] Non-abelian gauge holonomy", turn2_witness_prompt)
        soc_h.command("/undo")
        soc_h.command("/undo")
        self.assertEqual(soc_sess.settings["last_probe"], first_probe)
        self.assertEqual(soc_sess.settings["crystal"], "- Awareness is non-local")

    def test_pty_multirow_softwrap_screen_grid_and_csiu_modifiers(self):
        import fcntl
        import pty
        import re
        import select
        import struct
        import termios

        def emulate_vt100(stream_text, cols=40, rows=20):
            grid = [[" "] * cols for _ in range(rows)]
            r = c = 0
            pending_wrap = False
            i = 0
            n = len(stream_text)

            def scroll_up():
                grid.pop(0)
                grid.append([" "] * cols)

            while i < n:
                ch = stream_text[i]
                if ch == "\x1b":
                    if i + 1 < n and stream_text[i + 1] == "[":
                        m = re.match(r"\x1b\[([?0-9;:]*)([A-Za-z~])", stream_text[i:])
                        if m:
                            params, final = m.group(1), m.group(2)
                            i += len(m.group(0))
                            if params.startswith("?"):
                                continue
                            num = int(params) if params.isdigit() else 1
                            if final == "A":
                                pending_wrap = False
                                r = max(0, r - max(1, num))
                            elif final == "B":
                                pending_wrap = False
                                r = min(rows - 1, r + max(1, num))
                            elif final == "C":
                                pending_wrap = False
                                c = min(cols - 1, c + max(1, num))
                            elif final == "D":
                                pending_wrap = False
                                c = max(0, c - max(1, num))
                            elif final == "H":
                                pending_wrap = False
                                r = c = 0
                            elif final == "J":
                                pending_wrap = False
                                if params in ("", "0"):
                                    for cc in range(c, cols):
                                        grid[r][cc] = " "
                                    for rr in range(r + 1, rows):
                                        grid[rr] = [" "] * cols
                                elif params == "2":
                                    for rr in range(rows):
                                        grid[rr] = [" "] * cols
                            elif final == "K":
                                pending_wrap = False
                                if params == "2":
                                    grid[r] = [" "] * cols
                            continue
                    i += 1
                    continue
                if ch == "\r":
                    c = 0
                    pending_wrap = False
                elif ch == "\n":
                    pending_wrap = False
                    if r + 1 >= rows:
                        scroll_up()
                    else:
                        r += 1
                elif ord(ch) >= 32:
                    if pending_wrap:
                        c = 0
                        pending_wrap = False
                        if r + 1 >= rows:
                            scroll_up()
                        else:
                            r += 1
                    grid[r][c] = ch
                    if c + 1 >= cols:
                        pending_wrap = True
                    else:
                        c += 1
                i += 1
            # A space in the final column is content when the next row soft-wraps.
            # Trimming each row would erase that space from the reconstructed screen.
            return ["".join(row) for row in grid]

        child_code = f"""
import importlib.util, json, sys, tempfile
spec = importlib.util.spec_from_file_location("hs", {str(SCRIPT)!r})
hs = importlib.util.module_from_spec(spec)
sys.modules["hs"] = hs
spec.loader.exec_module(hs)

with tempfile.TemporaryDirectory() as td:
    b = hs.BACKENDS[0]
    sess = hs.Session(td, td, b, "salon")
    h = hs.Harness(sess, hs.Client(environment={{}}), b)
    sys.stdout.write("HEADER_LINE_INTACT\\r\\n")
    sys.stdout.flush()
    r1 = h._read_interactive_input("[operator]: ")
    sys.stdout.write("AFTER_R1\\r\\n")
    sys.stdout.flush()
    r2 = h._read_interactive_input("[operator]: ")
    sys.stdout.write("\\nWRAP_JSON:" + json.dumps([r1, r2]) + "\\n")
    sys.stdout.flush()
    sess.close()
"""
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 20, 40, 0, 0))
        os.set_blocking(master, False)
        proc = subprocess.Popen(
            [sys.executable, "-c", child_code],
            stdin=slave,
            stdout=slave,
            stderr=slave,
            close_fds=True,
        )
        os.close(slave)
        captured = bytearray()

        def drain_until(marker, timeout=4.0):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if marker in captured:
                    return True
                if select.select([master], [], [], 0.04)[0]:
                    try:
                        chunk = os.read(master, 65536)
                        if chunk:
                            captured.extend(chunk)
                    except OSError:
                        break
            return marker in captured

        try:
            self.assertTrue(drain_until(b"[operator]: "))
            # Type 95 chars character-by-character across two 40-col wrap boundaries (3 rows total),
            # then CSI-u Ctrl+A (\x1b[97;5u), prepend 'Note: ', CSI-u Ctrl+E (\x1b[101;5u),
            # CSI-u Ctrl+W (\x1b[119;5u) to drop 'dropme', Kitty bare Shift PUA (\x1b[57441;2u, ignored),
            # Kitty shifted '?' (\x1b[47:63;2u) + shifted '!' (\x1b[49;2u), Cmd+Left (\x1b[1;9D) back to row 0, and Enter!
            msg = "The appendix trains gut immunity across microbial biofilms to calibrate tolerance dropme"
            for ch in msg:
                os.write(master, ch.encode("utf-8"))
            os.write(
                master,
                b"\x1b[97;5uNote: "
                b"\x1b[101;5u\x1b[119;5u"
                b"\x1b[57441;2u\x1b[47:63;2u\x1b[49;2u"
                b"\x1b[1;9D\r",
            )
            self.assertTrue(drain_until(b"AFTER_R1"))
            # Wait for the second prompt's raw-mode bracketed-paste activation after AFTER_R1
            deadline_p2 = time.monotonic() + 3.0
            while time.monotonic() < deadline_p2:
                after_split = bytes(captured).split(b"AFTER_R1", 1)
                if len(after_split) == 2 and b"[operator]: " in after_split[1]:
                    break
                if select.select([master], [], [], 0.04)[0]:
                    try:
                        chunk = os.read(master, 65536)
                        if chunk:
                            captured.extend(chunk)
                    except OSError:
                        break
            r1_screen_bytes = bytes(captured).split(b"AFTER_R1", 1)[0]
            self.assertIn(b"[operator]: ", bytes(captured).split(b"AFTER_R1", 1)[1])

            # Turn 2: type 60 chars (2 rows), backspace 45 chars back to row 0, then Cmd+Backspace (\x1b[127;9u) to clear line and type 'clean'.
            os.write(master, b"x" * 60 + b"\x7f" * 45 + b"\x1b[127;9uclean\r")
            self.assertTrue(drain_until(b"WRAP_JSON:"))
            deadline = time.monotonic() + 3.0
            while proc.poll() is None and time.monotonic() < deadline:
                if select.select([master], [], [], 0.04)[0]:
                    try:
                        chunk = os.read(master, 65536)
                        if chunk:
                            captured.extend(chunk)
                    except OSError:
                        break
            self.assertEqual(proc.wait(timeout=2), 0)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            os.close(master)

        full_out = captured.decode("utf-8", errors="replace")
        json_line = [ln for ln in full_out.splitlines() if "WRAP_JSON:" in ln][-1]
        r1, r2 = json.loads(json_line.split("WRAP_JSON:", 1)[1])
        self.assertEqual(
            r1,
            "Note: The appendix trains gut immunity across microbial biofilms to calibrate tolerance ?!",
        )
        self.assertEqual(r2, "clean")

        screen_lines = [
            ln
            for ln in emulate_vt100(
                r1_screen_bytes.decode("utf-8", errors="replace"), cols=40, rows=20
            )
            if ln.strip()
        ]
        # Header above prompt must stay intact, and '[operator]:' must appear ONCE (never stamped per keystroke).
        self.assertEqual(screen_lines[0].rstrip(), "HEADER_LINE_INTACT")
        operator_rows = [ln for ln in screen_lines if "[operator]:" in ln]
        self.assertEqual(len(operator_rows), 1, f"Duplicate prompt rows: {screen_lines}")
        joined_screen = "".join(screen_lines[1:])
        self.assertIn(
            "[operator]: Note: The appendix trains gut immunity across microbial biofilms to calibrate tolerance ?!",
            joined_screen,
        )


if __name__ == "__main__":
    unittest.main()
