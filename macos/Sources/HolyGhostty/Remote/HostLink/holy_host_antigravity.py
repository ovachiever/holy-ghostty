"""Antigravity launch admission on the execution host, shared by local and Host Link creation.

No login, configuration writes, model turn, alternate identity or MCP connection.
The final exec retains the pane process and native hooks bind the conversation.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys


class AntigravityLaunchError(Exception):
    def __init__(self, code, detail):
        self.code, self.detail = code, detail
        super().__init__(detail)


def agy_refuse(code, detail):
    raise AntigravityLaunchError(code, detail)


def agy_json(path, optional=False, allow_empty=False):
    if optional and not path.exists() and not path.is_symlink():
        return {}
    try:
        text = path.read_text(encoding="utf-8-sig")
        if allow_empty and not text.strip():
            return {}
        value = json.loads(text)
        if not isinstance(value, dict):
            raise ValueError()
        return value
    except (OSError, ValueError):
        agy_refuse(
            "configuration_unreadable",
            "Cannot verify Antigravity configuration: " + str(path),
        )


def agy_run(argv, environment, directory, timeout=8):
    try:
        return subprocess.run(
            argv,
            cwd=directory,
            env=environment,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        agy_refuse(
            "probe_unavailable",
            "Antigravity readiness did not complete on this host. No agent was started.",
        )


def agy_contract(environment):
    home = Path(environment.get("AGENT_DO_HOME", str(Path.home() / ".agent-do")))
    try:
        root = Path((home / "install-path").read_text().strip())
    except OSError:
        agy_refuse(
            "agent_do_missing",
            "Install agent-do and its Antigravity hooks on this execution host.",
        )
    contract_path = root / "lib/launch-identity.json"
    contract = agy_json(contract_path)
    if contract.get("contract") != "launch-identity/2":
        agy_refuse(
            "identity_contract_unsupported",
            "This host needs agent-do launch-identity/2.",
        )
    clear = [
        item.get("name") for item in contract.get("clear", []) if isinstance(item, dict)
    ]
    if len(clear) < 14 or any(
        not isinstance(name, str) or not re.fullmatch(r"[A-Z_]+", name)
        for name in clear
    ):
        agy_refuse(
            "identity_contract_unsupported",
            "The host launch identity clear-list is invalid.",
        )
    return (
        home,
        root,
        clear,
        "sha256:" + hashlib.sha256(contract_path.read_bytes()).hexdigest(),
    )


def agy_arguments(command, environment):
    user_home = Path(environment.get("HOME", str(Path.home())))
    try:
        argv = shlex.split(command)
    except ValueError:
        agy_refuse(
            "invalid_arguments", "Antigravity arguments contain an unfinished quote."
        )
    if not argv or Path(argv[0]).name != "agy":
        agy_refuse(
            "invalid_executable",
            "An Antigravity session must invoke the native agy executable.",
        )
    if os.path.isabs(argv[0]):
        binary = argv[0]
    elif argv[0] == "agy":
        candidates = [
            str(user_home / ".local/bin/agy"),
            shutil.which("agy", path=environment.get("PATH")),
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        binary = next(
            (
                p
                for p in candidates
                if p and os.path.isfile(p) and os.access(p, os.X_OK)
            ),
            "",
        )
    else:
        binary = ""
    if not binary or not os.path.isfile(binary) or not os.access(binary, os.X_OK):
        agy_refuse(
            "runtime_missing",
            "Install Antigravity CLI (agy) on this host, including ~/.local/bin/agy.",
        )
    argv[0] = binary
    values = {
        "--model",
        "--effort",
        "--mode",
        "--conversation",
        "--resume",
        "-r",
        "--prompt-interactive",
        "-i",
        "--add-dir",
    }
    flags = {"--dangerously-skip-permissions"}
    index, conversation = 1, None
    while index < len(argv):
        flag = argv[index]
        if flag in flags:
            index += 1
            continue
        if flag not in values or index + 1 >= len(argv) or not argv[index + 1]:
            agy_refuse(
                "invalid_arguments",
                "Unsupported Antigravity launch option. Use a model, effort, mode, exact conversation, or initial prompt.",
            )
        value = argv[index + 1]
        if flag == "--effort" and value not in (
            "low",
            "medium",
            "high",
            "xhigh",
            "max",
        ):
            agy_refuse(
                "invalid_arguments",
                "Antigravity effort must be low, medium, high, xhigh or max.",
            )
        if flag == "--mode" and value not in ("", "accept-edits", "plan"):
            agy_refuse(
                "sandbox_identity_unavailable",
                "Antigravity auto/sandbox mode cannot provide Manna identity. Choose default, accept-edits or plan.",
            )
        if flag in ("--conversation", "--resume", "-r"):
            if conversation is not None or not re.fullmatch(
                r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", value
            ):
                agy_refuse(
                    "conversation_ambiguous",
                    "Restore requires one exact Antigravity conversation UUID.",
                )
            conversation = value
        index += 2
    if (
        conversation
        and not (
            user_home / ".gemini/antigravity-cli/conversations" / (conversation + ".db")
        ).is_file()
    ):
        agy_refuse(
            "conversation_missing",
            "The recorded Antigravity conversation is absent on this execution host. No new conversation was started.",
        )
    return argv


def agy_require_no_mcp(directory, environment):
    """No connection may start, including inherited workspace and plugin servers.

    No session-only disable-all switch exists in the pinned release. Refuse an
    enabled or uninspectable source instead of silently changing global config.
    """
    home = Path(environment.get("HOME", str(Path.home())))
    roots = [home / ".gemini/config", home / ".gemini/antigravity-cli/builtin/plugins"]
    project = Path(directory).resolve()
    for parent in [project, *project.parents]:
        roots.extend(
            parent / name for name in (".agents", ".agent", "_agents", "_agent")
        )
    seen = set()
    for root in roots:
        if not root.exists() and not root.is_symlink():
            continue
        if not root.is_dir():
            agy_refuse(
                "mcp_unverified", "Cannot inspect customization directory: " + str(root)
            )

        def walk_error(_error):
            agy_refuse(
                "mcp_unverified", "Cannot inspect all MCP configuration on this host."
            )

        for folder, children, files in os.walk(
            root, followlinks=True, onerror=walk_error
        ):
            real = os.path.realpath(folder)
            if real in seen:
                children[:] = []
                continue
            seen.add(real)
            if len(seen) > 4096:
                agy_refuse(
                    "mcp_unverified",
                    "MCP configuration exceeds the bounded readiness scan.",
                )
            if "mcp_config.json" not in files:
                continue
            path = Path(folder) / "mcp_config.json"
            servers = agy_json(path, allow_empty=True).get("mcpServers", {})
            if not isinstance(servers, dict) or any(
                not isinstance(s, dict) or s.get("disabled") is not True
                for s in servers.values()
            ):
                agy_refuse(
                    "mcp_enabled",
                    "Disable MCP servers in "
                    + str(path)
                    + " before launching from Holy.",
                )


ANTIGRAVITY_DAEMON_VARS = (
    "ANTIGRAVITY_AGENT",
    "ANTIGRAVITY_AGENTAPI_EXE",
    "ANTIGRAVITY_APP_DATA_DIR",
    "ANTIGRAVITY_CONVERSATION_ID",
    "ANTIGRAVITY_CSRF_TOKEN",
    "ANTIGRAVITY_LS_ADDRESS",
    "ANTIGRAVITY_LS_VERSION",
    "ANTIGRAVITY_PROJECT_ID",
    "ANTIGRAVITY_SOURCE_METADATA",
    "ANTIGRAVITY_TRAJECTORY_ID",
)


def agy_prepare(
    command, directory, environment, mode="launch", tmux_path=None, tmux_socket=None
):
    if not os.path.isabs(directory) or not os.path.isdir(directory):
        agy_refuse(
            "directory_missing",
            "The selected project directory is absent on this execution host.",
        )
    home, root, clear, digest = agy_contract(environment)
    clean = {
        key: value
        for key, value in environment.items()
        if key not in clear and not key.startswith("ANTIGRAVITY_")
    }
    # Match the existing native usage probe: SSH markers otherwise switch macOS
    # from its signed-in Keychain route to file-only authentication.
    if sys.platform == "darwin":
        for key in ("SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY"):
            clean.pop(key, None)
    argv = agy_arguments(command, clean)
    user_home = Path(environment.get("HOME", str(Path.home())))
    # GUI and remote sh -lc launches may omit the native tools' directories.
    # Preserve the host's search order while making resolved tools available to
    # the worker's child shells, including agent-do in ~/.local/bin.
    paths = clean.get("PATH", "").split(os.pathsep) if clean.get("PATH") else []
    paths.extend(
        str(path)
        for path in (
            Path(argv[0]).parent,
            user_home / ".local/bin",
            Path("/opt/homebrew/bin"),
            Path("/usr/local/bin"),
        )
        if path.is_dir()
    )
    clean["PATH"] = os.pathsep.join(dict.fromkeys(paths))
    settings = agy_json(
        user_home / ".gemini/antigravity-cli/settings.json",
        optional=True,
        allow_empty=True,
    )
    if settings.get("modelProvider", ""):
        agy_refuse(
            "authentication_setup",
            "Holy requires Antigravity's signed-in account route. Select that route in agy on this host; Holy will not change billing.",
        )
    agy_require_no_mcp(directory, clean)
    register = root / "hooks/antigravity/agent-do-antigravity-register.py"
    result = agy_run(
        [
            sys.executable,
            str(register),
            "status",
            "--command",
            str(home / "hooks/antigravity/agent-do-antigravity-hook.py"),
            "--project",
            directory,
            "--json",
        ],
        clean,
        directory,
    )
    try:
        hooks = json.loads(result.stdout)
    except ValueError:
        hooks = {}
    if (
        result.returncode
        or hooks.get("contract") != "antigravity-hooks-status/1"
        or hooks.get("ready") is not True
    ):
        agy_refuse(
            "hooks_not_ready",
            "Antigravity hooks are not ready for this project. Run agent-do's Antigravity registration status on this host and resolve its conflicts or gaps.",
        )
    help_result = agy_run([argv[0], "--help"], clean, directory)
    help_text = help_result.stdout + help_result.stderr
    if help_result.returncode or any(
        flag not in help_text
        for flag in (
            "--conversation",
            "--settings",
            "--prompt-interactive",
            "--model",
            "--effort",
        )
    ):
        agy_refuse(
            "unsupported_cli",
            "This agy release lacks Holy's required native launch/resume options.",
        )
    models = agy_run([argv[0], "models"], clean, directory)
    if (
        models.returncode
        and mode == "check"
        and sys.platform == "darwin"
        and not environment.get("TMUX")
    ):
        # Over incoming SSH (sshd), macOS Keychain denies keyring reads (security
        # exit status 36) even when the target tmux server runs in the logged-in
        # GUI session where the new worker pane will actually execute.
        candidates = [
            tmux_path,
            shutil.which("tmux", path=clean.get("PATH")),
            "/opt/homebrew/bin/tmux",
            "/usr/local/bin/tmux",
        ]
        tmux = next(
            (
                p
                for p in candidates
                if p and os.path.isfile(p) and os.access(p, os.X_OK)
            ),
            None,
        )
        sockets = list(dict.fromkeys(
            socket.strip() for socket in (tmux_socket, "holy", "default")
            if isinstance(socket, str) and socket.strip() and "/" not in socket
        ))
        failures = []
        if tmux:
            env_args = [
                "/usr/bin/env",
                "-i",
                "HOME=" + str(user_home),
                "PATH=" + clean["PATH"],
            ]
            for key in ("USER", "LOGNAME"):
                val = clean.get(key) or environment.get(key)
                if val:
                    env_args.append(key + "=" + val)
            shell_cmd = (
                shlex.join(env_args + [argv[0], "models"])
                + ' >/dev/null 2>&1; printf "HOLY_AGY_MODELS_EXIT=%s\\n" "$?"'
            )
            # run-shell expands tmux formats even inside shell quoting.
            shell_cmd = shell_cmd.replace("#", "##")
            for socket in sockets:
                try:
                    probe = agy_run(
                        [tmux, "-N", "-L", socket, "run-shell", shell_cmd],
                        clean, directory,
                    )
                except AntigravityLaunchError as error:
                    failures.append(error.detail)
                    continue
                exits = re.findall(r"^HOLY_AGY_MODELS_EXIT=([0-9]+)$", probe.stdout, re.MULTILINE)
                if probe.returncode == 0 and len(exits) == 1:
                    # The client status alone never proves the models job ran.
                    models.returncode = int(exits[0])
                    break
                detail = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", probe.stderr)
                detail = " ".join("".join(c for c in detail if c.isprintable() or c.isspace()).split())
                detail = detail.replace(str(user_home), "~")[:300]
                failures.append(detail or "tmux did not return an Antigravity models exit status")
            else:
                tmux = None
        if not tmux:
            detail = "Cannot verify Antigravity authentication through the host tmux server. "
            detail += "; ".join(dict.fromkeys(failures)) or "tmux executable is unavailable."
            if "server exited unexpectedly" in detail.lower():
                detail += " The host tmux server may have reached its open-file descriptor limit."
            agy_refuse("tmux_unavailable", detail)
    if models.returncode:
        agy_refuse(
            "authentication_required",
            "Sign in to Antigravity CLI on this execution host, then retry. Holy did not open login or change the account.",
        )
    preflight = agy_run(
        [str(root / "agent-do"), "manna", "identity", "--preflight", "--json"],
        clean,
        directory,
    )
    try:
        identity = json.loads(preflight.stdout)
    except ValueError:
        identity = {}
    if (
        preflight.returncode
        or identity.get("contract") != "launch-preflight/1"
        or identity.get("ready") is not True
        or identity.get("launch_contract_digest") != digest
    ):
        agy_refuse(
            "identity_preflight_failed",
            "The host's final launch environment or compiled agent-do contract did not pass identity preflight.",
        )
    # Session-only settings. Preserve native toolPermission and permission rules.
    argv[1:1] = ["--settings", '{"agentMode":"","enableTerminalSandbox":false,"altScreenMode":"always","copyOnSelect":true}']
    return argv, clean, clear


def agy_clear_server(environment, clear, tmux_path=None):
    """Only the new pane can clear its own server; inherited targeting is refused."""
    candidates = [
        tmux_path,
        shutil.which("tmux", path=environment.get("PATH")),
        "/opt/homebrew/bin/tmux",
        "/usr/local/bin/tmux",
    ]
    tmux = next(
        (p for p in candidates if p and os.path.isfile(p) and os.access(p, os.X_OK)),
        None,
    )
    binding, pane = (
        environment.get("TMUX", "").rsplit(",", 2),
        environment.get("TMUX_PANE", ""),
    )
    if (
        not tmux
        or len(binding) != 3
        or not os.path.isabs(binding[0])
        or not re.fullmatch(r"%[0-9]+", pane)
    ):
        agy_refuse("pane_unverified", "Cannot verify Antigravity's new tmux pane.")
    prefix = [tmux, "-S", binding[0]]
    result = agy_run(
        prefix
        + ["display-message", "-p", "-t", pane, "#{pid}|#{pane_tty}|#{pane_pid}"],
        environment,
        os.getcwd(),
    )
    try:
        server, tty, ancestor = result.stdout.strip().split("|")
        if result.returncode or server != binding[1] or tty != os.ttyname(0):
            raise ValueError()
        pid = os.getpid()
        for _ in range(32):
            if str(pid) == ancestor:
                break
            pid = int(
                subprocess.check_output(
                    ["/bin/ps", "-p", str(pid), "-o", "ppid="], text=True
                ).strip()
            )
        else:
            raise ValueError()
    except (OSError, ValueError, subprocess.SubprocessError):
        agy_refuse(
            "pane_unverified",
            "Inherited pane targeting does not identify this Antigravity launch.",
        )
    for name in clear:
        result = agy_run(
            prefix + ["set-environment", "-gu", name], environment, os.getcwd()
        )
        if result.returncode:
            agy_refuse(
                "server_identity_not_cleared",
                "Cannot clear inherited identity from this tmux server.",
            )


def antigravity_main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("check", "launch"))
    parser.add_argument("--command", required=True)
    parser.add_argument("--directory", required=True)
    parser.add_argument("--tmux")
    parser.add_argument("--socket")
    args = parser.parse_args()
    try:
        argv, clean, clear = agy_prepare(
            args.command,
            args.directory,
            dict(os.environ),
            mode=args.mode,
            tmux_path=args.tmux,
            tmux_socket=args.socket,
        )
        if args.mode == "check":
            print(json.dumps({"ready": True, "path": argv[0]}))
            return 0
        os.chdir(args.directory)
        agy_clear_server(
            clean, list(dict.fromkeys([*clear, *ANTIGRAVITY_DAEMON_VARS])), args.tmux
        )
        os.execve(argv[0], argv, clean)
    except AntigravityLaunchError as error:
        if args.mode == "check":
            print(
                json.dumps({"ready": False, "code": error.code, "detail": error.detail})
            )
        else:
            print("Antigravity not started: " + error.detail, file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(antigravity_main())
