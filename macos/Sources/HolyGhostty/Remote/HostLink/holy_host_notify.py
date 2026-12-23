"""Coord wake delivery through an inbox socket or verified idle conversation reload.

Nothing here types into a terminal. Claude Code binds one Unix-domain inbox
socket per session (docs: cross-session-messaging, "The session's inbox
socket"); the runtime reads a JSON line arriving there between tool calls, or
starts a new turn with it when the session is idle, and drops a frame whose
`session_id` is not the receiving session's own id. Holy's local runner and the
Host Link helper (`session.notify`, `session.notifyReceipt`) share this one
implementation. Python 3.9+.

Four facts stay separate and only the first is ever claimed here:
1. socket write: this program wrote one request's frame to the socket the
   recipient process owns. The send record below is the evidence, keyed by the
   request id and naming the frame.
2. runtime receipt: the runtime gives a sender no delivery receipt, and the
   recipient's inbound-message settings can hold or refuse the frame (docs:
   "Control inbound messages"). Nothing here observes it, so nothing claims it.
3. worker acknowledgment and 4. resolution: Coord's own `drop ack` and
   `drop resolve`, written by the worker and never by a host.

The send record is the host's own send journal (coord-wake/1, host obligation
1), kept where the socket lives so it outlives the consumer that asked. One
file per request id is published exclusively, with its content complete,
immediately before the socket is opened: at most one delivery ever sends for a
request id. A request with no record can be sealed unsent, exclusively, which
makes "not sent" a fact the store enforces rather than an inference from
silence. Unrelated terminal activity is never evidence of anything.
"""

import json
import os
import re
import socket
import stat
import subprocess
import sys
import time
import uuid

NOTIFY_CONTRACT = "holy-notify/2"
NOTIFY_MODES = ("deliver", "receipt", "store")
# Claude uses its documented inbox. Reload runtimes verify an empty composer
# and respawn with an exact conversation and prompt, without terminal typing.
NOTIFY_INBOX_RUNTIMES = ("claude",)
NOTIFY_RELOAD_RUNTIMES = ("antigravity", "codex", "opencode")
# Socket directories the runtime itself accepts (its own directory grammar,
# read from the installed claude.exe: /tmp/cc-socks(-uid), the /private alias
# and the XDG runtime directory). The file name is the runtime process pid.
NOTIFY_SOCKET_DIRECTORIES = (
    "/tmp/cc-socks",
    "/tmp/cc-socks-{uid}",
    "/private/tmp/cc-socks",
    "/private/tmp/cc-socks-{uid}",
    "/run/user/{uid}/cc-socks",
)
# A sender that asserts no permission class is held for approval only while
# the receiving session bypasses permission prompts (docs: control inbound
# messages). Holy never attests a class it does not have, so it does not post.
NOTIFY_BYPASS_FLAGS = (
    "--dangerously-skip-permissions",
    "--allow-dangerously-skip-permissions",
)
NOTIFY_LIFECYCLE_READY = ("finished", "failed", "idle")
NOTIFY_SHELLS = ("zsh", "bash", "fish", "sh", "dash", "tcsh", "csh", "ksh", "login")
NOTIFY_PANE_FIELDS = (
    "pane_id",
    "pane_dead",
    "pane_pid",
    "pane_current_command",
    "session_id",
    "session_name",
    "@holy_agent_state_v1",
    "@holy_harness_identity_v1",
    "@holy_runtime",
    "pane_in_mode",
    "cursor_x",
    "cursor_y",
)
# The versioned note/title register bound the helper already enforces for metadata values (holy_host_agent.metadata).
NOTIFY_INSTRUCTION_BYTES = 4096
NOTIFY_MIN_SHARED_HEX = (
    12  # coord publishes a 12-hex session key; see HolyHarnessSessionIdentity
)
# Coord mints request ids as "wrq-" plus hex (agent-do `wake_request`); the
# coord.wake validator enforces the same grammar. It is also a safe file name.
NOTIFY_REQUEST_ID = r"wrq-[0-9a-f]{1,64}"
NOTIFY_STORE_ID = r"[0-9a-f]{32}"  # uuid4().hex
# The helper's private mode-0700 state directory (POLICY.md) and the send records inside it.
NOTIFY_STATE_DIRECTORY = "~/.holy-host-link"
NOTIFY_RECORD_DIRECTORY = "notify"
NOTIFY_STORE_FILE = "store.json"
NOTIFY_DELIVER_KEYS = (
    "pane",
    "runtime",
    "expected_pid",
    "expected_pid_start",
    "expected_session",
    "instruction",
    "request_id",
)


class NotifyError(Exception):
    def __init__(self, code, stage="precondition"):
        super().__init__(code)
        self.code, self.stage = code, stage


def notify_request(value):
    """Typed request. The bounded bootstrap is trusted host shell source, passed as one tmux argument."""
    if not isinstance(value, dict) or value.get("mode") not in NOTIFY_MODES:
        raise NotifyError("invalid_notify_request", "admission")
    mode = value["mode"]
    required = {"mode"} | {
        "deliver": set(NOTIFY_DELIVER_KEYS),
        "receipt": {"request_id"},
        "store": set(),
    }[mode]
    optional = {"budget_ms"} | {
        "deliver": {
            "tmux_session_id",
            "tmux_prefix",
            "expected_store",
            "working_directory",
            "bootstrap_command",
            "allow_failed_reload",
        },
        "receipt": {"expected_store"},
        "store": set(),
    }[mode]
    if not required.issubset(value) or set(value) - required - optional:
        raise NotifyError("invalid_notify_request", "admission")
    for key in (required | optional) - {"tmux_prefix"}:
        if key in value and (not isinstance(value[key], str) or "\x00" in value[key]):
            raise NotifyError("invalid_notify_request", "admission")
    if "request_id" in value and not re.fullmatch(
        NOTIFY_REQUEST_ID, value["request_id"]
    ):
        raise NotifyError("invalid_notify_request", "admission")
    if value.get("expected_store") and not re.fullmatch(
        NOTIFY_STORE_ID, value["expected_store"]
    ):
        raise NotifyError("invalid_notify_request", "admission")
    if value.get("budget_ms") and not re.fullmatch(r"[0-9]{1,19}", value["budget_ms"]):
        raise NotifyError("invalid_notify_request", "admission")
    if "allow_failed_reload" in value and value["allow_failed_reload"] not in ("0", "1"):
        raise NotifyError("invalid_notify_request", "admission")
    if mode != "deliver":
        return value
    # A delivery names the exact recipient incarnation Coord pinned in its
    # dispatch receipt. Every part is required: a missing one is refused, never
    # filled in from whatever the terminal holds now.
    if (
        not re.fullmatch(r"%[0-9]+", value["pane"])
        or not re.fullmatch(r"[1-9][0-9]{0,9}", value["expected_pid"])
        or not value["expected_pid_start"].strip()
        or not re.fullmatch(r"[A-Za-z0-9._:/-]{1,128}", value["expected_session"])
        or not value["instruction"].strip()
        or len(value["instruction"].encode("utf-8")) > NOTIFY_INSTRUCTION_BYTES
        or any(ord(char) < 32 and char not in "\n\t" for char in value["instruction"])
    ):
        raise NotifyError("invalid_notify_request", "admission")
    if (
        "tmux_session_id" in value
        and value["tmux_session_id"]
        and not re.fullmatch(r"\$[0-9]+", value["tmux_session_id"])
    ):
        raise NotifyError("invalid_notify_request", "admission")
    if value["runtime"] in NOTIFY_RELOAD_RUNTIMES:
        if (
            not value.get("working_directory", "").startswith("/")
            or not value.get("bootstrap_command", "").strip()
            or len(value["bootstrap_command"].encode("utf-8")) > 131072
        ):
            raise NotifyError("invalid_notify_request", "admission")
    prefix = value.get("tmux_prefix", ["tmux"])
    if (
        not isinstance(prefix, list)
        or not prefix
        or any(not isinstance(item, str) or "\x00" in item for item in prefix)
    ):
        raise NotifyError("invalid_notify_request", "admission")
    return value


def notify_shares_identity(expected, observed):
    """The roster/board join law: exact match, or one hex key a prefix of the other."""
    if not expected or not observed:
        return False
    if expected.lower() == observed.lower():
        return True

    def hex_key(value):
        lowered = value.lower()
        if lowered.startswith("t-") and re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", lowered[2:]
        ):
            return lowered[2:].replace("-", "")
        if re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", lowered
        ):
            return lowered.replace("-", "")
        tail = lowered.split("-")[-1]
        for item in (tail, lowered):
            if len(item) >= NOTIFY_MIN_SHARED_HEX and re.fullmatch(r"[0-9a-f]+", item):
                return item
        return None

    left, right = hex_key(expected), hex_key(observed)
    return bool(left and right and (left.startswith(right) or right.startswith(left)))


def notify_probe(argv, deadline, environment=None, input_data=None):
    """Bounded child command. Never inherits the protocol stdin."""
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise NotifyError("verification_timed_out")
    try:
        return subprocess.run(
            argv,
            text=True,
            capture_output=True,
            check=False,
            stdin=subprocess.DEVNULL if input_data is None else None,
            input=input_data,
            timeout=remaining,
            env=environment,
        )
    except subprocess.TimeoutExpired:
        raise NotifyError("verification_timed_out") from None


def notify_ps(pid, column, deadline):
    completed = notify_probe(["ps", "-p", str(pid), "-o", column + "="], deadline)
    if completed.returncode != 0:
        return None
    return completed.stdout.strip()


def notify_process_in_pane(pid, pane_pid, deadline):
    """The runtime process must descend from the pane's own process. The walk ends at init or on a repeated pid."""
    current, seen = pid, set()
    while current not in seen:
        seen.add(current)
        if current == pane_pid:
            return True
        parent = notify_ps(current, "ppid", deadline)
        if parent is None or not parent.isdecimal() or int(parent) <= 1:
            return False
        current = int(parent)
    return False


def notify_harness_foreground_under_wrapper(pid, pane_pid, deadline):
    """Prove an active wrapper ancestry and no live shell escape below the harness."""
    if pid == pane_pid:
        return False
    completed = notify_probe(["ps", "-ax", "-o", "pid=,ppid=,state=,comm="], deadline)
    if completed.returncode != 0:
        return False
    processes, children = {}, {}
    for line in completed.stdout.splitlines():
        fields = line.split(None, 3)
        if len(fields) != 4 or not fields[0].isdecimal() or not fields[1].isdecimal():
            return False
        child, parent = int(fields[0]), int(fields[1])
        if child in processes:
            return False
        processes[child] = (parent, fields[2], fields[3])
        children.setdefault(parent, []).append(child)

    # Re-prove the whole chain in this snapshot, including the pane wrapper:
    # a vanished/reparented process or a stopped intermediate shell is unsafe.
    current, seen = pid, set()
    while True:
        if current in seen or current not in processes:
            return False
        seen.add(current)
        parent, state, _ = processes[current]
        if state.startswith(("T", "Z")):
            return False
        if current == pane_pid:
            break
        current = parent

    pending, seen = list(children.get(pid, ())), {pid}
    while pending:
        current = pending.pop()
        if current in seen:
            return False
        seen.add(current)
        _, state, command = processes[current]
        if (
            not state.startswith("Z")
            and os.path.basename(command).lstrip("-").lower() in NOTIFY_SHELLS
        ):
            return False
        pending.extend(children.get(current, ()))
    return True


def notify_socket_directories():
    """The runtime's directories, or an explicit colon-separated fixture list for isolated tests."""
    override = os.environ.get("HOLY_NOTIFY_SOCKET_DIRECTORIES", "")
    return (
        tuple(item for item in override.split(":") if item)
        if override
        else NOTIFY_SOCKET_DIRECTORIES
    )


def notify_inbox_socket(pid, deadline):
    """The runtime's socket for this pid, proven owned by that pid, or None."""
    uid = os.getuid()
    candidates = []
    for directory in notify_socket_directories():
        path = os.path.join(directory.format(uid=uid), str(pid) + ".sock")
        try:
            info = os.lstat(path)
        except OSError:
            continue
        if stat.S_ISSOCK(info.st_mode) and info.st_uid == uid:
            candidates.append(path)
    if not candidates:
        return None, "inbox_socket_missing"
    owned = notify_socket_owner_proof(pid, deadline)
    if owned is None:
        return None, "inbox_ownership_unverifiable"
    for path in candidates:
        real = os.path.realpath(path)
        if any(os.path.realpath(item) == real for item in owned):
            return path, None
    return None, "inbox_socket_not_owned_by_process"


def notify_socket_owner_proof(pid, deadline):
    """Paths of Unix sockets the process holds open: lsof on Darwin, /proc on Linux. None when unprovable."""
    if sys.platform == "darwin":
        completed = notify_probe(
            ["/usr/sbin/lsof", "-a", "-U", "-p", str(pid), "-F", "n"], deadline
        )
        if completed.returncode not in (0, 1):
            return None
        return [
            line[1:] for line in completed.stdout.splitlines() if line.startswith("n/")
        ]
    try:
        inodes = set()
        for name in os.listdir("/proc/%d/fd" % pid):
            try:
                link = os.readlink("/proc/%d/fd/%s" % (pid, name))
            except OSError:
                continue
            match = re.fullmatch(r"socket:\[([0-9]+)\]", link)
            if match:
                inodes.add(match.group(1))
        paths = []
        with open("/proc/net/unix", encoding="utf-8", errors="replace") as table:
            for line in table.read().splitlines()[1:]:
                parts = line.split()
                if len(parts) >= 8 and parts[6] in inodes:
                    paths.append(parts[7])
        return paths
    except OSError:
        return None


def notify_pane_row(tmux_prefix, pane, environment, deadline):
    fmt = "\x1f".join("#{" + field + "}" for field in NOTIFY_PANE_FIELDS)
    completed = notify_probe(
        list(tmux_prefix) + ["display-message", "-p", "-t", pane, fmt],
        deadline,
        environment,
    )
    if completed.returncode != 0:
        raise NotifyError("pane_missing")
    values = completed.stdout.rstrip("\n").split("\x1f")
    if len(values) != len(NOTIFY_PANE_FIELDS):
        raise NotifyError("pane_row_malformed")
    return dict(zip(NOTIFY_PANE_FIELDS, values))


def notify_envelope_fields(wire):
    fields = wire.split("|")
    return fields if len(fields) == 7 and fields[0] == "v1" else None


def notify_opencode_prompt_idle(lines, window, cursor_x, cursor_y):
    """OpenCode 2.5.1's composer, empty and holding the cursor, above its idle footer.

    The composer and footer stay drawn behind the command palette, the session
    list and every other dialog, so their presence proves nothing by itself:
    only the cursor says the composer has focus. A dialog's own field can share
    the composer's column (the session list does at 88 to 90 columns), so both
    cursor coordinates must match. A permission prompt replaces the composer.
    """
    if re.search(
        r"(?i)\besc\s+(?:again\s+)?(?:to\s+)?(?:interrupt|cancel)\b", "\n".join(window)
    ):
        return False
    borders = [
        (i, match)
        for i, match in enumerate(re.match(r"\s*(╹▀{10,})", line) for line in lines)
        if match
    ]
    if not borders:
        return False
    bottom, border = borders[-1]
    bar, right = border.span(1)
    # A wide pane draws its sidebar beside the composer, so a row is read only across the border's columns.
    composer = []
    for line in reversed(lines[:bottom]):
        if line[:bar].strip() or line[bar : bar + 1] != "┃":
            break
        composer.insert(0, line[bar + 1 : right].strip())
    # Padding, one input row, padding, then `<Agent> · <Model>`. A multiline draft grows the box.
    if (
        len(composer) != 4
        or composer[0]
        or composer[2]
        or not re.fullmatch(r"\S.* · \S.*", composer[3])
    ):
        return False
    if composer[1] and not re.fullmatch(
        r'Ask anything(?:…|\.\.\.)(?: ".*)?', composer[1]
    ):
        return False
    if (cursor_x, cursor_y) != (bar + 3, bottom - 3):
        return False
    footer = [line.strip() for line in lines[bottom + 1 :] if line.strip()]
    return bool(
        footer
        and re.search(r"\b(?:ctrl\+p commands|shift\+tab agents)\b", footer[0])
        and all(re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", line) for line in footer[1:])
    )


def notify_antigravity_prompt_idle(lines, cursor_x, cursor_y):
    """Antigravity's composer, empty or placeholder and holding focus, above any passive status tray and idle footer."""
    start = max(0, len(lines) - 24)
    borders = [
        i for i in range(start, len(lines)) if re.fullmatch("─{10,}", lines[i].strip())
    ]
    if len(borders) < 2:
        return False
    composer_pair = None
    for idx in range(len(borders) - 2, -1, -1):
        candidate = lines[borders[idx] + 1 : borders[idx + 1]]
        if candidate and candidate[0].strip().startswith((">", "❯")):
            composer_pair = (idx, borders[idx], borders[idx + 1])
            break
    if composer_pair is None:
        return False
    pair_idx, top, bottom = composer_pair
    if cursor_y is not None and not (top < cursor_y < bottom):
        return False
    prompt = lines[top + 1 : bottom]
    fragments = [prompt[0].strip()[1:].strip()] + [line.strip() for line in prompt[1:]]
    after = " ".join(fragment for fragment in fragments if fragment)
    placeholder = (
        cursor_x is not None
        and cursor_x <= 4
        and re.search(r"(?i)\(shift\+tab\s+to\s+cycle\)$", after)
    )
    if after and not placeholder or len(prompt) > 1 and not placeholder:
        return False
    if pair_idx + 1 < len(borders) - 1:
        if pair_idx + 2 != len(borders) - 1:
            return False
        tray = [
            line.strip() for line in lines[bottom + 1 : borders[-1]] if line.strip()
        ]
        if not tray:
            return False
        for line in tray:
            if not re.match(r"^[●•◦✓✔]\s+\S", line):
                return False
            if re.match(r"^[●•◦]\s+Agent\(", line) or re.search(
                r"(?i)(?:^|[·\s])(?:running|working|generating|in[_\s-]progress)\b",
                line,
            ):
                return False
    footer = "\n".join(lines[borders[-1] + 1 :])
    return not (
        re.search(r"(?i)\besc\s+to\s+cancel\b", footer)
        or re.search(r"(?i)\b[1-9][0-9]*\s+(?:tasks?|subagents?)(?:\(s\))?\b", footer)
        or "/tasks" in footer
    )


def notify_reload_prompt_idle(runtime, screen, cursor_x, cursor_y=None):
    """Fail closed on unrecognized composers, drafts, and active turns."""
    lines = screen.replace("\r\n", "\n").splitlines()
    while lines and not lines[-1].strip():
        lines.pop()
    window = lines[-24:]
    if runtime == "opencode":
        return notify_opencode_prompt_idle(lines, window, cursor_x, cursor_y)
    if runtime == "antigravity":
        return notify_antigravity_prompt_idle(lines, cursor_x, cursor_y)
    if re.search(r"(?i)\besc\s+to\s+interrupt\b", "\n".join(window)):
        return False
    prompts = [
        i for i, line in enumerate(window) if line.lstrip().startswith(("›", ">"))
    ]
    if not prompts:
        return False
    index = prompts[-1]
    after = window[index].lstrip()[1:].strip()
    # Only known Codex hint text is a placeholder. Arbitrary text at column 0
    # is still a draft, including a cursor moved back to the start of a draft.
    placeholders = (
        "Ask Codex to do anything",
        "Ask Codex to do anything, @ to add files",
        "Write tests for @filename",
        "Explain this codebase",
        "Find and fix a bug in @filename",
        "Implement {feature}",
        "Improve documentation in @filename",
        "Summarize recent commits",
        "Run /review on my current changes",
    )
    if after and not (cursor_x is not None and cursor_x <= 4 and after in placeholders):
        return False
    # Below the prompt only a separated, recognized footer is permitted. This
    # rejects multiline drafts even when their first line has been emptied.
    tail = window[index + 1 :]
    nonblank = [line.strip() for line in tail if line.strip()]
    if not nonblank:
        return True
    if not tail or tail[0].strip():
        return False
    if len(nonblank) == 2:
        # Codex 0.157.1 places its model/project status above the shortcut hint.
        if " · " not in nonblank[0] or nonblank[0].startswith(("›", ">")):
            return False
    elif len(nonblank) != 1:
        return False
    return bool(
        re.fullmatch(
            r"(?:(?:← for agents · )?\? for shortcuts"
            r"(?:\s+(?:[0-9]{1,3}% context left|⚠\s+[0-9]+\s+warnings?\s+·\s+f2 to view))?"
            r"|[0-9]{1,3}% context left)",
            nonblank[-1],
        )
    )


def notify_verify(request, tmux_prefix, environment, deadline):
    """Every fact of the pinned recipient incarnation, re-checked immediately before the transport is touched. Raises NotifyError."""
    runtime = request["runtime"]
    reload = runtime in NOTIFY_RELOAD_RUNTIMES
    if reload and not os.path.isdir(request["working_directory"]):
        raise NotifyError("working_directory_missing")
    pid = int(request["expected_pid"])
    row = notify_pane_row(tmux_prefix, request["pane"], environment, deadline)
    if row["pane_id"] != request["pane"]:
        raise NotifyError("pane_identity_changed")
    if (
        request.get("tmux_session_id")
        and row["session_id"] != request["tmux_session_id"]
    ):
        raise NotifyError("pane_moved")
    if row["pane_dead"] == "1" or reload and row["pane_dead"] != "0":
        raise NotifyError("pane_dead")
    if reload and row["pane_in_mode"] != "0":
        raise NotifyError("pane_in_scroll_mode")
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        raise NotifyError("process_gone") from None
    except PermissionError:
        raise NotifyError("process_not_owned") from None
    start = notify_ps(pid, "lstart", deadline)
    if start is None:
        raise NotifyError("process_gone")
    if start != request["expected_pid_start"].strip():
        raise NotifyError("process_recycled")
    if not row["pane_pid"].isdecimal() or not notify_process_in_pane(
        pid, int(row["pane_pid"]), deadline
    ):
        raise NotifyError("process_not_in_pane")
    if not row["pane_current_command"]:
        raise NotifyError("harness_not_in_foreground")
    if row[
        "pane_current_command"
    ].lower() in NOTIFY_SHELLS and not notify_harness_foreground_under_wrapper(
        pid, int(row["pane_pid"]), deadline
    ):
        raise NotifyError("harness_not_in_foreground")
    command = notify_ps(pid, "command", deadline) or ""
    if not reload and any(flag in command.split() for flag in NOTIFY_BYPASS_FLAGS):
        raise NotifyError("recipient_bypasses_permission_prompts")
    if runtime not in NOTIFY_INBOX_RUNTIMES + NOTIFY_RELOAD_RUNTIMES:
        raise NotifyError("runtime_without_inbox")
    latest = notify_envelope_fields(row["@holy_agent_state_v1"])
    if latest is None:
        raise NotifyError("no_lifecycle_register")
    sources = ("antigravity", "gemini") if runtime == "antigravity" else (runtime,)
    if latest[1] not in sources:
        raise NotifyError("lifecycle_source_mismatch")
    ready_states = ("finished", "idle") if reload else NOTIFY_LIFECYCLE_READY
    if reload and (latest[6] == "turn-failed-capacity" or request.get("allow_failed_reload") == "1"):
        ready_states = ("finished", "idle", "failed")
    if latest[2] not in ready_states:
        raise NotifyError("lifecycle_" + latest[2].replace("-", "_"))
    # The pane's own identity register must name the pinned session. A pane
    # that publishes no identity is not proof of anything and is refused.
    identity = notify_envelope_fields(row["@holy_harness_identity_v1"])
    if identity is None or not identity[5]:
        raise NotifyError("harness_identity_unpublished")
    if not notify_shares_identity(request["expected_session"], identity[5]):
        raise NotifyError("harness_identity_mismatch")
    if reload:
        capture = notify_probe(
            list(tmux_prefix) + ["capture-pane", "-p", "-t", request["pane"]],
            deadline,
            environment,
        )
        cursor_x, cursor_y = (
            int(row[key]) if row[key].isdecimal() else None
            for key in ("cursor_x", "cursor_y")
        )
        if capture.returncode != 0 or not notify_reload_prompt_idle(
            runtime, capture.stdout, cursor_x, cursor_y
        ):
            raise NotifyError("unsent_draft_or_not_idle")
        return {
            "pid": pid,
            "pid_start": start,
            "lifecycle": latest[2],
            "identity": identity[5],
        }
    socket_path, reason = notify_inbox_socket(pid, deadline)
    if socket_path is None:
        raise NotifyError(reason)
    return {
        "pid": pid,
        "pid_start": start,
        "socket": socket_path,
        "lifecycle": latest[2],
        "identity": identity[5],
    }


def notify_frame_uuid(request_id):
    """One frame identity per coord request: the send record names it."""
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "holy-notify:" + request_id))


def notify_frame(request):
    # The runtime drops a frame whose session_id is not its own: a recycled pid
    # or socket can never receive this message.
    frame = {
        "type": "user",
        "uuid": notify_frame_uuid(request["request_id"]),
        "session_id": request["expected_session"],
        "message": {"role": "user", "content": request["instruction"]},
    }
    return (
        json.dumps(frame, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        + b"\n"
    )


def notify_send(path, frame, deadline):
    """One connection, one line, at most once. Returns (state, detail): written, not_written or interrupted."""
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        return "not_written", "deadline_before_connect"
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(remaining)
    try:
        try:
            client.connect(path)
        except (FileNotFoundError, ConnectionRefusedError) as error:
            return "not_written", "inbox_connect_refused:" + type(error).__name__
        except (socket.timeout, OSError) as error:
            return "not_written", "inbox_connect_failed:" + type(error).__name__
        try:
            client.sendall(frame)
        except (socket.timeout, OSError) as error:
            # Bytes may have reached the runtime. This is unknown, never a failure.
            return "interrupted", "inbox_send_interrupted:" + type(error).__name__
        try:
            client.shutdown(socket.SHUT_WR)
        except OSError:
            pass
        return "written", "inbox_line_written:%d_bytes" % len(frame)
    finally:
        client.close()


def notify_now_ms():
    return str(int(time.time() * 1000))


def notify_private_directory(path):
    """A directory only this user can enter, created mode 0700 when absent."""
    try:
        os.mkdir(path, 0o700)
    except FileExistsError:
        pass
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
        raise NotifyError("unsafe_send_record_directory")
    return path


class NotifyStore:
    """The host's send journal: one record per coord request id, and one identity for the store itself.

    A record is published with its content complete, either exclusively (the
    name did not exist: a hard link) or by atomic replacement of its own
    creator's earlier state. The store identity is minted once; a store that
    was deleted and recreated has a different identity, so it can never vouch
    for a time before it existed.
    """

    def __init__(self):
        try:
            root = notify_private_directory(os.path.expanduser(NOTIFY_STATE_DIRECTORY))
            self.directory = notify_private_directory(
                os.path.join(root, NOTIFY_RECORD_DIRECTORY)
            )
            if self._load(NOTIFY_STORE_FILE) is None:
                self._publish(
                    NOTIFY_STORE_FILE,
                    {"id": uuid.uuid4().hex, "created_at_ms": notify_now_ms()},
                    exclusive=True,
                )
            identity = (self._load(NOTIFY_STORE_FILE) or {}).get("id")
        except OSError as error:
            raise NotifyError(
                "send_record_store_unavailable:" + type(error).__name__
            ) from None
        if not isinstance(identity, str) or not re.fullmatch(NOTIFY_STORE_ID, identity):
            raise NotifyError("send_record_store_unreadable")
        self.identity = identity

    def _load(self, name):
        """The decoded file, None when absent, {} when present and not a JSON object."""
        try:
            with open(os.path.join(self.directory, name), "rb") as stream:
                value = json.loads(stream.read().decode("utf-8"))
        except FileNotFoundError:
            return None
        except ValueError:
            return {}
        return value if isinstance(value, dict) else {}

    def _publish(self, name, value, exclusive):
        final = os.path.join(self.directory, name)
        temporary = os.path.join(
            self.directory, ".%s.%d.%s.tmp" % (name, os.getpid(), uuid.uuid4().hex)
        )
        descriptor = os.open(
            temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600
        )
        try:
            with os.fdopen(descriptor, "wb") as stream:
                stream.write(
                    json.dumps(
                        value, ensure_ascii=False, sort_keys=True, separators=(",", ":")
                    ).encode("utf-8")
                    + b"\n"
                )
                stream.flush()
                os.fsync(stream.fileno())
            if exclusive:
                try:
                    os.link(temporary, final)
                except FileExistsError:
                    return False
            else:
                os.replace(temporary, final)
                temporary = None
            parent = os.open(self.directory, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(parent)
            finally:
                os.close(parent)
            return True
        finally:
            if temporary is not None:
                try:
                    os.unlink(temporary)
                except OSError:
                    pass

    def read(self, request_id):
        """The request's record, None when no delivery or seal ever claimed it."""
        value = self._load(request_id + ".json")
        if value is None:
            return None
        return value if isinstance(value.get("state"), str) else {"state": "unreadable"}

    def claim(self, request_id, record):
        """Exclusive: True only for the one caller that created the record."""
        return self._publish(request_id + ".json", record, exclusive=True)

    def complete(self, request_id, record):
        """The claimant replaces its own record with the completed state."""
        return self._publish(request_id + ".json", record, exclusive=False)


def notify_result(record, store, **extra):
    """What a send record establishes. Only `written` is a submission and only `not_written`/`void` are non-delivery."""
    state = record.get("state", "unreadable")
    request_id = record.get("request_id", "")
    result = {"contract": NOTIFY_CONTRACT, "store": store.identity, "record": state}
    result.update(extra)
    if record.get("delivery") == "reload" and state in (
        "written",
        "sending",
        "interrupted",
    ):
        if state == "written":
            result.update(
                status="submitted",
                sent_at_ms=record.get("completed_at_ms", ""),
                evidence="send record %s: conversation reload respawned pane %s (runtime %s; session %s; "
                "previous pid %s started %s) at %s ms; awaiting the worker's acknowledgment"
                % (
                    request_id,
                    record.get("pane", ""),
                    record.get("runtime", ""),
                    record.get("session", ""),
                    record.get("pid", ""),
                    record.get("pid_start", ""),
                    record.get("completed_at_ms", ""),
                ),
            )
        else:
            result.update(
                status="unknown",
                evidence="send record %s: conversation reload %s (%s); pane may have respawned"
                % (request_id, state, record.get("detail", "completion not recorded")),
            )
    elif state == "written":
        result.update(
            status="submitted",
            sent_at_ms=record.get("completed_at_ms", ""),
            socket=record.get("socket", ""),
            pid=record.get("pid", ""),
            frame_uuid=record.get("frame_uuid", ""),
            evidence="send record %s: frame %s written to %s (pid %s started %s; session %s; pane %s), %s bytes at %s ms; "
            "a socket write, not a runtime receipt"
            % (
                request_id,
                record.get("frame_uuid", ""),
                record.get("socket", ""),
                record.get("pid", ""),
                record.get("pid_start", ""),
                record.get("session", ""),
                record.get("pane", ""),
                record.get("bytes", ""),
                record.get("completed_at_ms", ""),
            ),
        )
    elif state == "not_written":
        result.update(
            status="not_sent",
            reason=record.get("detail") or "not_written",
            evidence="send record %s: nothing was written: %s"
            % (request_id, record.get("detail", "")),
        )
    elif state == "void":
        result.update(
            status="not_sent",
            reason="request_sealed_unsent",
            evidence="send record %s: sealed unsent at %s ms; no delivery claimed the request and none can now"
            % (request_id, record.get("sealed_at_ms", "")),
        )
    elif state == "sending":
        result.update(
            status="unknown",
            evidence="send record %s: a delivery claimed the request at %s ms and recorded no completion; "
            "the frame may have been written"
            % (request_id, record.get("claimed_at_ms", "")),
        )
    elif state == "interrupted":
        result.update(
            status="unknown",
            evidence="send record %s: the write was interrupted (%s); bytes may have reached the inbox"
            % (request_id, record.get("detail", "")),
        )
    else:
        result.update(
            status="unknown",
            evidence="send record %s is present and unreadable" % request_id,
        )
    return result


def notify_receipt(request, store):
    """What the host's own send record says about one request. The recipient is never consulted."""
    request_id = request["request_id"]
    record = store.read(request_id)
    if record is None:
        expected = request.get("expected_store", "")
        if not expected or expected != store.identity:
            why = (
                (
                    "this host's store %s is not the store %s pinned before dispatch"
                    % (store.identity, expected)
                )
                if expected
                else "no store was pinned before dispatch"
            )
            return {
                "status": "unknown",
                "contract": NOTIFY_CONTRACT,
                "store": store.identity,
                "record": "absent",
                "evidence": "no send record for %s, and absence proves nothing here: %s"
                % (request_id, why),
            }
        # The store that existed before dispatch holds no record: no delivery
        # reached the socket. Seal the request id so none ever can.
        try:
            store.claim(
                request_id,
                {
                    "contract": NOTIFY_CONTRACT,
                    "state": "void",
                    "request_id": request_id,
                    "sealed_at_ms": notify_now_ms(),
                    "store": store.identity,
                },
            )
        except OSError as error:
            return {
                "status": "unknown",
                "contract": NOTIFY_CONTRACT,
                "store": store.identity,
                "record": "absent",
                "evidence": "no send record for %s and it could not be sealed: %s"
                % (request_id, type(error).__name__),
            }
        record = store.read(request_id) or {
            "state": "unreadable",
            "request_id": request_id,
        }
    return notify_result(record, store)


def notify_execute(
    request, tmux_prefix, environment, deadline, dispatching=lambda: None, reload_source=None
):
    """One typed request. Result statuses: submitted, not_sent, unknown; `ready` for the store identity."""
    request = notify_request(request)
    mode = request["mode"]
    try:
        store = NotifyStore()
    except NotifyError as error:
        # Without the send record nothing may be sent and nothing can be established.
        if mode == "deliver":
            return {
                "status": "not_sent",
                "reason": error.code,
                "contract": NOTIFY_CONTRACT,
            }
        return {
            "status": "unknown",
            "evidence": error.code,
            "contract": NOTIFY_CONTRACT,
        }
    if mode == "store":
        return {"status": "ready", "store": store.identity, "contract": NOTIFY_CONTRACT}
    if mode == "receipt":
        return notify_receipt(request, store)
    request_id = request["request_id"]
    earlier = store.read(request_id)
    if earlier is not None:
        # At most one delivery per request id: an earlier claim or seal answers, the socket stays untouched.
        return notify_result(earlier, store, replayed="send record")
    try:
        facts = notify_verify(request, tmux_prefix, environment, deadline)
    except NotifyError as error:
        return {
            "status": "not_sent",
            "reason": error.code,
            "contract": NOTIFY_CONTRACT,
            "store": store.identity,
        }
    dispatching()
    reload = request["runtime"] in NOTIFY_RELOAD_RUNTIMES
    frame = None if reload else notify_frame(request)
    record = {
        "contract": NOTIFY_CONTRACT,
        "state": "sending",
        "request_id": request_id,
        "store": store.identity,
        "frame_uuid": notify_frame_uuid(request_id),
        "session": request["expected_session"],
        "pid": str(facts["pid"]),
        "pid_start": facts["pid_start"],
        "pane": request["pane"],
        "socket": facts.get("socket", ""),
        "lifecycle": facts["lifecycle"],
        "claimed_at_ms": notify_now_ms(),
    }
    if reload:
        record.update(delivery="reload", runtime=request["runtime"])
        record.pop("frame_uuid")
        record.pop("socket")
    try:
        claimed = store.claim(request_id, record)
    except OSError as error:
        return {
            "status": "not_sent",
            "reason": "send_record_claim_failed:" + type(error).__name__,
            "contract": NOTIFY_CONTRACT,
            "store": store.identity,
        }
    if not claimed:
        return notify_result(
            store.read(request_id) or {"state": "unreadable", "request_id": request_id},
            store,
            replayed="send record",
        )
    if reload:
        state, detail = notify_reload(request, tmux_prefix, environment, deadline, reload_source)
        record.update(state=state, detail=detail, completed_at_ms=notify_now_ms())
    else:
        state, detail = notify_send(facts["socket"], frame, deadline)
        record.update(
            state=state,
            detail=detail,
            bytes=str(len(frame)),
            completed_at_ms=notify_now_ms(),
        )
    try:
        store.complete(request_id, record)
        return notify_result(record, store)
    except OSError as error:
        # The record still says `sending`; this receipt is the only place the completed state exists.
        return notify_result(
            record, store, record_persisted="false:" + type(error).__name__
        )


def notify_tmux_source_word(value):
    """One argument as a single-line double-quoted tmux configuration word."""
    out = ['"']
    for character in value:
        if character in '\\"$~':
            out.append("\\" + character)
        elif character == "\n":
            out.append("\\n")
        elif character == "\t":
            out.append("\\t")
        elif character == "\r":
            out.append("\\r")
        elif ord(character) < 0x20 or ord(character) == 0x7F:
            out.append("\\%03o" % ord(character))
        else:
            out.append(character)
    out.append('"')
    return "".join(out)


def notify_reload(request, tmux_prefix, environment, deadline, source=None):
    """After the exclusive claim, every failed/uncertain respawn stays unknown."""
    try:
        if source is None:
            source = " ".join(notify_tmux_source_word(part) for part in [
                "respawn-pane", "-k", "-t", request["pane"], "-c",
                request["working_directory"], request["bootstrap_command"],
            ]) + "\n"
        result = notify_probe(list(tmux_prefix) + ["source-file", "-"], deadline, environment, input_data=source)
    except (NotifyError, OSError) as error:
        return "interrupted", "pane_respawn_interrupted:" + getattr(
            error, "code", type(error).__name__
        )
    if result.returncode != 0:
        return "interrupted", "pane_respawn_exit:%s" % result.returncode
    try:
        notify_probe(
            list(tmux_prefix) + ["clear-history", "-t", request["pane"]],
            deadline,
            environment,
        )
    except (NotifyError, OSError):
        pass
    return "written", "pane_respawned"


def notify_main():
    """Local entry point: one JSON request argument, one JSON result on stdout.

    Exit 1 with status `error` means the request was refused before anything
    ran. Every later path prints a receipt; a crash prints none, and a caller
    must read a missing receipt as unknown, never as non-delivery.
    """
    try:
        if len(sys.argv) != 2:
            raise NotifyError("invalid_notify_request", "admission")
        request = notify_request(json.loads(sys.argv[1]))
        if not request.get("budget_ms"):
            raise NotifyError("invalid_notify_request", "admission")
    except (NotifyError, ValueError) as error:
        print(
            json.dumps(
                {
                    "status": "error",
                    "reason": getattr(error, "code", "invalid_notify_request"),
                    "contract": NOTIFY_CONTRACT,
                },
                separators=(",", ":"),
            )
        )
        return 1
    environment = {
        key: value
        for key, value in os.environ.items()
        if key not in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR")
    }
    deadline = time.monotonic() + int(request["budget_ms"]) / 1000
    result = notify_execute(
        request, request.get("tmux_prefix", ["tmux"]), environment, deadline
    )
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    return 0
