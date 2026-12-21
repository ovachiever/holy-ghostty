#!/usr/bin/env python3
"""Safely synchronize native agy panes with the signed-in account."""

import argparse
import contextlib
import datetime as _datetime
import fcntl
import json
import math
import os
from pathlib import Path
import re
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote, urlparse



def gemini_metadata_timestamp(value):
    try:
        if value.startswith("0x"):
            value = bytes.fromhex(value[2:]).decode("ascii").rstrip("\x00")
        value = re.sub(r"\\000$", "", value)
        return _datetime.datetime.strptime(value, "%Y%m%d%H%M%SZ").replace(tzinfo=_datetime.timezone.utc).timestamp()
    except (ValueError, UnicodeError):
        return None


def read_gemini_keychain_generation():
    """Return generation, status and UTC mdat using metadata only."""
    override = os.environ.get("HOLY_GEMINI_KEYCHAIN_STATE")
    if override is not None:
        if override in ("missing", "signed_out"):
            return None, "signed_out", None
        generation, sep, epoch = override[5:].partition("@") if override.startswith("cdat:") else ("", "", "")
        if re.fullmatch(r"[A-Za-z0-9:._-]{1,128}", generation):
            try:
                mdat = float(epoch) if sep else gemini_metadata_timestamp(generation.split(":", 1)[1]) if ":" in generation else None
                if mdat is not None and (not math.isfinite(mdat) or mdat < 0):
                    raise ValueError()
                return generation, "signed_in", mdat
            except ValueError:
                pass
        return None, "unavailable", None
    if os.environ.get("HOLY_ANTIGRAVITY_HOME") or os.environ.get("XCTestConfigurationFilePath"):
        return None, "disabled", None
    if not os.path.exists("/usr/bin/security"):
        return None, "unavailable", None
    try:
        probe = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", "gemini", "-a", "antigravity-unified"],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, timeout=2,
        )
        if probe.returncode == 44:
            return None, "signed_out", None
        if probe.returncode != 0 or len(probe.stdout) > 16384:
            return None, "unavailable", None
        attributes = {}
        for line in probe.stdout.splitlines():
            match = re.fullmatch(r'\s*"(cdat|mdat)"<timedate>=(?:0x[0-9A-Fa-f]+\s+)?"([A-Za-z0-9:._-]{1,64})(?:\\000)?"\s*', line)
            if not match:
                match = re.fullmatch(r'\s*"(cdat|mdat)"<timedate>=(0x[0-9A-Fa-f]{1,62})\s*', line)
            if match:
                attributes[match[1]] = match[2]
        cdat, mdat = attributes.get("cdat"), attributes.get("mdat")
        generation = (cdat + ":" + mdat) if cdat and mdat else cdat
        if generation and len(generation) <= 128:
            return generation, "signed_in", gemini_metadata_timestamp(mdat) if mdat else None
    except (OSError, subprocess.SubprocessError, UnicodeError):
        pass
    return None, "unavailable", None


def gemini_process_start_epoch(pid):
    """Kernel birth time, rendered in a fixed locale and UTC by ps."""
    if not isinstance(pid, int) or pid <= 0:
        return None
    try:
        probe = subprocess.run(
            ["/bin/ps", "-p", str(pid), "-o", "lstart="],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, timeout=2, env=dict(os.environ, LC_ALL="C", TZ="UTC"),
        )
        if probe.returncode == 0:
            return _datetime.datetime.strptime(probe.stdout.strip(), "%a %b %d %H:%M:%S %Y").replace(tzinfo=_datetime.timezone.utc).timestamp()
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
    return None


def read_object(path):
    try:
        value = json.loads(path.read_text())
    except FileNotFoundError:
        return {}
    if not isinstance(value, dict):
        raise ValueError("Expected a JSON object in " + path.name)
    return value


def live_sessions(agy_root):
    presence = agy_root / "presence"
    if not presence.exists():
        return []
    result = subprocess.run(
        ["/usr/sbin/lsof", "-nP", "-Fpn", "+D", str(presence)],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    # An unreadable census must never look like an empty, safe-to-rotate one.
    if result.stderr.strip() or result.returncode not in (0, 1):
        raise RuntimeError("Could not verify all live presence locks with lsof")
    sessions = set()
    pid = None
    for line in result.stdout.splitlines():
        if line.startswith("p"):
            pid = int(line[1:])
        elif line.startswith("n") and pid is not None:
            path = Path(line[1:])
            if path.parent == presence and path.suffix == ".lock":
                conversation = path.stem
                if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", conversation):
                    raise ValueError("Unrecognized conversation ID in presence lock")
                sessions.add((pid, conversation))
    return [
        {
            "pid": pid,
            "conversation_id": conversation,
            "resume": "agy -r " + shlex.quote(conversation),
        }
        for pid, conversation in sorted(sessions)
    ]


def enrich_sessions(sessions, database):
    if not sessions or not database.exists():
        return
    with contextlib.closing(
        sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)
    ) as connection:
        for session in sessions:
            row = connection.execute(
                "SELECT title, workspace_uris FROM conversation_summaries WHERE conversation_id = ?",
                (session["conversation_id"],),
            ).fetchone()
            if row:
                session["title"] = (
                    row[0] if isinstance(row[0], str) and row[0].strip() else "Untitled"
                )
                raw_uris = row[1]
                uris = []
                if isinstance(raw_uris, str) and raw_uris.strip():
                    try:
                        parsed = json.loads(raw_uris)
                    except ValueError:
                        parsed = None
                    if isinstance(parsed, list) and all(
                        isinstance(uri, str) for uri in parsed
                    ):
                        uris = parsed
                session["workspaces"] = [
                    unquote(urlparse(uri).path) if uri.startswith("file:") else uri
                    for uri in uris
                ]


def read_authoritative_gemini_email(antigravity_home):
    try:
        with (antigravity_home / "antigravity-oauth-token-unified").open("rb") as handle:
            data = handle.read(16384)
        parsed = json.loads(data) if len(data) < 16384 else None
        email = parsed.get("id_token_email") if isinstance(parsed, dict) else None
        if isinstance(email, str) and re.fullmatch(r"[^\s@]{1,128}@[^\s@]{1,128}", email):
            return email, "signed_in"
    except FileNotFoundError:
        return None, "missing"
    except (OSError, ValueError):
        pass
    return None, "unavailable"


def status_report(agy_root, usage_root, now=None):
    sessions = live_sessions(agy_root)
    enrich_sessions(sessions, agy_root / "conversation_summaries.db")
    status = read_object(usage_root / "antigravity-status.json")
    settings = read_object(agy_root / "settings.json")
    auth_email, auth_status = read_authoritative_gemini_email(agy_root)
    observed = status.get("observed_at")
    now = time.time() if now is None else now
    fresh = (
        type(observed) in (int, float)
        and math.isfinite(observed)
        and -5 <= now - observed <= 120
    )
    current = (
        fresh
        and status.get("status") == "current"
        and status.get("source") == "antigravity-statusline"
        and auth_status != "unavailable"
        and (not auth_email or status.get("account_email") == auth_email)
    )
    percentages = {}
    for bucket in status.get("buckets", []) if current else []:
        percent = bucket.get("percent")
        reset = bucket.get("resets_at")
        if (
            bucket.get("status") != "current"
            or type(percent) not in (int, float)
            or not math.isfinite(percent)
            or not 0 <= percent <= 100
            or (type(reset) in (int, float) and reset <= now)
        ):
            continue
        if bucket.get("key") in ("gemini:gemini-5h", "gemini:gemini-weekly"):
            percentages[bucket["key"].split("gemini-")[-1]] = percent
    settings_file = agy_root / "settings.json"
    credits = settings.get("useG1Credits")
    if credits is None and settings_file.is_file():
        credits = False
    return {
        "account_email": auth_email or (status.get("account_email") if current else None),
        "account_status": (
            "unavailable" if auth_status == "unavailable" or (auth_email and not current)
            else status.get("status", "unavailable") if fresh else "stale"
        ),
        "percent_used": percentages,
        "useG1Credits": credits if isinstance(credits, bool) else None,
        "sessions": sessions,
        "rotation_ready": not sessions,
    }


def replace_credit_setting(text, enabled):
    """Locate the top-level value with the JSON decoder; preserve all other bytes."""
    value = json.loads(text)
    if not isinstance(value, dict):
        raise ValueError("settings.json must be an object")
    decoder = json.JSONDecoder()
    cursor = text.index("{") + 1
    spans, keys = [], set()
    last_end = None
    while True:
        cursor += len(text[cursor:]) - len(text[cursor:].lstrip())
        if text[cursor] == "}":
            break
        key, cursor = decoder.raw_decode(text, cursor)
        if key in keys:
            raise ValueError("Duplicate settings keys are ambiguous")
        keys.add(key)
        cursor = text.index(":", cursor) + 1
        cursor += len(text[cursor:]) - len(text[cursor:].lstrip())
        start = cursor
        _, cursor = decoder.raw_decode(text, cursor)
        if key == "useG1Credits":
            spans.append((start, cursor))
        last_end = cursor
        cursor += len(text[cursor:]) - len(text[cursor:].lstrip())
        if text[cursor] == ",":
            cursor += 1
    literal = "true" if enabled else "false"
    if spans:
        start, end = spans[0]
        return text[:start] + literal + text[end:]
    if "\n" in text:
        indent = re.search(r'\n([ \t]+)"', text)
        indent = indent.group(1) if indent else "  "
        newline = "\r\n" if "\r\n" in text else "\n"
        addition = newline + indent + '"useG1Credits": ' + literal
        if last_end is not None:
            return text[:last_end] + "," + addition + text[last_end:]
        return (
            text[:cursor]
            + indent
            + '"useG1Credits": '
            + literal
            + newline
            + text[cursor:]
        )
    addition = '"useG1Credits": ' + literal
    if last_end is not None:
        return text[:last_end] + ", " + addition + text[last_end:]
    return text[:cursor] + addition + text[cursor:]


def set_credits(path, enabled):
    try:
        with path.open(newline="") as source:
            text = source.read()
    except FileNotFoundError:
        text = "{\n}\n"
    updated = replace_credit_setting(text, enabled)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor, temporary = tempfile.mkstemp(prefix=".settings-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w", newline="") as output:
            os.fchmod(output.fileno(), 0o600)
            output.write(updated)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def refresh(usage_root, clear_status=False):
    evicted = []
    names = ["antigravity-cli.json", "antigravity-credits.json"]
    if clear_status:
        names.append("antigravity-status.json")
    for name in names:
        try:
            (usage_root / name).unlink()
            evicted.append(name)
        except FileNotFoundError:
            pass
    probe = usage_root.parent / "claude-usage-probe.py"
    report = {"evicted": evicted, "probe": "not_installed"}
    if probe.is_file():
        result = subprocess.run(
            [str(probe), "--force"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=90,
            check=False,
        )
        report.update(
            probe="refreshed" if result.returncode == 0 else "failed",
            probe_exit_code=result.returncode,
        )
    return report


def ensure_standard_path(env, home=None):
    base = home or Path.home()
    parts = [p for p in env.get("PATH", "").split(os.pathsep) if p]
    if not parts:
        parts = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    for extra in (
        "/opt/homebrew/bin",
        "/usr/local/bin",
        str(base / ".local/bin"),
    ):
        if extra not in parts:
            parts.append(extra)
    env["PATH"] = os.pathsep.join(parts)
    return env


def agy_binary(home=None):
    import shutil

    override = os.environ.get("HOLY_AGY_BIN")
    if override is not None:
        return override if (override and os.access(override, os.X_OK)) else None
    base = home or Path.home()
    search_env = ensure_standard_path(dict(os.environ), home=base)
    candidates = [
        str(base / ".local/bin/agy"),
        str(base / ".gemini/antigravity-cli/bin/agy"),
        "/opt/homebrew/bin/agy",
        "/usr/local/bin/agy",
        shutil.which("agy", path=search_env["PATH"]),
    ]
    for candidate in candidates:
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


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


def verify_signed_in(binary):
    if not binary:
        raise RuntimeError("Antigravity CLI binary not found")
    env = {k: v for k, v in os.environ.items() if not k.startswith("ANTIGRAVITY_")}
    ensure_standard_path(env)
    bin_dir = os.path.dirname(binary)
    if bin_dir and bin_dir not in env["PATH"].split(os.pathsep):
        env["PATH"] = env["PATH"] + os.pathsep + bin_dir
    if sys.platform == "darwin":
        for ssh_var in ("SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY"):
            env.pop(ssh_var, None)
    result = subprocess.run(
        [binary, "models"],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=12,
        check=False,
        env=env,
    )
    if result.returncode != 0:
        raise RuntimeError("Antigravity CLI is not signed in")


class TmuxNoServerError(RuntimeError):
    """Raised when a tmux socket has no running server."""


def tmux_invocation():
    env = ensure_standard_path(dict(os.environ))
    raw_tmux = env.pop("TMUX", "")
    env.pop("TMUX_PANE", None)
    env.pop("TMUX_TMPDIR", None)
    socket = raw_tmux.split(",", 1)[0].strip() if raw_tmux else ""
    cmd = ["tmux", "-S", socket] if socket and os.path.exists(socket) else ["tmux"]
    return cmd, env


def tmux_invocations():
    env = ensure_standard_path(dict(os.environ))
    raw_tmux = env.pop("TMUX", "")
    env.pop("TMUX_PANE", None)
    env.pop("TMUX_TMPDIR", None)
    socket = raw_tmux.split(",", 1)[0].strip() if raw_tmux else ""
    has_socket = bool(socket and os.path.exists(socket))
    cmds = []
    if has_socket:
        cmds.append(["tmux", "-S", socket])
    socket_name = Path(socket).name if has_socket else ""
    if socket_name != "holy":
        cmds.append(["tmux", "-L", "holy"])
    if socket_name != "default":
        cmds.append(["tmux"])
    return cmds, env


def discover_tmux_panes(tmux_cmd, tmux_env):
    fmt = (
        "#{pane_id}\x1f#{pane_pid}\x1f#{pane_dead}\x1f"
        "#{pane_in_mode}\x1f#{pane_current_path}\x1f#{@holy_agent_state_v1}\x1f"
        "#{session_attached}\x1f#{window_active}\x1f#{pane_active}\x1f#{session_activity}\x1f"
        "#{@holy_agent_state_owner_v1}\x1f#{@holy_host_state_db_v1}\x1f#{cursor_x}\x1f#{cursor_y}"
    )
    result = subprocess.run(
        [*tmux_cmd, "list-panes", "-a", "-F", fmt],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
        env=tmux_env,
    )
    if result.returncode != 0:
        stderr_low = (result.stderr or "").lower()
        if any(
            marker in stderr_low
            for marker in (
                "no server running",
                "no such file or directory",
                "connection refused",
                "error connecting to",
            )
        ):
            raise TmuxNoServerError("Could not inspect tmux panes")
        raise RuntimeError("Could not inspect tmux panes")
    panes = {}
    for line in result.stdout.splitlines():
        fields = line.split("\x1f")
        if len(fields) not in (6, 9, 10, 12, 14) or not re.fullmatch(r"%[0-9]+", fields[0]):
            continue
        try:
            pane_pid = int(fields[1])
        except ValueError:
            continue
        state_parts = fields[5].split("|")
        lifecycle = (
            state_parts[2] if len(state_parts) >= 3 and state_parts[0] == "v1" else ""
        )
        holy_owner = fields[10] if len(fields) >= 12 else ""
        visible = False
        if len(fields) >= 9:
            try:
                attached_active = (
                    int(fields[6] or "0") > 0 and fields[7] == "1"
                )
                # Reading a visible pane does not generate input activity.
                visible = attached_active and holy_owner != "holy"
            except ValueError:
                visible = False
        panes[pane_pid] = {
            "pane_id": fields[0],
            "pane_pid": pane_pid,
            "pane_dead": fields[2],
            "pane_in_mode": fields[3],
            "pane_cwd": fields[4],
            "lifecycle": lifecycle,
            "visible": visible,
            "holy_owner": holy_owner,
            "holy_host_state_db": fields[11] if len(fields) >= 12 else "",
            "cursor_x": int(fields[12]) if len(fields) == 14 and fields[12].isdigit() else None,
            "cursor_y": int(fields[13]) if len(fields) == 14 and fields[13].isdigit() else None,
        }
    return panes


def discover_all_tmux_panes(tmux_cmds=None, tmux_env=None, require_complete=False):
    if tmux_cmds is None or tmux_env is None:
        tmux_cmds, tmux_env = tmux_invocations()
    merged = {}
    any_ok = False
    saw_no_server = False
    last_error = None
    for cmd in tmux_cmds:
        try:
            found = discover_tmux_panes(cmd, tmux_env)
        except TmuxNoServerError:
            saw_no_server = True
            continue
        except RuntimeError as error:
            last_error = error
            continue
        any_ok = True
        for pane_pid, pane in found.items():
            if pane_pid not in merged:
                pane_with_cmd = dict(pane)
                pane_with_cmd.setdefault("tmux_cmd", list(cmd))
                merged[pane_pid] = pane_with_cmd
    if last_error is not None and (require_complete or (not any_ok and not saw_no_server)):
        raise last_error
    return merged


TTY_TOKEN_RE = re.compile(
    r"^(?:\?\??|-|console|tty[A-Za-z0-9]+|pts/[0-9]+|s[0-9]{3,})$"
)


def unpack_proc_entry(entry):
    if not entry:
        return 0, "", ""
    if len(entry) >= 3:
        return entry[0], entry[1], entry[2]
    return entry[0], entry[1], ""


def process_table():
    result = subprocess.run(
        ["/bin/ps", "-axo", "pid=,ppid=,tty=,args="],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError("Could not inspect process table")
    table = {}
    for line in result.stdout.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) < 2:
            continue
        try:
            pid, ppid = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        rest = parts[2] if len(parts) > 2 else ""
        tty = ""
        raw_args = rest
        if rest:
            head_parts = rest.split(None, 1)
            if TTY_TOKEN_RE.fullmatch(head_parts[0]):
                tty = head_parts[0]
                raw_args = head_parts[1] if len(head_parts) > 1 else ""
        table[pid] = (ppid, raw_args, tty)
    return table


NON_INTERACTIVE_AGY_SUBCOMMANDS = {
    "acp",
    "mic-serve",
    "remote-control",
    "models",
    "auth",
    "login",
    "logout",
    "version",
    "help",
}
NON_INTERACTIVE_AGY_FLAGS = {"--print", "-p", "--prompt", "--version", "--help", "-h"}


def is_headless_orphan_agy(ppid, tty, raw_args):
    if ppid != 1 or tty not in ("??", "?"):
        return False
    try:
        tokens = shlex.split(raw_args) if raw_args else []
    except ValueError:
        tokens = raw_args.split() if raw_args else []
    if not tokens or Path(tokens[0]).name != "agy":
        return False
    for idx, tok in enumerate(tokens[1:], start=1):
        flag, eq, _ = tok.partition("=")
        check = flag if eq else tok
        if check in NON_INTERACTIVE_AGY_FLAGS:
            return False
        if idx == 1 and tok in NON_INTERACTIVE_AGY_SUBCOMMANDS:
            return False
    return True


def reap_headless_orphan(pid):
    import signal

    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return True
    except OSError:
        return False
    for _ in range(20):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        except OSError:
            break
        time.sleep(0.05)
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        return True
    except OSError:
        return False
    return True


def process_cwd(pid, fallback):
    result = subprocess.run(
        ["/usr/sbin/lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=8,
        check=False,
    )
    if result.returncode in (0, 1):
        for line in result.stdout.splitlines():
            if line.startswith("n/") and os.path.isdir(line[1:]):
                return line[1:]
    return fallback


def native_agy_tokens(raw_args):
    """Unwrap only the canonical launch command, never arbitrary shell text."""
    try:
        tokens = shlex.split(raw_args) if raw_args else []
        if (len(tokens) > 3 and Path(tokens[0]).name.startswith("python")
                and Path(tokens[1]).name == "holy_host_antigravity.py"
                and tokens[2] == "launch" and "--command" in tokens):
            index = tokens.index("--command")
            tokens = shlex.split(tokens[index + 1])
        return tokens if tokens and Path(tokens[0]).name == "agy" else []
    except (ValueError, IndexError):
        return []


def resolve_holy_antigravity_helper():
    override = os.environ.get("HOLY_HOST_ANTIGRAVITY_HELPER")
    candidates = [override] if override is not None else [
        "/Applications/Holy Ghostty.app/Contents/Resources/holy_host_antigravity.py",
        str(Path.home() / "Applications/Holy Ghostty.app/Contents/Resources/holy_host_antigravity.py"),
        str(Path(__file__).resolve().parents[1] / "macos/Sources/HolyGhostty/Remote/HostLink/holy_host_antigravity.py"),
    ]
    return next((path for path in candidates if path and Path(path).is_file()), None)


def build_reload_argv(raw_args, default_binary, conversation_id):
    keep_with_value = {"--model", "--effort", "--mode", "--add-dir"}
    strip_with_value = {
        "-i",
        "--prompt-interactive",
        "-r",
        "--resume",
        "--conversation",
        "--settings",
    }
    keep_flags = {"--dangerously-skip-permissions"}
    strip_flags = {"-c", "--continue"}
    tokens = native_agy_tokens(raw_args)
    exe = (
        tokens[0]
        if tokens and Path(tokens[0]).name == "agy" and os.path.isabs(tokens[0])
        else default_binary
    )
    kept = [exe]
    idx = 1
    while idx < len(tokens):
        token = tokens[idx]
        flag, eq, inline_val = token.partition("=")
        if eq:
            if flag in keep_with_value and inline_val:
                kept.extend([flag, inline_val])
            idx += 1
            continue
        if token in keep_flags:
            kept.append(token)
            idx += 1
        elif token in strip_flags:
            idx += 1
        elif token in keep_with_value and idx + 1 < len(tokens) and tokens[idx + 1]:
            kept.extend([token, tokens[idx + 1]])
            idx += 2
        elif token in strip_with_value and idx + 1 < len(tokens):
            idx += 2
        else:
            idx += 1
    kept.extend(["--conversation", conversation_id])
    return kept


def screen_hold_reason(screen_text, cursor_x=None, cursor_y=None):
    """Recognize the focused, empty bordered composer and passive status tray."""
    lines = screen_text.replace("\r\n", "\n").splitlines()
    while lines and not lines[-1].strip():
        lines.pop()
    if re.search(r"(?i)(?:Paste|Enter) authorization code", screen_text):
        return "sign_in_prompt"
    window = "\n".join(lines[-24:])
    if re.search(r"(?i)\besc\s+to\s+cancel\b", window):
        return "turn_running"
    if re.search(r"(?i)\b[1-9][0-9]*\s+(?:tasks?|subagents?)(?:\(s\))?\b", window) or "/tasks" in window:
        return "background_tasks"
    borders = [i for i in range(max(0, len(lines) - 24), len(lines))
               if re.fullmatch(r"[─━-]{10,}", lines[i].strip())]
    pair = None
    for idx in range(len(borders) - 2, -1, -1):
        candidate = lines[borders[idx] + 1:borders[idx + 1]]
        if candidate and candidate[0].strip().startswith((">", "❯")):
            pair = (idx, borders[idx], borders[idx + 1])
            break
    if pair is None:
        return "screen_unreadable"
    idx, top, bottom = pair
    if cursor_y is not None and not top < cursor_y < bottom:
        return "draft_input"
    prompt = lines[top + 1:bottom]
    after = " ".join(part for part in [prompt[0].strip()[1:].strip()] + [line.strip() for line in prompt[1:]] if part)
    placeholder = cursor_x is not None and cursor_x <= 4 and re.search(r"(?i)\(shift\+tab\s+to\s+cycle\)$", after)
    if (after or len(prompt) > 1) and not placeholder:
        return "draft_input"
    if idx + 1 < len(borders) - 1:
        if idx + 2 != len(borders) - 1:
            return "screen_unreadable"
        tray = [line.strip() for line in lines[bottom + 1:borders[-1]] if line.strip()]
        if not tray:
            return "screen_unreadable"
        for line in tray:
            if re.match(r"^[●•◦]\s+Agent\(", line) or re.search(r"(?i)(?:^|[·\s])(?:running|working|generating|in[_\s-]progress)\b", line):
                return "background_tasks"
            if not re.match(r"^[●•◦✓✔]\s+\S", line):
                return "screen_unreadable"
    return None


def reload_shell_command(argv, wait_pid=None, holy_helper=None, cwd=None, host_state_db=""):
    if not holy_helper:
        argv = [argv[0], "--settings", '{"agentMode":"","enableTerminalSandbox":false,"altScreenMode":"always","copyOnSelect":true}', *argv[1:]]
    quoted = shlex.join(argv)
    ownership = ""
    if holy_helper:
        ownership = (
            'tmux set-option -p -t "$TMUX_PANE" @holy_agent_state_owner_v1 holy && '
            'tmux set-option -p -t "$TMUX_PANE" @holy_runtime antigravity && '
        )
        if host_state_db:
            ownership += ('tmux set-option -p -t "$TMUX_PANE" @holy_host_state_db_v1 '
                          + shlex.quote(host_state_db) + " && ")
        quoted = shlex.join(["python3", holy_helper, "launch", "--command", quoted, "--directory", cwd])
    vars_joined = " ".join(ANTIGRAVITY_DAEMON_VARS)
    scrub_clause = (
        'export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"; '
        f"unset {vars_joined}; "
        f"if command -v tmux >/dev/null 2>&1; then "
        f'for _v in {vars_joined}; do tmux set-environment -gu "$_v" 2>/dev/null || true; done; '
        f"fi; "
    )
    wait_clause = (
        "for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do "
        f"kill -0 {int(wait_pid)} 2>/dev/null || break; sleep 0.05; done; "
        if wait_pid
        else ""
    )
    return (
        scrub_clause
        + wait_clause
        + ownership
        + quoted
        + '; holy_status=$?; if [ "$holy_status" -ne 0 ]; then '
        + 'printf "\\n[holy] command exited with status %s; keeping shell open in %s\\n" "$holy_status" "$PWD"; '
        + "fi; exec ${SHELL:-/bin/zsh} -l"
    )


def extract_conversation_arg(raw_args):
    tokens = native_agy_tokens(raw_args)
    idx = 1
    while idx < len(tokens):
        tok = tokens[idx]
        flag, eq, val = tok.partition("=")
        if (
            eq
            and flag in ("--conversation", "-r", "--resume")
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", val)
        ):
            return val
        if (
            tok in ("--conversation", "-r", "--resume")
            and idx + 1 < len(tokens)
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", tokens[idx + 1])
        ):
            return tokens[idx + 1]
        idx += 1
    return None


STRAGGLER_REASONS = {
    "draft_input",
    "sign_in_prompt",
    "process_start_unavailable",
    "background_tasks",
    "turn_running",
    "agent_working",
    "agent_needs-user",
    "visible_pane",
    "copy_mode",
    "not_in_tmux",
    "screen_unreadable",
    "respawn_failed",
    "holy_launch_unavailable",
    "ambiguous_pane",
}


def format_straggler_label(item):
    ws = plain(item.get("workspace") or "")
    title = plain(item.get("title") or "")
    name = ws or title or item.get("pane") or ("PID " + str(item.get("pid", "?")))
    return f"{name} ({item.get('reason', 'skipped')})"


def notify_stragglers(stragglers, reloaded_count):
    if not stragglers:
        return False
    mode = os.environ.get("HOLY_AGY_ROTATE_NOTIFY")
    if mode == "0":
        return False
    if mode != "1" and (sys.platform != "darwin" or "unittest" in sys.modules):
        return False
    osascript = "/usr/bin/osascript"
    if mode != "1" and not os.path.isfile(osascript):
        return False
    count = len(stragglers)
    title = (
        f"Antigravity Switch: {count} straggler tab{'s' if count != 1 else ''} skipped"
    )
    shown = ", ".join(format_straggler_label(s) for s in stragglers[:3])
    if count > 3:
        shown += f" (+{count - 3} more)"
    body = (
        f"Switched {reloaded_count} tab{'s' if reloaded_count != 1 else ''}; "
        f"still on old account: {shown}. Run /logout there so Keychain stays on new account."
    )
    script = (
        "on run argv\n"
        'display notification (item 2 of argv) with title (item 1 of argv) sound name "Basso"\n'
        "end run"
    )
    try:
        res = subprocess.run(
            [osascript, "-e", script, "--", title[:120], body[:240]],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        return res.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def update_pending_panes(usage_root, stragglers, only_panes, retained_panes, reloaded, current_panes=()):
    """Merge with callbacks under their same short account-state lock."""
    with (usage_root / ".antigravity-account.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        path = usage_root / "antigravity-last-account.json"
        state = read_object(path)
        pending = state.get("pending_panes", [])
        pending = {p for p in pending if isinstance(p, str) and re.fullmatch(r"%[0-9]+", p)}
        if only_panes:
            pending.difference_update(set(only_panes) - retained_panes)
        pending.difference_update(current_panes)
        pending.difference_update(r["pane"] for r in reloaded)
        pending.update(s["pane"] for s in stragglers if re.fullmatch(r"%[0-9]+", s.get("pane", "")))
        state["pending_panes"] = sorted(pending)[:64]
        attempts = state.get("last_straggler_attempt_at")
        if isinstance(attempts, dict):
            state["last_straggler_attempt_at"] = {p: attempts[p] for p in state["pending_panes"] if p in attempts}
        descriptor, temporary = tempfile.mkstemp(prefix=".account-", dir=usage_root)
        try:
            with os.fdopen(descriptor, "w") as handle:
                os.fchmod(handle.fileno(), 0o600)
                json.dump(state, handle)
                handle.write("\n")
            os.replace(temporary, path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)


def reload_panes(
    agy_root,
    usage_root,
    exclude_panes=(),
    only_panes=(),
    keep_credits=False,
    credits_override=None,
    keep_copy_mode=False,
    include_visible=False,
    no_notify=False,
    dry_run=False,
):
    import signal

    if any(not isinstance(p, str) or not re.fullmatch(r"%[0-9]+", p) for p in only_panes):
        raise ValueError("Invalid pane ID")
    only_panes = set(only_panes)

    lock_handle = None
    if not dry_run:
        usage_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        lock_handle = (usage_root / ".agy-rotate-reload.lock").open("a+")
        try:
            fcntl.flock(lock_handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            lock_handle.close()
            return {
                "dry_run": False,
                "reloaded": [],
                "reaped_orphans": [],
                "skipped": [],
                "already_running": True,
            }

    try:
        binary = agy_binary(agy_root.parent.parent)
        if not binary:
            raise RuntimeError("Antigravity CLI binary not found")
        if not dry_run:
            verify_signed_in(binary)
        sessions = live_sessions(agy_root)
        procs = process_table()
        _, _, kc_mdat_epoch = read_gemini_keychain_generation()
        known_pids = {s["pid"] for s in sessions}
        for pid, proc_entry in sorted(procs.items()):
            if pid in known_pids:
                continue
            ppid, raw_args, tty = unpack_proc_entry(proc_entry)
            conv = extract_conversation_arg(raw_args)
            if conv:
                sessions.append(
                    {
                        "pid": pid,
                        "conversation_id": conv,
                        "resume": "agy -r " + shlex.quote(conv),
                    }
                )
            elif is_headless_orphan_agy(ppid, tty, raw_args):
                sessions.append(
                    {
                        "pid": pid,
                        "conversation_id": "",
                        "resume": "agy",
                    }
                )
        enrich_sessions(sessions, agy_root / "conversation_summaries.db")
        tmux_cmds, tmux_env = tmux_invocations()
        default_tmux_cmd = tmux_cmds[0] if tmux_cmds else ["tmux"]
        raw_tmux = os.environ.get("TMUX", "")
        caller_socket = raw_tmux.split(",", 1)[0].strip() if raw_tmux else ""
        caller_tmux_cmd = (
            ["tmux", "-S", caller_socket]
            if caller_socket and os.path.exists(caller_socket)
            else None
        )
        if only_panes and raw_tmux:
            if caller_tmux_cmd is None:
                raise RuntimeError("Cannot verify the requested pane's tmux socket")
            tmux_cmds = [caller_tmux_cmd]
            default_tmux_cmd = caller_tmux_cmd
        panes = discover_all_tmux_panes(tmux_cmds, tmux_env, require_complete=bool(only_panes)) if sessions else {}
        session_panes, pane_sockets = {}, {}
        for session in sessions:
            cur, visited = session["pid"], set()
            while cur and cur not in visited:
                if cur in panes:
                    pane = panes[cur]
                    session_panes[session["pid"]] = pane
                    socket = tuple(pane.get("tmux_cmd") or default_tmux_cmd)
                    pane_sockets.setdefault(pane["pane_id"], set()).add(socket)
                    break
                visited.add(cur)
                cur = unpack_proc_entry(procs.get(cur))[0]
        explicit_excluded = {p for p in exclude_panes if p}
        caller_pane = os.environ.get("TMUX_PANE", "").strip()

        reloaded, reaped_orphans, skipped = [], [], []
        seen_panes = set()
        for session in sessions:
            pid = session["pid"]
            conv = session["conversation_id"]
            title = session.get("title", "Untitled")
            workspaces = session.get("workspaces") or []
            ws_name = Path(workspaces[0]).name if workspaces else ""
            matched_pane = session_panes.get(pid)
            if matched_pane is None:
                if only_panes:
                    continue
                ppid, raw_args, tty = unpack_proc_entry(procs.get(pid))
                if is_headless_orphan_agy(ppid, tty, raw_args) and (
                    dry_run or reap_headless_orphan(pid)
                ):
                    reaped_orphans.append(
                        {
                            "pid": pid,
                            "conversation_id": conv,
                            "title": title,
                            "workspace": ws_name,
                            "reason": "reaped_headless_orphan",
                        }
                    )
                    continue
                skipped.append(
                    {
                        "pid": pid,
                        "conversation_id": conv,
                        "title": title,
                        "workspace": ws_name,
                        "reason": "not_in_tmux",
                    }
                )
                continue
            pane_id = matched_pane["pane_id"]
            if only_panes and pane_id not in only_panes:
                continue
            pane_tmux_cmd = matched_pane.get("tmux_cmd") or default_tmux_cmd
            if not ws_name and matched_pane.get("pane_cwd"):
                ws_name = Path(matched_pane["pane_cwd"]).name
            entry = {
                "pane": pane_id,
                "pid": pid,
                "conversation_id": conv,
                "title": title,
                "workspace": ws_name,
            }
            if only_panes and not caller_tmux_cmd and len(pane_sockets[pane_id]) > 1:
                skipped.append(dict(entry, reason="ambiguous_pane"))
                continue
            pane_key = (tuple(pane_tmux_cmd), pane_id)
            if pane_key in seen_panes:
                skipped.append(dict(entry, reason="duplicate_pane"))
                continue
            seen_panes.add(pane_key)
            is_caller_excluded = bool(
                caller_pane
                and pane_id == caller_pane
                and (caller_tmux_cmd is None or pane_tmux_cmd == caller_tmux_cmd)
            )
            is_explicit_excluded = (
                pane_id in explicit_excluded
                if pane_id != caller_pane
                else is_caller_excluded
            )
            if is_caller_excluded or is_explicit_excluded:
                skipped.append(dict(entry, reason="excluded_pane"))
                continue
            if kc_mdat_epoch is not None:
                proc_start_epoch = gemini_process_start_epoch(pid)
                if proc_start_epoch is None:
                    skipped.append(dict(entry, reason="process_start_unavailable"))
                    continue
                if proc_start_epoch >= kc_mdat_epoch - 2.0:
                    skipped.append(dict(entry, reason="already_current_generation"))
                    continue
            if matched_pane.get("visible") and not include_visible:
                skipped.append(dict(entry, reason="visible_pane"))
                continue
            if matched_pane["pane_dead"] != "0":
                skipped.append(dict(entry, reason="pane_dead"))
                continue
            if matched_pane["lifecycle"] in ("working", "needs-user"):
                skipped.append(dict(entry, reason="agent_" + matched_pane["lifecycle"]))
                continue
            if matched_pane["pane_in_mode"] != "0":
                skipped.append(dict(entry, reason="copy_mode"))
                continue
            cap = subprocess.run(
                [*pane_tmux_cmd, "capture-pane", "-p", "-t", pane_id],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=8,
                check=False,
                env=tmux_env,
            )
            if cap.returncode != 0:
                skipped.append(dict(entry, reason="screen_unreadable"))
                continue
            hold = screen_hold_reason(cap.stdout, matched_pane.get("cursor_x"), matched_pane.get("cursor_y"))
            if hold:
                skipped.append(dict(entry, reason=hold))
                continue
            raw_args = unpack_proc_entry(procs.get(pid))[1]
            cwd = process_cwd(pid, matched_pane["pane_cwd"]) or str(Path.home())
            argv = build_reload_argv(raw_args, binary, conv)
            holy_helper = None
            if matched_pane.get("holy_owner") == "holy":
                holy_helper = resolve_holy_antigravity_helper()
                if not holy_helper or not os.path.isabs(cwd):
                    skipped.append(dict(entry, reason="holy_launch_unavailable"))
                    continue
            entry["cwd"] = cwd
            entry["argv"] = argv
            if not dry_run:
                try:
                    os.kill(pid, signal.SIGTERM)
                except OSError:
                    pass
                resp = subprocess.run(
                    [
                        *pane_tmux_cmd,
                        "respawn-pane",
                        "-k",
                        "-t",
                        pane_id,
                        "-c",
                        cwd,
                        "/bin/sh",
                        "-lc",
                        reload_shell_command(
                            argv, wait_pid=pid, holy_helper=holy_helper, cwd=cwd,
                            host_state_db=matched_pane.get("holy_host_state_db", ""),
                        ),
                    ],
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                    timeout=10,
                    check=False,
                    env=tmux_env,
                )
                if resp.returncode != 0:
                    skipped.append(dict(entry, reason="respawn_failed"))
                    continue
            reloaded.append(entry)

        stragglers = [s for s in skipped if s.get("reason") in STRAGGLER_REASONS]
        out = {
            "dry_run": dry_run,
            "reloaded": reloaded,
            "reaped_orphans": reaped_orphans,
            "skipped": skipped,
            "stragglers": stragglers,
        }
        if not dry_run:
            retained = {s["pane"] for s in skipped if "pane" in s and s.get("reason") != "duplicate_pane"}
            update_pending_panes(usage_root, stragglers, only_panes, retained, reloaded,
                                 {s["pane"] for s in skipped if s.get("reason") == "already_current_generation"})
            target_credits = (
                (credits_override == "on")
                if credits_override is not None
                else (None if keep_credits or only_panes else False)
            )
            if target_credits is not None:
                set_credits(agy_root / "settings.json", target_credits)
                out["useG1Credits"] = target_credits
            ref = refresh(usage_root)
            out.update(evicted=ref["evicted"], probe=ref["probe"])
            if "probe_exit_code" in ref:
                out["probe_exit_code"] = ref["probe_exit_code"]
            out["notified"] = (
                False if no_notify else notify_stragglers(stragglers, len(reloaded))
            )
        return out
    finally:
        if lock_handle is not None:
            lock_handle.close()


def plain(value):
    return "".join(char for char in str(value) if char.isprintable())


def print_report(report):
    if "reloaded" in report:
        mode = "DRY RUN" if report.get("dry_run") else "RELOADED"
        reaped = report.get("reaped_orphans", [])
        reaped_suffix = (
            " Reaped %d headless orphan(s)." % len(reaped) if reaped else ""
        )
        print(
            "%s: %d idle agy pane(s); skipped %d.%s"
            % (mode, len(report["reloaded"]), len(report["skipped"]), reaped_suffix)
        )
        for item in report["reloaded"]:
            print(
                "  [reloaded] %s | %s | %s"
                % (
                    item["pane"],
                    Path(item.get("cwd", "")).name or "~",
                    plain(item.get("title", "Untitled")),
                )
            )
        for item in reaped:
            print(
                "  [reaped-orphan] PID %s | %s | %s"
                % (
                    item["pid"],
                    plain(item.get("workspace") or "~"),
                    plain(item.get("title", "Untitled")),
                )
            )
        for item in report["skipped"]:
            pane_label = item.get("pane", "PID " + str(item["pid"]))
            print(
                "  [skipped:%s] %s | %s"
                % (item["reason"], pane_label, plain(item.get("title", "Untitled")))
            )
        if "useG1Credits" in report:
            print("useG1Credits: " + ("ON" if report["useG1Credits"] else "OFF"))
        if "probe" in report:
            print(
                "Cache refresh: "
                + report["probe"]
                + "; evicted "
                + (", ".join(report.get("evicted", [])) or "none")
            )
    elif "sessions" in report:
        print("Account: " + plain(report["account_email"] or report["account_status"]))
        print(
            "Usage: "
            + " | ".join(
                label + " " + str(report["percent_used"].get(key, "unknown")) + "%"
                for key, label in (("5h", "5h"), ("weekly", "weekly"))
            )
        )
        credits = report["useG1Credits"]
        print(
            "useG1Credits: "
            + (
                "ON (credits may be spent)"
                if credits is True
                else "OFF (credit spending disabled)"
                if credits is False
                else "UNKNOWN (check settings)"
            )
        )
        for session in report["sessions"]:
            workspaces = (
                ", ".join(Path(path).name for path in session.get("workspaces", []))
                or "unknown workspace"
            )
            print(
                "PID %s | %s | %s"
                % (
                    session["pid"],
                    plain(workspaces),
                    plain(session.get("title", "Untitled")),
                )
            )
            print("  " + session["resume"])
        print(
            "Fast switch: run /logout + Google sign-in in ONE agy pane, then run `agy-rotate reload`."
        )
    else:
        print(
            "Cache refresh: "
            + report["probe"]
            + "; evicted "
            + (", ".join(report["evicted"]) or "none")
        )
        if "useG1Credits" in report:
            print("useG1Credits: " + ("ON" if report["useG1Credits"] else "OFF"))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "command",
        nargs="?",
        choices=("status", "refresh", "reload"),
        default="status",
    )
    parser.add_argument("--credits", choices=("off", "on"))
    parser.add_argument("--only-pane", action="append", default=[], help="Reload only this pane ID (repeatable)")
    parser.add_argument(
        "--keep-credits",
        action="store_true",
        help="For reload: leave settings.json useG1Credits unchanged (default sets it off)",
    )
    parser.add_argument(
        "--exclude-pane",
        action="append",
        default=[],
        help="Pane ID (e.g. %%46) to skip during reload; caller TMUX_PANE is always skipped",
    )
    parser.add_argument(
        "--keep-copy-mode",
        action="store_true",
        help="For reload: preserve scroll/copy mode (always enforced)",
    )
    parser.add_argument(
        "--include-visible",
        action="store_true",
        help="For reload: include panes currently visible in an attached tmux client (skipped by default)",
    )
    parser.add_argument(
        "--no-notify",
        action="store_true",
        help="For reload: suppress macOS banner notification when straggler tabs are skipped",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="For reload: list which panes would reload without touching tmux or settings",
    )
    parser.add_argument("--clear-status", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    if args.clear_status and args.command != "refresh" and args.credits is None:
        parser.error("--clear-status requires refresh or --credits")
    if args.only_pane and (args.command != "reload" or any(not re.fullmatch(r"%[0-9]+", p) for p in args.only_pane)):
        parser.error("--only-pane requires reload and a pane ID such as %46")
    if args.dry_run and args.command != "reload":
        parser.error("--dry-run requires reload")
    home = Path.home()
    agy_root = Path(os.environ.get("HOLY_ANTIGRAVITY_HOME", home / ".gemini/antigravity-cli"))
    usage_root = Path(os.environ.get("HOLY_USAGE_DIR", home / "Library/Application Support/Holy Ghostty/usage"))
    try:
        if args.command == "reload":
            report = reload_panes(
                agy_root,
                usage_root,
                exclude_panes=args.exclude_pane,
                only_panes=args.only_pane,
                keep_credits=args.keep_credits,
                credits_override=args.credits,
                keep_copy_mode=args.keep_copy_mode,
                include_visible=args.include_visible,
                no_notify=args.no_notify,
                dry_run=args.dry_run,
            )
        elif args.command == "refresh" or args.credits is not None:
            if args.credits is not None:
                set_credits(agy_root / "settings.json", args.credits == "on")
            report = refresh(usage_root, args.clear_status)
            if args.credits is not None:
                report["useG1Credits"] = args.credits == "on"
        else:
            report = status_report(agy_root, usage_root)
        if args.json:
            print(json.dumps(report, sort_keys=True))
        else:
            print_report(report)
        return 1 if report.get("probe") == "failed" else 0
    except (
        OSError,
        ValueError,
        RuntimeError,
        sqlite3.Error,
        subprocess.SubprocessError,
    ) as error:
        # Never echo file contents or subprocess output on failure.
        report = {
            "error": type(error).__name__,
            "operation": args.command,
            "message": "Preflight or refresh could not be verified; do not assume rotation is safe.",
        }
        print(
            json.dumps(report, sort_keys=True) if args.json else report["message"],
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
