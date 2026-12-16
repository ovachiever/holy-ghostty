#!/usr/bin/env python3
"""Explicitly invoked, bounded signed-in fixtures. Never part of unit tests.

Only subscription auth is staged. No live configuration, plugins, history, or
API keys are copied. Temporary provider state is removed even on failure.
"""
import argparse
import contextlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

from native_runtime_probe import ProbeError, isolated_environment


@contextlib.contextmanager
def signed_fixture(runtime, source_home):
    with tempfile.TemporaryDirectory(prefix="holy-signed-native-") as temporary:
        root = Path(temporary).resolve()
        if any((p / ".git").exists() or (p / ".manna").exists()
               for p in (root, *root.parents)):
            raise ProbeError("fixture has a repository or board ancestor")
        environment = isolated_environment(root)
        environment["TERM"] = "xterm-256color"
        source_home = Path(source_home)
        keychains = None
        if runtime == "codex":
            data = json.loads((source_home / ".codex/auth.json").read_text())
            if not data.get("tokens"):
                raise ProbeError("subscription tokens unavailable")
            data = {k: data[k] for k in ("tokens", "auth_mode", "last_refresh") if k in data}
            target = Path(environment["CODEX_HOME"]) / "auth.json"
        elif runtime == "claude":
            # macOS's native credential store is authoritative. The fallback
            # file may contain an expired/login-ended tombstone.
            result = subprocess.run(["/usr/bin/security", "find-generic-password",
                                     "-s", "Claude Code-credentials", "-w"],
                                    capture_output=True, timeout=15, check=False)
            if result.returncode:
                raise ProbeError("native Claude Keychain read unavailable")
            data = json.loads(result.stdout)
            if not data.get("claudeAiOauth"):
                raise ProbeError("subscription tokens unavailable")
            if data["claudeAiOauth"].get("expiresAt", 0) <= time.time() * 1000:
                raise ProbeError("subscription access token expired; fixture must not refresh live login")
            data = {"claudeAiOauth": data["claudeAiOauth"]}
            target = Path(environment["CLAUDE_CONFIG_DIR"]) / ".credentials.json"
        elif runtime == "antigravity":
            # Security.framework resolves login keychains relative to HOME.
            # Expose native lookup only; never copy live .gemini state.
            keychains = root / "home/Library/Keychains"
            keychains.parent.mkdir(parents=True, exist_ok=True)
            keychains.symlink_to(source_home / "Library/Keychains", target_is_directory=True)
            data = None
        else:
            raise ProbeError("unsupported signed fixture runtime")
        if data is not None:
            with target.open("x") as stream:
                os.chmod(target, 0o600)
                json.dump(data, stream)
            del data
        try:
            yield root, environment
        finally:
            if keychains is not None:
                keychains.unlink(missing_ok=True)
            if runtime in {"codex", "claude"}:
                target.unlink(missing_ok=True)


def readiness(runtime, binary, source_home):
    evidence = {"runtime": runtime, "model_turns_started": 0,
                "managed_conversation_acceptance": False}
    with signed_fixture(runtime, source_home) as (root, environment):
        evidence["fixture_root"] = str(root)
        if runtime == "antigravity":
            # Directory flags are ACP-only in 1.5.21. The ordinary interactive
            # CLI resolves both trees beneath the isolated HOME.
            argv = [binary, "models"]
        elif runtime == "claude":
            argv = [binary, "auth", "status"]
        else:
            argv = [binary, "login", "status"]
        result = subprocess.run(argv, cwd=root, env=environment, capture_output=True,
                                timeout=30, check=False)
        evidence.update(exit_code=result.returncode,
                        stdout=result.stdout.decode(errors="replace"),
                        stderr=result.stderr.decode(errors="replace"))
    evidence["temporary_state_removed"] = not Path(evidence["fixture_root"]).exists()
    return evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", choices=["codex", "claude", "antigravity"])
    parser.add_argument("--binary", required=True)
    parser.add_argument("--source-home", required=True)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    with args.output.open("x") as stream:
        result = readiness(args.runtime, args.binary, args.source_home)
        json.dump(result, stream, indent=2)
        stream.write("\n")
    return int(result["exit_code"] != 0)


if __name__ == "__main__":
    raise SystemExit(main())
