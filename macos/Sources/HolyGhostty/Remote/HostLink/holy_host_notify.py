"""Coord wake delivery through the harness runtime's own inbox socket.

Nothing here types into a terminal. Claude Code binds one Unix-domain inbox
socket per session (docs: cross-session-messaging, "The session's inbox
socket"); the runtime reads a JSON line arriving there between tool calls, or
starts a new turn with it when the session is idle, and drops a frame whose
`session_id` is not the receiving session's own id. Holy's local runner and the
Host Link helper (`session.notify`) share this one implementation. Python 3.9+.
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

NOTIFY_CONTRACT = "holy-notify/1"
# Runtimes with a documented inbox channel. Every other runtime stays pending
# with a reason; terminal text is never a delivery channel here.
NOTIFY_INBOX_RUNTIMES = ("claude",)
# Socket directories the runtime itself accepts (its own directory grammar,
# read from the installed claude.exe: /tmp/cc-socks(-uid), the /private alias
# and the XDG runtime directory). The file name is the runtime process pid.
NOTIFY_SOCKET_DIRECTORIES = ("/tmp/cc-socks", "/tmp/cc-socks-{uid}", "/private/tmp/cc-socks",
                             "/private/tmp/cc-socks-{uid}", "/run/user/{uid}/cc-socks")
# A sender that asserts no permission class is held for approval only while
# the receiving session bypasses permission prompts (docs: control inbound
# messages). Holy never attests a class it does not have, so it does not post.
NOTIFY_BYPASS_FLAGS = ("--dangerously-skip-permissions", "--allow-dangerously-skip-permissions")
NOTIFY_LIFECYCLE_READY = ("finished", "failed", "idle")
NOTIFY_SHELLS = ("zsh", "bash", "fish", "sh", "dash", "tcsh", "csh", "ksh", "login")
NOTIFY_PANE_FIELDS = ("pane_id", "pane_dead", "pane_pid", "pane_current_command", "session_id", "session_name",
                      "@holy_agent_state_v1", "@holy_agent_last_used_v1", "@holy_harness_identity_v1", "@holy_runtime")
# Host Link's diagnostic retention bound (POLICY.md: 4,096-byte diagnostic prefix); an inbox reply is diagnostic.
NOTIFY_REPLY_BYTES = 4096
# The versioned note/title register bound the helper already enforces for metadata values (holy_host_agent.metadata).
NOTIFY_INSTRUCTION_BYTES = 4096
NOTIFY_MIN_SHARED_HEX = 12  # coord publishes a 12-hex session key; see HolyHarnessSessionIdentity
# The private operation-lock cancellation polling quantum (POLICY.md: 20 ms), reused for the register watch.
NOTIFY_POLL_QUANTUM_SECONDS = 0.02


class NotifyError(Exception):
    def __init__(self, code, stage="precondition"):
        super().__init__(code)
        self.code, self.stage = code, stage


def notify_request(value):
    """Typed request. Strings only; nothing here is shell syntax."""
    if not isinstance(value, dict):
        raise NotifyError("invalid_notify_request", "admission")
    required = {"pane", "runtime", "expected_pid", "expected_pid_start", "expected_session", "instruction",
                "request_id", "mode"}
    optional = {"tmux_session_id", "sent_at_ms", "confirm_ms", "budget_ms", "tmux_prefix"}
    if not required.issubset(value) or set(value) - required - optional:
        raise NotifyError("invalid_notify_request", "admission")
    for key in required | (optional - {"tmux_prefix"}):
        if key in value and (not isinstance(value[key], str) or "\x00" in value[key]):
            raise NotifyError("invalid_notify_request", "admission")
    if not re.fullmatch(r"%[0-9]+", value["pane"]) or value["mode"] not in ("deliver", "reconcile") \
            or not re.fullmatch(r"[1-9][0-9]{0,9}", value["expected_pid"]) \
            or not value["expected_pid_start"].strip() \
            or not re.fullmatch(r"[A-Za-z0-9._:/-]{1,128}", value["request_id"]) \
            or not value["instruction"].strip() or len(value["instruction"].encode("utf-8")) > NOTIFY_INSTRUCTION_BYTES \
            or any(ord(char) < 32 and char not in "\n\t" for char in value["instruction"]):
        raise NotifyError("invalid_notify_request", "admission")
    if value["expected_session"] and not re.fullmatch(r"[A-Za-z0-9._:/-]{1,128}", value["expected_session"]):
        raise NotifyError("invalid_notify_request", "admission")
    if "tmux_session_id" in value and value["tmux_session_id"] and not re.fullmatch(r"\$[0-9]+", value["tmux_session_id"]):
        raise NotifyError("invalid_notify_request", "admission")
    for key in ("sent_at_ms", "confirm_ms", "budget_ms"):
        if key in value and value[key] and not re.fullmatch(r"[0-9]{1,19}", value[key]):
            raise NotifyError("invalid_notify_request", "admission")
    prefix = value.get("tmux_prefix", ["tmux"])
    if not isinstance(prefix, list) or not prefix or any(not isinstance(item, str) or "\x00" in item for item in prefix):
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
        if re.fullmatch(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", lowered):
            return lowered.replace("-", "")
        tail = lowered.split("-")[-1]
        for item in (tail, lowered):
            if len(item) >= NOTIFY_MIN_SHARED_HEX and re.fullmatch(r"[0-9a-f]+", item):
                return item
        return None
    left, right = hex_key(expected), hex_key(observed)
    return bool(left and right and (left.startswith(right) or right.startswith(left)))


def notify_probe(argv, deadline, environment=None):
    """Transient read-only probe. Never inherits the protocol stdin; bounded by the operation deadline."""
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise NotifyError("verification_timed_out")
    try:
        return subprocess.run(argv, text=True, capture_output=True, check=False, stdin=subprocess.DEVNULL,
                              timeout=remaining, env=environment)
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


def notify_socket_directories():
    """The runtime's directories, or an explicit colon-separated fixture list for isolated tests."""
    override = os.environ.get("HOLY_NOTIFY_SOCKET_DIRECTORIES", "")
    return tuple(item for item in override.split(":") if item) if override else NOTIFY_SOCKET_DIRECTORIES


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
        completed = notify_probe(["/usr/sbin/lsof", "-a", "-U", "-p", str(pid), "-F", "n"], deadline)
        if completed.returncode not in (0, 1):
            return None
        return [line[1:] for line in completed.stdout.splitlines() if line.startswith("n/")]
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
    completed = notify_probe(list(tmux_prefix) + ["display-message", "-p", "-t", pane, fmt], deadline, environment)
    if completed.returncode != 0:
        raise NotifyError("pane_missing")
    values = completed.stdout.rstrip("\n").split("\x1f")
    if len(values) != len(NOTIFY_PANE_FIELDS):
        raise NotifyError("pane_row_malformed")
    return dict(zip(NOTIFY_PANE_FIELDS, values))


def notify_envelope_fields(wire):
    fields = wire.split("|")
    return fields if len(fields) == 7 and fields[0] == "v1" else None


def notify_verify(request, tmux_prefix, environment, deadline):
    """Every fact re-checked immediately before the transport is touched. Raises NotifyError."""
    pid = int(request["expected_pid"])
    row = notify_pane_row(tmux_prefix, request["pane"], environment, deadline)
    if row["pane_id"] != request["pane"]:
        raise NotifyError("pane_identity_changed")
    if request.get("tmux_session_id") and row["session_id"] != request["tmux_session_id"]:
        raise NotifyError("pane_moved")
    if row["pane_dead"] == "1":
        raise NotifyError("pane_dead")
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
    if not row["pane_pid"].isdecimal() or not notify_process_in_pane(pid, int(row["pane_pid"]), deadline):
        raise NotifyError("process_not_in_pane")
    if row["pane_current_command"].lower() in NOTIFY_SHELLS or not row["pane_current_command"]:
        raise NotifyError("harness_not_in_foreground")
    command = notify_ps(pid, "command", deadline) or ""
    if any(flag in command.split() for flag in NOTIFY_BYPASS_FLAGS):
        raise NotifyError("recipient_bypasses_permission_prompts")
    runtime = request["runtime"]
    if runtime not in NOTIFY_INBOX_RUNTIMES:
        raise NotifyError("runtime_without_inbox")
    latest = notify_envelope_fields(row["@holy_agent_state_v1"])
    if latest is None:
        raise NotifyError("no_lifecycle_register")
    if latest[1] != runtime:
        raise NotifyError("lifecycle_source_mismatch")
    if latest[2] not in NOTIFY_LIFECYCLE_READY:
        raise NotifyError("lifecycle_" + latest[2].replace("-", "_"))
    identity = notify_envelope_fields(row["@holy_harness_identity_v1"])
    identity_session = identity[5] if identity else ""
    expected = request["expected_session"]
    if expected and identity_session and not notify_shares_identity(expected, identity_session):
        raise NotifyError("harness_identity_mismatch")
    socket_path, reason = notify_inbox_socket(pid, deadline)
    if socket_path is None:
        raise NotifyError(reason)
    return {"row": row, "pid": pid, "pid_start": start, "socket": socket_path,
            "identity": "register" if identity_session else "process",
            "lifecycle": latest[2], "pre_used": row["@holy_agent_last_used_v1"]}


def notify_frame(request, session_id):
    frame = {"type": "user", "uuid": str(uuid.uuid5(uuid.NAMESPACE_URL, "holy-notify:" + request["request_id"])),
             "message": {"role": "user", "content": request["instruction"]}}
    if session_id:
        # The runtime drops a frame whose session_id is not its own: a recycled
        # pid or socket can never receive this message.
        frame["session_id"] = session_id
    return json.dumps(frame, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n"


def notify_send(path, frame, deadline):
    """One connection, one line, at most once. Returns (state, evidence)."""
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise NotifyError("deadline_before_start", "admission")
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(remaining)
    try:
        try:
            client.connect(path)
        except (FileNotFoundError, ConnectionRefusedError) as error:
            return "not_sent", "inbox_connect_refused:" + type(error).__name__
        except (socket.timeout, OSError) as error:
            return "not_sent", "inbox_connect_failed:" + type(error).__name__
        try:
            client.sendall(frame)
        except (socket.timeout, OSError) as error:
            # Bytes may have reached the runtime. A missing receipt is unknown.
            return "unknown", "inbox_send_interrupted:" + type(error).__name__
        try:
            client.shutdown(socket.SHUT_WR)
        except OSError:
            pass
        reply = bytearray()
        try:
            client.settimeout(max(0.001, deadline - time.monotonic()))
            while len(reply) < NOTIFY_REPLY_BYTES:
                block = client.recv(NOTIFY_REPLY_BYTES - len(reply))
                if not block:
                    break
                reply.extend(block)
        except (socket.timeout, OSError):
            pass
        return "submitted", "inbox_line_written:%d_bytes" % len(frame) + (";reply:" + reply.decode("utf-8", "replace")[:NOTIFY_REPLY_BYTES] if reply else "")
    finally:
        client.close()


def notify_confirm(tmux_prefix, pane, environment, pre_used, deadline):
    """Did the runtime's own UserPromptSubmit hook advance the committed-prompt register?"""
    while True:
        try:
            row = notify_pane_row(tmux_prefix, pane, environment, deadline)
        except NotifyError:
            return None
        used = row["@holy_agent_last_used_v1"]
        if used and used != pre_used:
            fields = notify_envelope_fields(used)
            if fields and fields[6] == "user-prompt":
                return used
        if time.monotonic() >= deadline:
            return None
        time.sleep(NOTIFY_POLL_QUANTUM_SECONDS)


def notify_execute(request, tmux_prefix, environment, deadline, dispatching=lambda: None):
    """Verify, then send once. Result statuses: submitted, not_sent, unknown."""
    request = notify_request(request)
    try:
        facts = notify_verify(request, tmux_prefix, environment, deadline)
    except NotifyError as error:
        return {"status": "not_sent", "reason": error.code, "contract": NOTIFY_CONTRACT}
    evidence = "inbox %s; pid %d started %s; pane %s; lifecycle %s; identity %s" % (
        facts["socket"], facts["pid"], facts["pid_start"], request["pane"], facts["lifecycle"], facts["identity"])
    if request["mode"] == "reconcile":
        return notify_reconcile(request, tmux_prefix, environment, facts, evidence)
    dispatching()
    state, transport = notify_send(facts["socket"], notify_frame(request, request["expected_session"]), deadline)
    result = {"status": state, "evidence": evidence + "; " + transport, "contract": NOTIFY_CONTRACT,
              "sent_at_ms": str(int(time.time() * 1000)), "socket": facts["socket"], "pid": str(facts["pid"])}
    if state == "submitted":
        confirm = int(request.get("confirm_ms") or "0") / 1000
        delivered = notify_confirm(tmux_prefix, request["pane"], environment, facts["pre_used"],
                                   min(deadline, time.monotonic() + confirm)) if confirm > 0 else None
        result["delivered"] = "register" if delivered else ""
    return result


def notify_reconcile(request, tmux_prefix, environment, facts, evidence):
    """After a lost receipt: only the runtime's committed-prompt register establishes submission."""
    sent_at = int(request.get("sent_at_ms") or "0")
    used = notify_envelope_fields(facts["pre_used"]) if facts["pre_used"] else None
    if used and used[6] == "user-prompt" and used[3].isdecimal() and sent_at and int(used[3]) >= sent_at:
        return {"status": "submitted", "evidence": evidence + "; user-prompt register at %s after send %d" % (used[3], sent_at),
                "contract": NOTIFY_CONTRACT, "reconciled": "register"}
    return {"status": "unknown", "evidence": evidence + "; no committed prompt newer than the send; the runtime may hold or queue it",
            "contract": NOTIFY_CONTRACT, "reconciled": "none"}


def notify_main():
    """Local entry point: one JSON request argument, one JSON result on stdout."""
    try:
        if len(sys.argv) != 2:
            raise NotifyError("invalid_notify_request", "admission")
        request = notify_request(json.loads(sys.argv[1]))
        environment = {key: value for key, value in os.environ.items() if key not in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR")}
        budget = int(request.get("budget_ms") or "10000") / 1000
        result = notify_execute(request, request.get("tmux_prefix", ["tmux"]), environment, time.monotonic() + budget)
        print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
        return 0
    except (NotifyError, ValueError) as error:
        print(json.dumps({"status": "error", "reason": getattr(error, "code", type(error).__name__),
                          "contract": NOTIFY_CONTRACT}, separators=(",", ":")))
        return 1
