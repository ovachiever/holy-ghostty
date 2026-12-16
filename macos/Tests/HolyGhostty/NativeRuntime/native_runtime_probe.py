#!/usr/bin/env python3
"""Bounded native capability inspection, not a managed-conversation proof.

This seam never creates a provider session, starts a model turn, authenticates,
approves a callback, or attaches to an existing process. Receipts distinguish
CLI declarations and executed protocol initialization from unverified behavior.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import selectors
import shutil
import subprocess
import tempfile
import time


class ProbeError(RuntimeError):
    pass


def optional_binary(name, environment=None, home=None):
    """Find an optional native tool without launching it or reading credentials."""
    environment = os.environ if environment is None else environment
    explicit = environment.get("HOLY_TEST_" + name.upper().replace("-", "_"), "").strip()
    if explicit:
        candidate = Path(explicit).expanduser()
        return str(candidate.resolve()) if candidate.is_file() and os.access(candidate, os.X_OK) else None
    found = shutil.which(name, path=environment.get("PATH", ""))
    if found:
        return str(Path(found).resolve())
    candidate = (Path.home() if home is None else Path(home)) / ".local/bin" / name
    return str(candidate.resolve()) if candidate.is_file() and os.access(candidate, os.X_OK) else None


def isolated_environment(root):
    """An allowlist, not a denylist of known credentials/session identities."""
    root = Path(root).resolve()
    directories = {
        "HOME": root / "home", "CFFIXED_USER_HOME": root / "home",
        "CODEX_HOME": root / "home/.codex",
        "CLAUDE_CONFIG_DIR": root / "home/.claude",
        "XDG_CONFIG_HOME": root / "home/.config",
        "XDG_CACHE_HOME": root / "home/.cache",
        "XDG_STATE_HOME": root / "home/.local/state",
        "AGENT_DO_HOME": root / "home/.agent-do", "TMPDIR": root / "tmp",
    }
    for directory in directories.values():
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    return {**{key: str(value) for key, value in directories.items()},
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8", "TERM": "dumb"}


class OwnedRPC:
    """One disposable child, bounded reads, no callback execution or retries."""

    def __init__(self, argv, root, environment, timeout=10, byte_limit=262144):
        self.process = subprocess.Popen(argv, cwd=root, env=environment,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, start_new_session=True)
        self.selector = selectors.DefaultSelector()
        for stream in (self.process.stdout, self.process.stderr):
            os.set_blocking(stream.fileno(), False)
            self.selector.register(stream, selectors.EVENT_READ)
        self.timeout = timeout
        self.byte_limit = byte_limit
        self.total_bytes = 0
        self.buffer = b""
        self.notifications = []
        self.next_id = 0
        self.stopped = False

    def request(self, method, params, *, acp=False):
        # Discovery must not grow into an accidental live workload. Extending
        # this list requires a separate owned-fixture execution phase.
        if method not in {"initialize", "config/read", "mcpServerStatus/list"}:
            raise ProbeError("discovery forbids session creation, turns and mutations")
        self.next_id += 1
        message = {"id": self.next_id, "method": method, "params": params}
        if acp:
            message["jsonrpc"] = "2.0"
        self.process.stdin.write(json.dumps(message).encode() + b"\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + self.timeout
        while True:
            while b"\n" in self.buffer:
                line, self.buffer = self.buffer.split(b"\n", 1)
                try:
                    response = json.loads(line)
                except (ValueError, UnicodeError) as error:
                    raise ProbeError("invalid JSON on protocol stdout") from error
                if not isinstance(response, dict):
                    raise ProbeError("protocol frame is not an object")
                if "method" in response:
                    if "id" in response:
                        raise ProbeError("unexpected server callback; no effect executed")
                    self.notifications.append(response)
                    continue
                if type(response.get("id")) is not int or response["id"] != self.next_id:
                    raise ProbeError("response does not match the outstanding request")
                if ("result" in response) == ("error" in response):
                    raise ProbeError("response must contain exactly one result or error")
                return response
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ProbeError("native protocol response timed out")
            ready = self.selector.select(remaining)
            for key, _ in ready:
                chunk = os.read(key.fileobj.fileno(), 65536)
                if not chunk:
                    self.selector.unregister(key.fileobj)
                    if key.fileobj is self.process.stdout:
                        raise ProbeError("native protocol stdout closed before response")
                    continue
                self.total_bytes += len(chunk)
                if self.total_bytes > self.byte_limit:
                    raise ProbeError("native protocol output exceeded byte limit")
                if key.fileobj is self.process.stdout:
                    self.buffer += chunk

    def initialized(self):
        self.process.stdin.write(b'{"method":"initialized","params":{}}\n')
        self.process.stdin.flush()

    def close(self):
        # Popen retains the owned child's identity until wait/reap. No search
        # by process name, no operator process, no shared daemon shutdown.
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait(timeout=3)
        for stream in (self.process.stdin, self.process.stdout, self.process.stderr):
            stream.close()
        self.selector.close()
        self.stopped = True


def command(argv, root, environment):
    result = subprocess.run(argv, cwd=root, env=environment, capture_output=True,
                            timeout=15, check=False)
    return {"argv": argv, "exit_code": result.returncode,
            "stdout": result.stdout.decode(errors="replace"),
            "stderr": result.stderr.decode(errors="replace")}


def inspect(runtime, binary):
    binary = str(Path(binary).resolve(strict=True))
    with tempfile.TemporaryDirectory(prefix="holy-native-probe-") as temporary:
        root = Path(temporary).resolve()
        # Fixture data must not discover any real ancestor's Manna/Coord board.
        if any((parent / ".git").exists() or (parent / ".manna").exists()
               for parent in (root, *root.parents)):
            raise ProbeError("fixture directory is inside a repository/board ancestor")
        environment = isolated_environment(root)
        evidence = {"runtime": runtime, "binary": binary,
                    "entrypoint_sha256": hashlib.sha256(Path(binary).read_bytes()).hexdigest(),
                    "version": command([binary, "--version"], root, environment),
                    "help": command([binary, "--help"], root, environment),
                    "evidence_class": "native_capability_inspection",
                    "managed_conversation_acceptance": False,
                    "sessions_created": 0, "model_turns_started": 0,
                    "fixture_root": str(root), "environment_keys": sorted(environment),
                    "unverified": ["signed_in_no_mcp", "same_conversation_terminal",
                                   "durable_holy_roster", "idle_correction_return_journey",
                                   "tool_callback_survives_ui_disconnect",
                                   "permission_and_question", "exact_session_reconnect",
                                   "owned_session_stop", "existing_terminal_adoption"]}
        if evidence["version"]["exit_code"] or evidence["help"]["exit_code"]:
            raise ProbeError("native CLI version/help inspection failed")
        if runtime == "claude":
            # Streaming initialize itself sets up a conversation. Defer it to
            # the coordinated signed-in fixture phase, never imply it ran here.
            evidence["protocol"] = {"executed": False,
                                    "reason": "requires owned signed-in conversation fixture"}
            return evidence
        if runtime == "codex":
            argv = [binary, "-c", "check_for_update_on_startup=false", "app-server", "--stdio"]
            params = {"clientInfo": {"name": "holy-native-probe", "version": "1"},
                      "capabilities": {"experimentalApi": True}}
        else:
            argv = [binary, "acp", "--stdio", "--disable-telemetry",
                    "--include-default-customizations=false", "--gemini-dir", str(root / "home/.gemini"),
                    "--app-data-dir", str(root / "home/.gemini/antigravity-cli"),
                    "--log-file", str(root / "acp.log")]
            params = {"protocolVersion": 1, "clientCapabilities": {},
                      "clientInfo": {"name": "holy-native-probe", "version": "1"}}
        evidence["protocol"] = {"executed": True, "argv": argv, "responses": []}
        rpc = OwnedRPC(argv, root, environment)
        evidence["protocol"]["owned_pid"] = rpc.process.pid
        try:
            response = rpc.request("initialize", params, acp=runtime == "antigravity")
            evidence["protocol"]["responses"].append(response)
            if "error" in response:
                raise ProbeError("native initialization returned a protocol error")
            if runtime == "codex":
                rpc.initialized()
                evidence["protocol"]["responses"].append(
                    rpc.request("mcpServerStatus/list", {"limit": 100}))
        except (ProbeError, OSError) as error:
            evidence["protocol"]["failure"] = str(error)
        finally:
            rpc.close()
            evidence["protocol"]["child_reaped"] = rpc.stopped
            evidence["protocol"]["exit_code"] = rpc.process.returncode
        return evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", choices=["codex", "claude", "antigravity"])
    parser.add_argument("--binary", required=True)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    # Refuse overwriting evidence, including when native inspection fails.
    with args.output.open("x") as stream:
        evidence = inspect(args.runtime, args.binary)
        json.dump(evidence, stream, indent=2)
        stream.write("\n")
    return 1 if evidence["protocol"].get("failure") else 0


if __name__ == "__main__":
    raise SystemExit(main())
