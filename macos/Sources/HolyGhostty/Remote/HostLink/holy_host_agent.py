"""Host Link inventory, journal and typed operations. Python 3.9+, stdlib only.

Only the protocol thread writes stdout. Each configured socket owns one bounded
producer queue and transient tmux CLI process group. Only explicit typed actions
may create or kill a hosted session. Cleanup never owns a tmux server or pane.
See POLICY.md for authority, cancellation and bounds.
"""

import base64
import hashlib
import json
import math
import os
import queue
import re
import selectors
import shutil
import signal
import stat
import socket
import errno
import subprocess
import sys
import threading
import time
import glob
import contextlib
import fcntl
import uuid
import tempfile
import ctypes
import pwd

FRAME_BYTES = 65536
JSON_DEPTH = 3  # envelope -> rows/coverage array -> flat row object
READ_BYTES = 16384
DIAGNOSTIC_BYTES = 4096
HEARTBEAT_SECONDS = 1.0
SILENCE_SECONDS = 10.0
TERM_SECONDS = 0.25
REAP_SECONDS = 1.0
CONTROL_FRAMES = (
    10  # hello, 5 accepted jobs, snapshot begin, terminal cancel, cancel ack, heartbeat
)
FIELDS = (
    "socket_path",
    "uid",
    "session_id",
    "session_created",
    "session_name",
    "session_attached",
    "session_windows",
    "window_id",
    "window_active",
    "pane_id",
    "pane_active",
    "pane_current_path",
    "pane_current_command",
    "pane_title",
    "@holy_title",
    "@holy_runtime",
    "@holy_objective",
    "@holy_working_directory",
    "@holy_command",
    "@holy_task_title",
    "@holy_task_source",
    "@holy_note_v1",
    "@holy_note_updated_at_v1",
    "@holy_today_pin_v1",
    "@holy_today_pin_updated_at_v1",
    "@holy_title_v1",
    "@holy_title_updated_at_v1",
    "@holy_lead_v1",
    "@holy_lead_updated_at_v1",
    "@holy_parent_lead_v1",
    "@holy_parent_lead_updated_at_v1",
    "window_index",
    "pane_index",
    "pane_dead",
    "window_activity",
    "pid",
    "start_time",
    "@holy_agent_state_owner_v1",
    "@holy_host_state_db_v1",
    "@holy_agent_state_v1",
    "@holy_agent_last_finished_v1",
    "@holy_agent_last_used_v1",
    "@holy_seen_v1",
    "@holy_harness_identity_v1",
    "@holy_watcher_v1",
    "pane_pid",
    "@holy_hook_owner_v1",
    "@holy_harness_metadata_v1",
    "@holy_model_label",
    "@holy_model_source",
)
# A Lead's conversation or row identity, "none" for an explicit choice of no
# Lead, or empty for an untagged worker. Safe as a tmux format operand.
PARENT_LEAD = re.compile(r"[A-Za-z0-9._:-]{0,128}")
IDENTITY_FIELDS = (
    "socket_path",
    "pid",
    "start_time",
    "uid",
    "session_id",
    "session_created",
    "session_name",
    "window_id",
    "pane_id",
)


class LinkError(Exception):
    def __init__(self, code, stage="inventory", evidence=""):
        super().__init__(code)
        self.code, self.stage = code, stage
        self.evidence = evidence[:DIAGNOSTIC_BYTES]


def encode(value):
    return json.dumps(
        value, ensure_ascii=False, allow_nan=False, separators=(",", ":")
    ).encode("utf-8")


def decode(raw, limit=FRAME_BYTES):
    if len(raw) > limit:
        raise LinkError("frame_too_large", "protocol")
    # Bound recursion before json.loads allocates containers.
    depth, quoted, escaped = 0, False, False
    for char in raw:
        if quoted:
            if escaped:
                escaped = False
            elif char == 92:
                escaped = True
            elif char == 34:
                quoted = False
        elif char == 34:
            quoted = True
        elif char in (123, 91):
            depth += 1
            if depth > JSON_DEPTH:
                raise LinkError("nesting_too_deep", "protocol")
        elif char in (125, 93):
            depth -= 1

    def pairs(items):
        obj = {}
        for key, value in items:
            if key in obj:
                raise LinkError("duplicate_key", "protocol")
            obj[key] = value
        return obj

    def number(value):
        result = float(value)
        if not math.isfinite(result):
            raise ValueError("non-finite")
        return result

    try:
        obj = json.loads(
            raw.decode("utf-8"),
            object_pairs_hook=pairs,
            parse_float=number,
            parse_constant=lambda _: (_ for _ in ()).throw(ValueError("constant")),
        )
        # Reject lone JSON surrogates, including dictionary keys.
        encode(obj)
        if not isinstance(obj, dict):
            raise ValueError("object required")
        return obj
    except (ValueError, UnicodeError, RecursionError) as error:
        raise LinkError("invalid_json", "protocol") from error


class TmuxDecoder:
    """Incremental tmux q: codec. Escaped LF is data, not shell continuation."""

    def __init__(self):
        self.fields, self.field, self.escaped = [], bytearray(), False

    def feed(self, block):
        for byte in block:
            if self.escaped:
                if byte not in b"|&;<>(){}$`\\\"'*?[# =%\n\t":
                    raise LinkError("invalid_tmux_escape")
                self.field.append(byte)
                self.escaped = False
            elif byte == 92:
                self.escaped = True
            elif byte in (9, 10):
                self.fields.append(self.field.decode("utf-8", errors="strict"))
                self.field.clear()
                if byte == 10:
                    yield self.fields
                    self.fields = []
            else:
                self.field.append(byte)

    def finish(self):
        if self.fields or self.field or self.escaped:
            raise LinkError("truncated_tmux_record")


if sys.platform == "darwin":

    class _DarwinBSDInfo(ctypes.Structure):
        _fields_ = [
            ("head", ctypes.c_uint32 * 12),
            ("names", ctypes.c_char * 48),
            ("tail", ctypes.c_uint32 * 6),
            ("sec", ctypes.c_uint64),
            ("usec", ctypes.c_uint64),
        ]

    _LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    _LIBPROC.proc_pidinfo.argtypes = [
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_uint64,
        ctypes.c_void_p,
        ctypes.c_int,
    ]
else:
    _DarwinBSDInfo = None
    _LIBPROC = None


def cleanup_process(pid):
    """Kernel process incarnation, never a second-resolution ps start date."""
    try:
        pid = int(pid)
        if pid <= 0:
            return {"state": "unknown"}
        if sys.platform == "darwin":
            # sys/proc_info.h: proc_bsdinfo / PROC_PIDTBSDINFO. Start time is
            # the kernel's timeval, including microseconds, not a display date.
            info = _DarwinBSDInfo()
            size = _LIBPROC.proc_pidinfo(
                pid, 3, 0, ctypes.byref(info), ctypes.sizeof(info)
            )
            if size != ctypes.sizeof(info):
                return {
                    "state": "gone"
                    if size == 0 and ctypes.get_errno() == errno.ESRCH
                    else "unknown"
                }
            if info.head[3] != pid:
                return {"state": "unknown"}
            return {
                "state": "zombie" if info.head[1] == 5 else "alive",
                "start": "darwin:%d:%06d" % (info.sec, info.usec),
                "pgid": str(info.tail[1]),
            }
        with open("/proc/%d/stat" % pid, encoding="ascii") as stream:
            fields = stream.read(8192).rsplit(")", 1)[1].split()
        return {
            "state": "zombie" if fields[0] == "Z" else "alive",
            "start": "linux:" + fields[19],
            "pgid": fields[2],
        }
    except FileNotFoundError:
        return {"state": "gone"}
    except (OSError, ValueError, TypeError, IndexError):
        return {"state": "unknown"}


def cleanup_group(pgid):
    """Read-only census. Unknown is distinct from a proven zombie-only group."""
    try:
        pgid = int(pgid)
        if pgid <= 0:
            return None
        result = subprocess.run(
            ["/bin/ps", "-axo", "pid=,pgid=,stat="],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=2,
            env=dict(os.environ, LC_ALL="C"),
        )
        if result.returncode:
            return None
        members = []
        for line in result.stdout.decode("ascii").splitlines():
            pid, group, state = line.split()
            if int(group) == pgid and not state.startswith("Z"):
                members.append(int(pid))
        return members
    except (OSError, ValueError, UnicodeError, subprocess.TimeoutExpired):
        return None


class CleanupBlocks:
    """One private record per failed cleanup; all helpers share the same lock.

    Archived records and an fsynced journal preserve the evidence. No historical
    PID is ever signaled. An unlock is a compare-and-clear of reviewed evidence.
    """

    def __init__(self, boot):
        self.boot = boot

    @contextlib.contextmanager
    def locked(self):
        with private_state_directory() as directory:
            descriptor = os.open(
                "cleanup.lock",
                os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW,
                0o600,
                dir_fd=directory,
            )
            try:
                self.check_file(descriptor)
                fcntl.flock(descriptor, fcntl.LOCK_EX)
                yield directory
            finally:
                os.close(descriptor)

    @staticmethod
    def check_file(descriptor):
        info = os.fstat(descriptor)
        if (
            not stat.S_ISREG(info.st_mode)
            or info.st_uid != os.getuid()
            or stat.S_IMODE(info.st_mode) != 0o600
            or info.st_nlink != 1
        ):
            raise LinkError("unsafe_cleanup_record", "cleanup")

    def records(self, directory):
        prefix = "cleanup-blocked-" + self.boot
        for name in sorted(os.listdir(directory)):
            if name != prefix and not re.fullmatch(
                re.escape(prefix) + r"-[0-9a-f]{32}", name
            ):
                continue
            descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=directory)
            with os.fdopen(descriptor, "rb") as stream:
                self.check_file(stream.fileno())
                raw = stream.read(FRAME_BYTES + 1)
            if len(raw) > FRAME_BYTES:
                raise LinkError("cleanup_record_too_large", "cleanup", name)
            try:
                record = decode(raw)
                if (
                    record.get("boot") != self.boot
                    or not isinstance(record.get("unresolved_child_pid"), str)
                    or not re.fullmatch(
                        r"[1-9][0-9]{0,9}", record["unresolved_child_pid"]
                    )
                    or any(
                        not isinstance(record.get(key, ""), str)
                        for key in ("process_start", "pgid", "socket")
                    )
                    or (
                        record.get("pgid")
                        and record["pgid"] != record["unresolved_child_pid"]
                    )
                    or (record.get("socket") and not host_socket_is_valid(record["socket"]))
                ):
                    raise ValueError()
            except (LinkError, ValueError):
                record = {"boot": self.boot, "invalid": "true"}
            yield name, record, hashlib.sha256(raw).hexdigest()

    @staticmethod
    def evidence(record):
        pid = record.get("unresolved_child_pid", "")
        process = cleanup_process(pid)
        start = record.get("process_start", "")
        group = cleanup_group(record.get("pgid", pid))
        # A live matching leader still owns the group, even if a racing ps
        # census missed it. An unidentifiable process is never proof of exit.
        if process["state"] == "unknown":
            state = "unknown"
        elif process["state"] == "alive" and (
            not start or process.get("start") == start
        ):
            state = "live" if start else "unknown"
        elif group == []:
            state = "gone" if process["state"] != "alive" else "pid_reused"
        elif (
            start
            and process["state"] == "alive"
            and process.get("start") != start
            and process.get("pgid") == str(pid)
        ):
            # A new group leader with this PID proves the previous group ID
            # was released. A different live descendant group stays blocked.
            state = "pid_reused"
        else:
            state = "group_live" if group else "unknown"
        return {"state": state, "process": process, "group_members": group}

    @staticmethod
    def journal(directory, event):
        descriptor = os.open(
            "cleanup-journal.jsonl",
            os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW,
            0o600,
            dir_fd=directory,
        )
        with os.fdopen(descriptor, "ab") as stream:
            CleanupBlocks.check_file(stream.fileno())
            stream.write(
                encode(
                    dict(
                        event,
                        at_ns=str(time.time_ns()),
                        host=socket.gethostname(),
                        uid=str(os.getuid()),
                        account=pwd.getpwuid(os.getuid()).pw_name,
                    )
                )
                + b"\n"
            )
            stream.flush()
            os.fsync(stream.fileno())

    def clear(self, directory, name, record, digest, evidence, actor, reason):
        self.journal(
            directory,
            {
                "event": "cleared",
                "marker": name,
                "digest": digest,
                "record": record,
                "evidence": evidence,
                "actor": actor,
                "reason": reason,
            },
        )
        os.rename(
            name,
            self.archive_name(name, digest),
            src_dir_fd=directory,
            dst_dir_fd=directory,
        )
        os.fsync(directory)

    @staticmethod
    def archive_name(name, digest):
        return "cleanup-cleared-" + hashlib.sha256((name + digest).encode()).hexdigest()

    def block(self, pid, start, scope, reason):
        record = {
            "boot": self.boot,
            "unresolved_child_pid": str(pid),
            "process_start": start,
            "pgid": str(pid),
            "socket": scope or "",
            "reason": reason,
            "created_ns": str(time.time_ns()),
        }
        with self.locked() as directory:
            evidence = self.evidence(record)
            if evidence["state"] in ("gone", "pid_reused"):
                self.journal(
                    directory,
                    {
                        "event": "cleanup_confirmed",
                        "record": record,
                        "evidence": evidence,
                    },
                )
                return
            name = "cleanup-blocked-" + self.boot + "-" + uuid.uuid4().hex
            descriptor = os.open(
                name,
                os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                0o600,
                dir_fd=directory,
            )
            with os.fdopen(descriptor, "wb") as stream:
                stream.write(encode(record))
                stream.flush()
                os.fsync(stream.fileno())
            os.fsync(directory)

    def status(self, reconcile=False):
        rows = []
        with self.locked() as directory:
            for name, record, digest in self.records(directory):
                evidence = self.evidence(record)
                if reconcile and evidence["state"] in ("gone", "pid_reused"):
                    self.clear(
                        directory,
                        name,
                        record,
                        digest,
                        evidence,
                        "automatic",
                        evidence["state"],
                    )
                    continue
                rows.append(
                    {
                        "marker": name,
                        "digest": digest,
                        "host": socket.gethostname(),
                        "pid": str(record.get("unresolved_child_pid", "unknown")),
                        "start": str(record.get("process_start", "unknown")),
                        "pgid": str(record.get("pgid", "unknown")),
                        "socket": str(record.get("socket", "")),
                        "state": evidence["state"],
                        "observed": json.dumps(evidence, sort_keys=True),
                    }
                )
        return rows

    def require_mutation(self, scope=None):
        for row in self.status(reconcile=True):
            if not row["socket"] or scope == row["socket"]:
                source = globals().get("__file__", "")
                if (
                    source
                    and not source.startswith("<")
                    and os.path.isfile(source)
                    and os.path.isfile(sys.executable)
                ):
                    import shlex

                    command = shlex.join(
                        [
                            os.path.abspath(sys.executable),
                            os.path.abspath(source),
                            "cleanup",
                            "status",
                        ]
                    )
                    recovery = (
                        ", or run on this host:\n"
                        + command
                        + "\nThen use the same interpreter and file with cleanup unlock and the displayed evidence digest."
                    )
                elif not source or source.startswith("<"):
                    recovery = ". This helper runs from memory on this host, so there is no host-side command."
                else:
                    recovery = ". The helper file or interpreter is unavailable on this host, so there is no host-side command."
                raise LinkError(
                    "mutation_cleanup_unresolved",
                    "admission",
                    "Host {host}; marker ~/.holy-host-link/{marker}; PID {pid}, start {start}, group {pgid}; "
                    "scope {scope}; evidence {state}. Open Hosts > Cleanup Blocks > Unlock".format(
                        scope=row["socket"] or "unknown (host-wide)", **row
                    )
                    + recovery,
                )

    def unlock(self, marker, digest, actor, reason, reconcile=False):
        if (
            not actor.strip()
            or not reason.strip()
            or len(actor) > 256
            or len(reason) > 2048
        ):
            raise LinkError("cleanup_unlock_reason_required", "admission")
        with self.locked() as directory:
            for name, record, current in self.records(directory):
                if name != marker:
                    continue
                if current != digest:
                    raise LinkError("cleanup_evidence_changed", "precondition")
                if reconcile:
                    return {"status": "not_applied"}
                self.clear(
                    directory,
                    name,
                    record,
                    current,
                    self.evidence(record),
                    actor,
                    reason,
                )
                return {"status": "applied", "marker": marker, "actor": actor}
            try:
                descriptor = os.open(
                    self.archive_name(marker, digest),
                    os.O_RDONLY | os.O_NOFOLLOW,
                    dir_fd=directory,
                )
            except FileNotFoundError:
                if reconcile:
                    return {"status": "unknown"}
            else:
                with os.fdopen(descriptor, "rb") as stream:
                    self.check_file(stream.fileno())
                    if (
                        hashlib.sha256(stream.read(FRAME_BYTES + 1)).hexdigest()
                        == digest
                    ):
                        return {"status": "applied", "marker": marker}
        raise LinkError("cleanup_marker_changed", "precondition")


class Children:
    def __init__(self):
        self.lock = threading.Lock()
        self.started, self.reaped, self.live = 0, 0, set()
        self.boot = None
        self.cleanup_failed = False  # Only a persistence failure is host-wide.
        self.pending_cleanup = []

    def require_mutation(self, scope=None):
        with self.lock:
            # Retry the evidence write on admission. A recovered filesystem
            # must not leave an in-memory latch until helper replacement.
            for pending in list(self.pending_cleanup):
                try:
                    if not self.boot:
                        raise LinkError("cleanup_boot_unknown", "cleanup")
                    CleanupBlocks(self.boot).block(*pending)
                except Exception as error:
                    raise LinkError(
                        "cleanup_persistence_failed",
                        "admission",
                        "Host "
                        + socket.gethostname()
                        + ": cleanup evidence could not be saved; check ~/.holy-host-link permissions and storage",
                    ) from error
                self.pending_cleanup.remove(pending)
            self.cleanup_failed = False
        if self.boot:
            CleanupBlocks(self.boot).require_mutation(scope)

    def block_mutations(self, pid, start="", scope=None, reason="cleanup_unconfirmed"):
        try:
            if not self.boot:
                raise LinkError("cleanup_boot_unknown", "cleanup")
            CleanupBlocks(self.boot).block(pid, start, scope, reason)
        except Exception:
            with self.lock:
                self.cleanup_failed = True
                self.pending_cleanup.append((pid, start, scope, reason))
            raise

    def counts(self):
        with self.lock:
            return {
                "started": str(self.started),
                "reaped": str(self.reaped),
                "live": str(len(self.live)),
            }

    def run(
        self,
        argv,
        cancel,
        budget,
        on_bytes,
        env=None,
        total_budget=False,
        input_data=None,
        input_file=None,
        pass_fds=(),
        check=True,
        diagnostic_limit=DIAGNOSTIC_BYTES,
        cleanup_scope=None,
    ):
        """Drain both pipes, hold ownership until reap, never inherit protocol stdin."""
        if cancel.is_set():
            raise LinkError("canceled_before_start", "child")
        input_stream = tempfile.TemporaryFile() if input_data is not None else None
        try:
            if input_stream:
                input_stream.write(input_data)
                input_stream.seek(0)
            process = subprocess.Popen(
                argv,
                stdin=input_file or input_stream or subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                start_new_session=True,
                close_fds=True,
                env=env,
                pass_fds=pass_fds,
            )
        except BaseException:
            if input_stream:
                input_stream.close()
            raise
        with self.lock:
            self.started += 1
            self.live.add(process.pid)
        process_start = cleanup_process(process.pid).get("start", "")
        if cleanup_scope is None:
            for option in ("-S", "-L"):
                if option in argv:
                    cleanup_scope = argv[argv.index(option) + 1]
                    break
        selector, diagnostic = selectors.DefaultSelector(), bytearray()
        deadline = time.monotonic() + budget
        try:
            for stream in (process.stdout, process.stderr):
                os.set_blocking(stream.fileno(), False)
                selector.register(stream, selectors.EVENT_READ)
            while selector.get_map():
                if cancel.is_set():
                    raise LinkError("canceled", "child")
                if time.monotonic() >= deadline:
                    raise LinkError("read_timed_out", "child")
                for key, _ in selector.select(
                    min(0.05, max(0, deadline - time.monotonic()))
                ):
                    block = os.read(key.fd, READ_BYTES)
                    if not block:
                        selector.unregister(key.fileobj)
                    elif key.fileobj is process.stdout:
                        on_bytes(block)
                        # This is a per-read idle budget. Queue backpressure and
                        # continuing inventory output are progress, not a fleet
                        # size deadline. Cancellation/lease expiry remain active.
                        if not total_budget:
                            deadline = time.monotonic() + budget
                    else:
                        if (
                            diagnostic_limit != DIAGNOSTIC_BYTES
                            and len(diagnostic) + len(block) > diagnostic_limit
                        ):
                            raise LinkError("response_too_large", "child")
                        if len(diagnostic) < diagnostic_limit:
                            diagnostic.extend(
                                block[: diagnostic_limit - len(diagnostic)]
                            )
            try:
                code = process.wait(timeout=max(0.001, deadline - time.monotonic()))
            except subprocess.TimeoutExpired as error:
                raise LinkError("read_timed_out", "child") from error
            if code != 0 and check:
                raise LinkError(
                    "tmux_exit_" + str(code),
                    "child",
                    diagnostic.decode("utf-8", "replace"),
                )
            return code, bytes(diagnostic)
        finally:
            # Do not poll/reap early: an exited leader holding inherited pipes
            # remains our unreaped child, preventing its PID/group from reuse.
            try:
                if process.returncode is None:
                    for sig, grace in (
                        (signal.SIGTERM, TERM_SECONDS),
                        (signal.SIGKILL, REAP_SECONDS),
                    ):
                        try:
                            os.killpg(process.pid, sig)
                        except ProcessLookupError:
                            pass
                        except PermissionError as error:
                            # Darwin returns EPERM for a group containing only
                            # an unreaped zombie. Reap our child, then use only
                            # signal 0 to prove the group disappeared. Never
                            # send another destructive signal after PID reuse
                            # becomes possible; any remaining group fails closed.
                            if cleanup_group(process.pid) == []:
                                process.wait(timeout=REAP_SECONDS)
                                break
                            process.wait(timeout=REAP_SECONDS)
                            try:
                                os.killpg(process.pid, 0)
                            except ProcessLookupError:
                                break
                            raise error
                        # Keep the leader unreaped through escalation so descendants
                        # ignoring TERM cannot outlive cleanup after the leader exits.
                        if sig == signal.SIGTERM:
                            time.sleep(grace)
                        else:
                            process.wait(timeout=grace)
            except (OSError, subprocess.TimeoutExpired) as error:
                self.block_mutations(
                    process.pid, process_start, cleanup_scope, type(error).__name__
                )
                raise LinkError(
                    "child_cleanup_failed", "cleanup", type(error).__name__
                ) from error
            finally:
                selector.close()
                process.stdout.close()
                process.stderr.close()
                if input_stream:
                    input_stream.close()
                if process.returncode is not None:
                    with self.lock:
                        self.live.remove(process.pid)
                        self.reaped += 1


def worktree_socket_absent(path):
    """Only a refused/missing Unix listener proves a stale socket is unoccupied.

    Permission errors, timeouts and a live listener remain unknown. This is
    used only after a census failed, never instead of inspecting a live server.
    """
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
        probe.settimeout(1)
        try:
            probe.connect(path)
        except OSError as error:
            return error.errno in (errno.ECONNREFUSED, errno.ENOENT)
    return False


def clean_environment():
    return {
        key: value
        for key, value in os.environ.items()
        if key not in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR")
    }


@contextlib.contextmanager
def private_state_directory():
    path = os.path.expanduser("~/.holy-host-link")
    try:
        os.mkdir(path, 0o700)
    except FileExistsError:
        pass
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(descriptor)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise LinkError("unsafe_lock_directory", "precondition")
        yield descriptor
    finally:
        os.close(descriptor)


def boot_identity(children):
    if sys.platform == "darwin":
        output = bytearray()
        children.run(
            ["/usr/sbin/sysctl", "-n", "kern.bootsessionuuid"],
            threading.Event(),
            5,
            lambda block: output.extend(block[: DIAGNOSTIC_BYTES - len(output)]),
        )
        value = output.decode().strip()
    else:
        with open("/proc/sys/kernel/random/boot_id", encoding="ascii") as stream:
            value = stream.read(DIAGNOSTIC_BYTES).strip()
    if not re.fullmatch(r"[0-9A-Fa-f-]{36}", value):
        raise LinkError("boot_identity_unavailable", "handshake")
    return value


class Collector:
    def __init__(self, tmux, boot, children):
        self.tmux, self.boot, self.children = tmux, boot, children
        children.boot = boot
        self.environment = clean_environment()

    def sources(self, roots=None, known=()):
        """Enumerate user sockets; a refused/missing listener is optional absence."""
        standard = os.path.join("/tmp", "tmux-" + str(os.getuid()))
        if roots is None:
            roots = [standard]
            if os.environ.get("TMUX_TMPDIR"):
                roots.append(os.path.join(os.environ["TMUX_TMPDIR"], "tmux-" + str(os.getuid())))
        scopes, issues, identities = [], {}, set()
        for scope in sorted(set(known)):
            path = scope if scope.startswith("/") else os.path.join(standard, scope)
            try:
                info = os.stat(path)
                identity = (info.st_dev, info.st_ino)
                if identity in identities:
                    continue
                identities.add(identity)
            except OSError:
                pass  # A lost known source must still be inspected and reported.
            scopes.append(scope)
        for root in roots:
            try:
                entries = sorted(os.listdir(root))
            except FileNotFoundError:
                continue
            except OSError as error:
                issues[root] = str(error)
                continue
            for name in entries:
                path = os.path.join(root, name)
                try:
                    info = os.stat(path)
                    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid():
                        continue
                    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
                        probe.setblocking(False)
                        if probe.connect_ex(path) in (errno.ENOENT, errno.ECONNREFUSED):
                            continue
                    identity = (info.st_dev, info.st_ino)
                    if identity in identities:
                        continue
                    identities.add(identity)
                    canonical = os.path.realpath(path)
                    scopes.append(os.path.basename(canonical) if os.path.dirname(canonical) == os.path.realpath(standard) else canonical)
                except FileNotFoundError:
                    continue
                except OSError as error:
                    issues[path] = str(error)
        return {"scopes": sorted(scopes), "issues": issues}

    def rows(self, scope, fields, cancel, budget, consume):
        decoder = TmuxDecoder()
        fmt = "\t".join("#{q:" + field + "}" for field in fields)
        args = [self.tmux, "-N"] + host_socket_arguments(scope) + ["list-panes", "-a", "-F", fmt]

        def output(block):
            for row in decoder.feed(block):
                if len(row) != len(fields):
                    raise LinkError("malformed_tmux_record")
                consume(dict(zip(fields, row)))

        self.children.run(args, cancel, budget, output, self.environment)
        decoder.finish()

    def require_scope_socket(self, scope):
        if not host_socket_is_valid(scope):
            raise LinkError("invalid_source")
        tmpdir = self.environment.get("TMUX_TMPDIR")
        roots = [tmpdir] if tmpdir else ["/tmp", "/private/tmp"]
        uid_dir = "tmux-" + str(os.getuid())
        if not any(
            os.path.lexists(os.path.join(root, uid_dir, scope)) for root in roots
        ):
            raise LinkError("tmux_exit_1")

    def census(self, scope, cancel, budget):
        self.require_scope_socket(scope)
        members, server = set(), []

        def consume(row):
            identity = tuple(row[field] for field in IDENTITY_FIELDS[:4])
            if server and server[0] != identity:
                raise LinkError("identity_changed")
            if not server:
                server.append(identity)
            key = tuple(row[field] for field in IDENTITY_FIELDS[4:])
            if (
                key in members
                or not re.fullmatch(r"\$[0-9]+", row["session_id"])
                or not re.fullmatch(r"%[0-9]+", row["pane_id"])
            ):
                raise LinkError("invalid_tmux_identity")
            members.add(key)

        self.rows(scope, IDENTITY_FIELDS, cancel, budget, consume)
        # A successful empty output without a verifiable server identity is
        # unknown, not an authoritative empty tmux fleet.
        if not server:
            raise LinkError("server_identity_unavailable")
        path, pid, started, uid = server[0]
        info = os.stat(path)
        if (
            not stat.S_ISSOCK(info.st_mode)
            or info.st_uid != os.getuid()
            or uid != str(os.getuid())
            or not pid.isdecimal()
            or not started.isdecimal()
        ):
            raise LinkError("invalid_server_identity")
        epoch = host_server_epoch(self.boot, pid, started, path, uid, info)
        return epoch, members, path

    def collect(self, scope, cancel, budget, consume):
        self.require_scope_socket(scope)
        before, server = set(), []
        owner = str(os.getuid())

        def row(value):
            uid = value.pop("uid")
            identity = (value["socket_path"], value["pid"], value["start_time"], uid)
            if server and server[0][0] != identity:
                raise LinkError("identity_changed")
            if not server:
                path, pid, started, _ = identity
                info = os.stat(path)
                if (
                    not stat.S_ISSOCK(info.st_mode)
                    or info.st_uid != os.getuid()
                    or uid != owner
                    or not pid.isdecimal()
                    or not started.isdecimal()
                ):
                    raise LinkError("invalid_server_identity")
                server.append(
                    (
                        identity,
                        host_server_epoch(self.boot, pid, started, path, uid, info),
                    )
                )
            key = tuple(value[field] for field in IDENTITY_FIELDS[4:])
            if (
                key in before
                or not re.fullmatch(r"\$[0-9]+", value["session_id"])
                or not re.fullmatch(r"%[0-9]+", value["pane_id"])
            ):
                raise LinkError("invalid_tmux_identity")
            before.add(key)
            value.update(
                socket_id=scope,
                server_epoch=server[0][1],
                socket_path=identity[0],
                socket_owner=owner,
            )
            consume(value)

        self.rows(scope, FIELDS, cancel, budget, row)
        if not server:
            raise LinkError("server_identity_unavailable")
        epoch = server[0][1]
        after_epoch, after, _ = self.census(scope, cancel, budget)
        if after_epoch != epoch or before != after:
            raise LinkError("identity_changed")
        return epoch


class JournalWorker:
    """One worker, one coalesced pending snapshot per configured socket.

    SQLite's canonical busy wait is isolated from protocol and core collectors.
    Retention is at most one active and one pending fleet, never poll history.
    Replacing pending work preserves the latest independent durable registers;
    a departing unsaved identity is counted and remains a visible failure.
    """

    def __init__(self, collector, timeout, wake):
        self.collector, self.timeout, self.wake = collector, timeout, wake
        self.cancel = threading.Event()
        self.condition = threading.Condition()
        self.pending, self.active = {}, None
        self.retained = {}
        self.synced = {}
        self.rollout_cache = {}
        self.last_success, self.errors, self.dropped = None, {}, 0
        self.staged, self.completed, self.failed, self.coalesced = 0, 0, 0, 0
        self.oldest = None
        self.thread = threading.Thread(target=self.run, name="holy-host-journal")
        self.thread.start()

    @staticmethod
    def key(row):
        return (
            row["server_epoch"],
            row["session_id"],
            row["session_created"],
            row["pane_id"],
        )

    def stage(self, scope, rows):
        with self.condition:
            previous = self.pending.get(scope)
            retained = self.retained.pop(scope, None)
            if retained is not None:
                self.merge(retained, rows)
            if previous is not None:
                self.merge(previous, rows)
                self.coalesced += 1
            if self.oldest is None:
                self.oldest = time.monotonic()
            self.pending[scope] = rows
            self.staged += 1
            self.condition.notify()

    def merge(self, previous, rows):
        # Called under the condition lock. Failed work owns its latest values
        # until a successor saves them or explicitly reports a departed loss.
        keys = {self.key(row) for row in rows}
        self.dropped += sum(
            self.key(row) not in keys and any(row.get(key) for key in JOURNAL_OPTIONS)
            for row in previous
        )
        by_key = {self.key(row): row for row in previous}
        for row in rows:
            old = by_key.get(self.key(row), {})
            for option in JOURNAL_OPTIONS:
                prior, value = old.get(option, ""), row.get(option, "")
                if not prior:
                    continue
                if option in old.get("journal_conflicts", ()) and journal_stamp(
                    prior
                ) >= journal_stamp(value):
                    row.setdefault("journal_conflicts", []).append(option)
                if prior == value:
                    continue
                if not value or journal_stamp(prior) > journal_stamp(value):
                    row[option] = prior
                elif journal_stamp(prior) == journal_stamp(value):
                    if option == "@holy_seen_v1":
                        row[option] = max((prior, value), key=journal_canonical)
                    elif journal_canonical(prior) != journal_canonical(value):
                        row.setdefault("journal_conflicts", []).append(option)

    def status(self):
        with self.condition:
            error = next(iter(self.errors.values()), "")
            return dict(
                state="failed"
                if error or self.dropped
                else (
                    "pending" if self.pending or self.active is not None else "healthy"
                ),
                error=error or ("unsaved_departed" if self.dropped else ""),
                last_success_ms=self.last_success,
                lag_ms=int((time.monotonic() - self.oldest) * 1000)
                if self.oldest
                else 0,
                pending_scopes=len(self.pending),
                active_workers=int(self.active is not None),
                retained_scopes=len(self.retained),
                staged=self.staged,
                completed=self.completed,
                failed=self.failed,
                coalesced=self.coalesced,
                unsaved_departed=self.dropped,
            )

    def restore(self, row, option, saved, condition=None):
        # The journal key intentionally survives a tmux restart; the mutation
        # target must still be the incarnation observed by this helper.
        self.collector.children.require_mutation(row["socket_id"])
        scope = row["socket_id"]
        epoch, members, _ = self.collector.census(scope, self.cancel, self.timeout)
        member = tuple(row[key] for key in IDENTITY_FIELDS[4:])
        if epoch != row["server_epoch"] or member not in members:
            raise JournalError("restore_identity_changed")
        conditions = [condition or "#{!:#{" + option + "}}"]
        for key in ("pid", "start_time", "session_id", "session_created", "pane_id"):
            value = row[key]
            if not re.fullmatch(r"[$%]?[0-9]+", value):
                raise JournalError("invalid_restore_identity")
            conditions.append("#{==:#{" + key + "}," + value + "}")
        condition = conditions.pop()
        for item in conditions:
            condition = "#{&&:" + item + "," + condition + "}"
        flag, destination = (
            ("-q", row["session_id"])
            if option == "@holy_seen_v1"
            else ("-pq", row["pane_id"])
        )
        command = (
            "set-option "
            + flag
            + " -t "
            + destination
            + " "
            + option
            + " "
            + journal_quote(saved)
        )
        prefix = [self.collector.tmux, "-N"] + host_socket_arguments(scope)
        self.collector.children.run(
            prefix + ["if-shell", "-F", "-t", row["pane_id"], condition, command],
            self.cancel,
            self.timeout,
            lambda _: None,
            self.collector.environment,
        )
        result = bytearray()
        self.collector.children.run(
            prefix
            + ["display-message", "-p", "-t", row["pane_id"], "#{" + option + "}"],
            self.cancel,
            self.timeout,
            result.extend,
            self.collector.environment,
        )
        return result.decode("utf-8").rstrip("\n")

    @staticmethod
    def snapshot_signature(rows):
        entries = []
        db_paths = set()
        needs_db_stat = False
        for row in rows:
            if not (
                row.get("@holy_runtime")
                or row.get("@holy_agent_state_owner_v1") == "holy"
            ):
                continue
            # Stat exactly the file journal_sync(rows, ...) would write.
            path = journal_database(row)
            db_paths.add(path)
            opts = tuple(row.get(opt, "") for opt in JOURNAL_OPTIONS)
            if not all(opts):
                needs_db_stat = True
            entries.append(
                (
                    row["server_epoch"],
                    row["socket_path"],
                    row["session_name"],
                    row["pane_id"],
                    row["window_index"],
                    row["pane_index"],
                    path,
                    opts,
                    journal_codex_rollout(row),
                    tuple(row.get("journal_invalid", ())),
                    tuple(row.get("journal_conflicts", ())),
                )
            )
        db_stats = []
        if needs_db_stat:
            for path in sorted(db_paths):
                for suffix in ("", "-wal"):
                    try:
                        st = os.stat(path + suffix)
                        db_stats.append((path + suffix, st.st_mtime_ns, st.st_size))
                    except OSError:
                        db_stats.append((path + suffix, None, None))
        return (tuple(entries), tuple(db_stats))

    def run(self):
        while not self.cancel.is_set():
            with self.condition:
                self.condition.wait_for(lambda: self.pending or self.cancel.is_set())
                if self.cancel.is_set():
                    return
                scope = next(iter(self.pending))
                rows = self.pending.pop(scope)
                self.active = scope
                prior_sig = self.synced.get(scope) if scope not in self.errors else None
            error = None
            try:
                sig = self.snapshot_signature(rows)
                if prior_sig is None or sig != prior_sig:
                    journal_reconcile_codex(rows, lambda row, wire: self.restore(
                        row, "@holy_agent_state_v1", wire, journal_failure_condition(row)),
                        self.rollout_cache.setdefault(scope, {}))
                    journal_sync(rows, self.restore, self.timeout, canceled=self.cancel.is_set)
                    # Retain the input signature: an append during this pass
                    # must trigger another pass, not be marked already read.
            except Exception as caught:
                sig = None
                detail = str(caught)
                if isinstance(caught, LinkError) and caught.evidence:
                    detail += ": " + caught.evidence
                error = type(caught).__name__ + ":" + detail[: DIAGNOSTIC_BYTES // 2]
            with self.condition:
                self.active = None
                if error:
                    self.synced.pop(scope, None)
                    self.failed += 1
                    self.errors[scope] = scope + ":" + error
                    if scope in self.pending:
                        self.merge(rows, self.pending[scope])
                    else:
                        self.retained[scope] = rows
                else:
                    if sig is not None:
                        self.synced[scope] = sig
                    self.completed += 1
                    self.last_success = int(time.time() * 1000)
                    self.errors.pop(scope, None)
                    if not self.pending and not self.errors:
                        self.oldest = None
            self.wake()

    def close(self):
        self.cancel.set()
        with self.condition:
            self.condition.notify()
        # sqlite busy_timeout is the only uncancelable region. No second DB
        # or child starts after cancellation, and every handle closes on exit.
        self.thread.join(self.timeout + TERM_SECONDS + REAP_SECONDS + 0.25)
        if self.thread.is_alive():
            raise LinkError("journal_cleanup_failed", "cleanup")


class Inventory:
    def __init__(
        self, request, collector, wake, frame_bytes, journal=None, base_scopes=None
    ):
        self.request_id = request["request_id"]
        self.scopes = request["args"]["scopes"]
        self.budget = request["budget_ms"] / 1000
        self.part_bytes = frame_bytes // 2
        self.cancel = threading.Event()
        self.queues = {scope: queue.Queue(maxsize=1) for scope in self.scopes}
        self.threads = []
        self.coverage, self.epochs = {}, {}
        self.chunks, self.rows, self.removed, self.hash = 0, 0, 0, hashlib.sha256()
        self.active_scope = None
        self.next_scope = 0
        self.journal = journal
        self.base_scopes = base_scopes or {}
        self.is_delta = base_scopes is not None
        self.next_scopes = {}
        self.next_scopes_lock = threading.Lock()
        for scope in self.scopes:
            thread = threading.Thread(
                target=self.worker, args=(scope, collector, wake), daemon=True
            )
            self.threads.append(thread)
            thread.start()

    def worker(self, scope, collector, wake):
        def put(value):
            while not self.cancel.is_set():
                try:
                    self.queues[scope].put(value, timeout=0.05)
                    wake()
                    return
                except queue.Full:
                    pass
            raise LinkError("canceled")

        epoch = None
        journal_rows = []
        base_scope = self.base_scopes.get(scope)
        digests = {}
        try:

            def row(value):
                nonlocal epoch
                epoch = value["server_epoch"]
                if self.journal and (
                    value.get("@holy_runtime")
                    or value.get("@holy_agent_state_owner_v1") == "holy"
                ):
                    staged = {
                        key: value.get(key, "")
                        for key in JOURNAL_FIELDS
                        + (
                            "socket_id",
                            "server_epoch",
                            "session_created",
                            "window_id",
                            "pid",
                            "start_time",
                        )
                    }
                    for option in JOURNAL_OPTIONS:
                        if staged[option] and not journal_valid(option, staged[option]):
                            staged.setdefault("journal_invalid", []).append(option)
                            staged[option] = ""
                    journal_rows.append(staged)
                raw = encode(value)
                sid, pid = value.get("session_id"), value.get("pane_id")
                if sid and pid:
                    pane_key = (sid, pid)
                    digest = hashlib.sha256(raw).digest()
                    digests[pane_key] = digest
                    if (
                        base_scope
                        and base_scope["epoch"] == epoch
                        and base_scope["rows"].get(pane_key) == digest
                    ):
                        return
                if len(raw) <= self.part_bytes:
                    put(("row", raw))
                else:
                    for part, offset in enumerate(range(0, len(raw), self.part_bytes)):
                        block = raw[offset : offset + self.part_bytes]
                        put(
                            (
                                "part",
                                {
                                    "part": str(part),
                                    "final": offset + len(block) == len(raw),
                                    "data": base64.b64encode(block).decode("ascii"),
                                },
                            )
                        )

            epoch = collector.collect(scope, self.cancel, self.budget, row)
            if self.journal:
                self.journal.stage(scope, journal_rows)
            if base_scope and base_scope["epoch"] == epoch:
                missing = [
                    f"{scope}\t{epoch}\t{sid}\t{pid}"
                    for (sid, pid) in sorted(set(base_scope["rows"]) - set(digests))
                ]
                for offset in range(0, len(missing), 128):
                    put(("removed", missing[offset : offset + 128]))
            with self.next_scopes_lock:
                self.next_scopes[scope] = {"epoch": epoch, "rows": digests}
            coverage = {"socket_id": scope, "status": "complete", "server_epoch": epoch}
        except (LinkError, OSError, UnicodeError, MemoryError) as error:
            code = error.code if isinstance(error, LinkError) else type(error).__name__
            coverage = {
                "socket_id": scope,
                "status": "partial" if epoch else "unavailable",
                "reason": code,
            }
            if isinstance(error, OSError):
                coverage["reason"] += ":errno=" + str(error.errno)
            if epoch:
                coverage["server_epoch"] = epoch
        try:
            put(("done", coverage))
        except LinkError:
            pass

    def close(self):
        self.cancel.set()
        for thread in self.threads:
            thread.join(TERM_SECONDS + REAP_SECONDS + 0.25)
        if any(thread.is_alive() for thread in self.threads):
            raise LinkError("child_cleanup_failed", "cleanup")


class MutationHistory:
    """One completed receipt plus a high-water mark, not an unbounded ID set.

    Replays older than the retained receipt are unknown and never dispatched.
    The app persists the original operation order and never invents a new one
    for a retry. New helpers do not claim cross-reconnect exactly-once behavior.
    """

    def __init__(self):
        self.lock = threading.Lock()
        self.order, self.identity, self.digest, self.result = 0, None, None, None

    def admit(self, request):
        order = int(request["operation_order"])
        digest = hashlib.sha256(
            encode([request["op"], request["args"], request.get("body_sha256")])
        ).hexdigest()
        with self.lock:
            if request["operation_id"] == self.identity:
                if digest != self.digest or order != self.order:
                    raise LinkError("conflict", "precondition")
                return self.result
            if order <= self.order:
                raise LinkError("outcome_unknown", "replay")
            self.order, self.identity, self.digest = (
                order,
                request["operation_id"],
                digest,
            )
            self.result = LinkError("outcome_unknown", "operation")
        return None

    def finish(self, result):
        with self.lock:
            self.result = result


class Operation:
    """Enrichment owns a worker and one output part, independent of census/I/O."""

    READS = {
        "sources.discover",
        "git.snapshot",
        "repo.origin",
        "worker.preflight",
        "mutation.reconcile",
        "board.state",
        "board.estate",
        "board.locate",
        "archive.query",
        "bridge.home",
        "bridge.probe",
        "session.inspect",
        "sessions.inspect",
        "session.probe",
        "session.createContext",
        "viewer.inspect",
        "viewers.inspect",
        "coord.wake",
        "session.notifyReceipt",
        "cleanup.status",
    }
    INTERACTIVE_READS = {
        "board.locate",
        "session.createContext",
        "session.probe",
        "mutation.reconcile",
        "cleanup.status",
        "session.notifyReceipt",
    }
    WRITES = {
        "worker.worktree",
        "roster.replace",
        "metadata.compareAndSet",
        "modelLabel.update",
        "board.action",
        "bridge.install",
        "bridge.remove",
        "session.killVerified",
        "viewer.detach",
        "session.create",
        "session.restoreRekey",
        "session.notify",
        "cleanup.unlock",
    }
    MAX_EXPANDED_GIT_STATUS_LINES = 500
    _EXECUTABLE_CACHE = {}
    _FRESHNESS_CACHE = {}
    _FRESHNESS_MAX_ENTRIES = 512
    _FRESHNESS_CHUNK_BYTES = 1048576
    _FRESHNESS_MAX_WALK = 8192
    _SELF_LSTART = None
    _CACHE_LOCK = threading.Lock()
    NOTIFY_KEYS = {
        "pane",
        "runtime",
        "expected_pid",
        "expected_pid_start",
        "expected_session",
        "instruction",
        "request_id",
        "mode",
        "expected_store",
        "working_directory",
        "bootstrap_command",
        "antigravity_command",
        "allow_failed_reload",
    }
    # Everything agent-do, coord or manna would read as the caller's own harness
    # identity (agent-do `PROBE_STRIP`, coord `THREAD_CANDIDATES`, `detect_runtime`,
    # manna's session pins). Holy's consumer is never the session that launched it.
    COORD_CONSUMER_STRIP = (
        "MANNA_SESSION_ID",
        "MANNA_SESSION_TOKEN",
        "MANNA_OPERATOR",
        "CLAUDE_SESSION_ID",
        "CLAUDE_CODE_SESSION_ID",
        "CLAUDE_THREAD_ID",
        "CLAUDE_AGENT_ID",
        "CLAUDECODE",
        "CODEX_THREAD_ID",
        "DROID_SESSION_ID",
        "FACTORY_SESSION_ID",
        "CURSOR_SESSION_ID",
        "AMP_THREAD_ID",
        "AMP_CURRENT_THREAD_ID",
        "OPENCODE_SESSION_ID",
        "OPENCODE",
        "OPENCODE_CLIENT",
        "ANTIGRAVITY_CONVERSATION_ID",
        "AGY_SESSION_ID",
        "TMUX",
        "TMUX_PANE",
        "AGENT_DO_COORD_SESSION",
        "AGENT_DO_COORD_PID",
        "AGENT_DO_COORD_PID_START",
        "AGENT_DO_COORD_RUNTIME",
        "AGENT_DO_COORD_MODEL",
        "AGENT_DO_COORD_WAKE_RUNTIMES",
    )
    COORD_WAKE_VERBS = ("list", "role", "request", "waiting", "dispatching", "outcome")
    COORD_WAKE_OUTCOMES = ("submitted", "unknown", "failed", "released")
    # The Board CLI's existing 8 MiB stdout/stderr contract (POLICY.md), which the coord CLI shares.
    COORD_WAKE_OUTPUT_BYTES = 8 * 1024 * 1024
    TARGET_KEYS = {"socket", "server_epoch", "session_id", "created", "uid"}
    READS.add("session.restoreObserve")
    INTERACTIVE_READS.add("session.restoreObserve")
    READS.add("session.restoreTarget")
    INTERACTIVE_READS.add("session.restoreTarget")
    READS.add("session.freshness")
    READS.add("session.antigravityReload")
    INTERACTIVE_READS.add("session.antigravityReload")
    ANTIGRAVITY_RELOAD_KEYS = {
        "socket",
        "session_name",
        "working_directory",
        "expected_session",
        "round",
        "request_id",
        "bootstrap_command",
    }
    # Read-only worker reap facts (`holy-roster/1`) for Holy's Sweep Done Workers sheet.
    READS.add("roster.reap")
    # The Board CLI's existing 8 MiB stdout contract: the roster carries one row per session.
    ROSTER_REAP_OUTPUT_BYTES = 8 * 1024 * 1024

    @staticmethod
    def validate(request, has_body=False):
        args = request.get("args")
        if (
            request.get("op") not in Operation.READS | Operation.WRITES
            or not isinstance(args, dict)
            or any(
                not isinstance(value, str) or "\x00" in value for value in args.values()
            )
            or type(request.get("budget_ms")) is not int
            or not 0 < request["budget_ms"] <= (1 << 31) - 1
        ):
            raise LinkError("invalid_request", "admission")
        if request["op"] in Operation.WRITES:
            try:
                uuid.UUID(request["operation_id"])
                if not re.fullmatch(r"[1-9][0-9]{0,19}", request["operation_order"]):
                    raise ValueError("invalid order")
            except (KeyError, ValueError, TypeError, AttributeError):
                raise LinkError("invalid_operation_identity", "admission")
        original = (
            args.get("original_op")
            if request["op"] == "mutation.reconcile"
            else request["op"]
        )
        if original == "sources.discover":
            if set(args) not in (set(), {"known"}) or has_body:
                raise LinkError("invalid_request", "admission")
            try:
                known = json.loads(args.get("known", "[]"))
                if not isinstance(known, list) or not all(host_socket_is_valid(scope) for scope in known):
                    raise ValueError()
            except (ValueError, TypeError):
                raise LinkError("invalid_source", "admission")
            return
        if original == "roster.replace":
            if (
                set(args)
                != (
                    {"original_op", "original_operation_id"}
                    if request["op"] == "mutation.reconcile"
                    else set()
                )
                or not has_body
            ):
                raise LinkError("invalid_roster_request", "admission")
            return
        if original in ("cleanup.status", "cleanup.unlock"):
            allowed = (
                set()
                if original == "cleanup.status"
                else {"marker", "digest", "actor", "reason"}
            )
            if request["op"] == "mutation.reconcile":
                allowed.add("original_op")
            if set(args) != allowed or has_body:
                raise LinkError("invalid_cleanup_request", "admission")
            if original == "cleanup.unlock" and (
                not re.fullmatch(
                    r"cleanup-blocked-[0-9A-Fa-f-]{36}(?:-[0-9a-f]{32})?",
                    args["marker"],
                )
                or not re.fullmatch(r"[0-9a-f]{64}", args["digest"])
            ):
                raise LinkError("invalid_cleanup_request", "admission")
            return
        if original == "worker.worktree":
            allowed = {"directory", "item", "action", "token"}
            if request["op"] == "mutation.reconcile":
                allowed |= {"original_op"}
            if (
                set(args) != allowed
                or has_body
                or not os.path.isabs(args["directory"])
                or any(ord(c) < 32 for c in args["directory"])
                or not re.fullmatch(r"mn-[0-9a-f]{6}", args["item"])
                or args["action"] not in ("prepare", "rollback", "prune")
            ):
                raise LinkError("invalid_worktree_request", "admission")
            try:
                if str(uuid.UUID(args["token"])) != args["token"]:
                    raise ValueError()
            except (ValueError, AttributeError):
                raise LinkError("invalid_worktree_token", "admission")
            return
        if original == "roster.reap":
            if (
                set(args) != {"socket"}
                or has_body
                or not re.fullmatch(r"[A-Za-z0-9_.-]{1,128}", args["socket"])
            ):
                raise LinkError("invalid_roster_request", "admission")
            return
        if original in ("bridge.home", "session.createContext"):
            if args or has_body:
                raise LinkError("invalid_bridge_request", "admission")
            return
        if original in ("bridge.probe", "bridge.install", "bridge.remove"):
            allowed = {"expected_home", "uid", "host_boot_id"}
            if original != "bridge.probe":
                allowed.add("action_id")
            if request["op"] == "mutation.reconcile":
                allowed |= {"original_op", "original_operation_id"}
            if (
                set(args) != allowed
                or not has_body
                or not os.path.isabs(args["expected_home"])
                or args["uid"] != str(os.getuid())
            ):
                raise LinkError("invalid_bridge_request", "admission")
            try:
                uuid.UUID(args["host_boot_id"])
                if "action_id" in args:
                    uuid.UUID(args["action_id"])
                if "original_operation_id" in args:
                    uuid.UUID(args["original_operation_id"])
            except (TypeError, ValueError, AttributeError):
                raise LinkError("invalid_bridge_identity", "admission")
            return
        if original == "session.create":
            allowed = {
                "socket",
                "name",
                "uid",
                "host_boot_id",
                "creation_id",
                "holy_session_id",
            }
            if request["op"] == "mutation.reconcile":
                allowed |= {"original_op", "original_operation_id"}
            if (
                set(args) != allowed
                or not has_body
                or not args["socket"]
                or not host_socket_is_valid(args["socket"])
                or not args["name"]
                or any(char in args["name"] for char in (":", "."))
                or args["uid"] != str(os.getuid())
            ):
                raise LinkError("invalid_creation_identity", "admission")
            try:
                for key in ("creation_id", "holy_session_id", "host_boot_id"):
                    uuid.UUID(args[key])
                if "original_operation_id" in args:
                    uuid.UUID(args["original_operation_id"])
            except (TypeError, ValueError, AttributeError):
                raise LinkError("invalid_creation_identity", "admission")
            return
        if original == "viewers.inspect":
            if set(args) != {"queries"} or has_body:
                raise LinkError("invalid_viewer_arguments", "admission")
            try:
                queries = json.loads(args["queries"])
                if not isinstance(queries, list) or not queries:
                    raise ValueError()
                keys = set()
                for query in queries:
                    if (
                        not isinstance(query, dict)
                        or set(query) != Operation.TARGET_KEYS | {"viewer_id", "key"}
                        or any(
                            not isinstance(v, str) or "\x00" in v
                            for v in query.values()
                        )
                    ):
                        raise ValueError()
                    Operation.validate_target(query)
                    uuid.UUID(query["viewer_id"])
                    uuid.UUID(query["key"])
                    if query["key"] in keys:
                        raise ValueError()
                    keys.add(query["key"])
            except (ValueError, TypeError, AttributeError):
                raise LinkError("invalid_viewer_arguments", "admission")
            return
        if original in ("viewer.detach", "viewer.inspect"):
            Operation.validate_target(args)
            allowed = (
                Operation.TARGET_KEYS
                | {"viewer_id"}
                | ({"original_op"} if request["op"] == "mutation.reconcile" else set())
            )
            if set(args) != allowed or has_body:
                raise LinkError("invalid_viewer_arguments", "admission")
            try:
                uuid.UUID(args["viewer_id"])
            except (TypeError, ValueError, AttributeError):
                raise LinkError("invalid_viewer_identity", "admission")
            return
        if original == "coord.wake":
            Operation.coord_wake_command(args)
            if has_body or request["op"] == "mutation.reconcile":
                raise LinkError("invalid_coord_wake_request", "admission")
            return
        if original == "session.notify":
            Operation.validate_target(args)
            allowed = Operation.TARGET_KEYS | Operation.NOTIFY_KEYS
            if request["op"] == "mutation.reconcile":
                allowed |= {"original_op", "original_operation_id"}
            # The mutation delivers; receipts and the store identity are the read operation's.
            if (
                set(args) - allowed
                or not Operation.NOTIFY_KEYS - {"expected_store", "working_directory", "bootstrap_command", "antigravity_command", "allow_failed_reload"} <= set(args)
                or has_body
                or args["mode"] != "deliver"
            ):
                raise LinkError("invalid_notify_arguments", "admission")
            try:
                value = {key: args[key] for key in args if key in Operation.NOTIFY_KEYS}
                if "antigravity_command" in value:
                    command = value.pop("antigravity_command")
                    if value["runtime"] != "antigravity" or not command.strip() or len(command.encode("utf-8")) > 32768:
                        raise NotifyError("invalid_notify_request", "admission")
                    value["bootstrap_command"] = command
                notify_request(value)
            except NotifyError as error:
                raise LinkError(error.code, "admission") from error
            return
        if original == "session.notifyReceipt":
            if (
                has_body
                or request["op"] == "mutation.reconcile"
                or args.get("mode") not in ("receipt", "store")
            ):
                raise LinkError("invalid_notify_arguments", "admission")
            try:
                notify_request(dict(args))
            except NotifyError as error:
                raise LinkError(error.code, "admission") from error
            return
        if original == "session.freshness":
            if (
                set(args) != {"queries"}
                or has_body
                or request["op"] == "mutation.reconcile"
            ):
                raise LinkError("invalid_freshness_arguments", "admission")
            Operation.parse_freshness_queries(args["queries"])
            return
        if original == "session.antigravityReload":
            if (
                set(args) - {"antigravity_command", "bootstrap_command"} != Operation.ANTIGRAVITY_RELOAD_KEYS - {"bootstrap_command"}
                or has_body
                or request["op"] == "mutation.reconcile"
                or not re.fullmatch(r"[A-Za-z0-9_.-]{1,128}", args["socket"])
                or not args["session_name"]
                or any(c in args["session_name"] for c in (":", "."))
                or not os.path.isabs(args["working_directory"])
                or not re.fullmatch(r"wrq-[0-9a-f]{1,64}", args["request_id"])
                or args["round"] not in ("2", "3")
                or not args.get("antigravity_command", args.get("bootstrap_command", "")).strip()
                or len(args.get("antigravity_command", args.get("bootstrap_command", "")).encode("utf-8"))
                    > (32768 if "antigravity_command" in args else 131072)
            ):
                raise LinkError("invalid_antigravity_reload", "admission")
            return
        if original == "sessions.inspect":
            if (
                set(args) != {"socket", "server_epoch", "uid"}
                or has_body
                or request["op"] == "mutation.reconcile"
                or not args["socket"]
                or not host_socket_is_valid(args["socket"])
                or not re.fullmatch(r"[a-f0-9]{64}", args["server_epoch"])
                or args["uid"] != str(os.getuid())
            ):
                raise LinkError("invalid_session_arguments", "admission")
            return
        if original == "session.restoreTarget":
            if (
                set(args) != {"socket", "name"}
                or has_body
                or not args["socket"]
                or not host_socket_is_valid(args["socket"])
                or not args["name"]
                or any(c in args["name"] for c in (":", "."))
            ):
                raise LinkError("invalid_recovery_target", "admission")
            return
        if original == "session.restoreObserve":
            Operation.validate_target(args)
            if (
                set(args)
                != Operation.TARGET_KEYS
                | {"attempt", "runtime", "conversation", "directory"}
                or has_body
            ):
                raise LinkError("invalid_recovery_arguments", "admission")
            try:
                restore_request(
                    args["attempt"],
                    args["runtime"],
                    args["conversation"],
                    args["directory"],
                )
            except (ValueError, TypeError, AttributeError):
                raise LinkError("invalid_recovery_arguments", "admission")
            return
        if original == "session.restoreRekey":
            Operation.validate_target(args)
            allowed = Operation.TARGET_KEYS | {"token", "attempt", "runtime", "conversation", "directory", "bootstrap"}
            if request["op"] == "mutation.reconcile":
                allowed |= {"original_op"}
            if set(args) != allowed or has_body or not re.fullmatch(r"[a-f0-9]{64}", args["token"]) or not args["bootstrap"].strip():
                raise LinkError("invalid_rekey_arguments", "admission")
            try:
                restore_request(args["attempt"], args["runtime"], args["conversation"], args["directory"])
                if args["runtime"] == "shell":
                    raise ValueError()
            except (ValueError, TypeError, AttributeError):
                raise LinkError("invalid_rekey_arguments", "admission")
            return
        if original in ("session.inspect", "session.probe", "session.killVerified"):
            Operation.validate_target(args)
            allowed = Operation.TARGET_KEYS | (
                {"original_op"} if request["op"] == "mutation.reconcile" else set()
            )
            if set(args) != allowed or has_body:
                raise LinkError("invalid_session_arguments", "admission")
            return
        if original in ("metadata.compareAndSet", "modelLabel.update"):
            Operation.validate_target(args)
            return
        if original in ("board.state", "board.estate", "board.locate", "board.action"):
            Operation.board_command(
                args, original, reconcile=request["op"] == "mutation.reconcile"
            )
            return
        if request["op"] == "archive.query":
            if args or not has_body:
                raise LinkError("invalid_archive_request", "admission")
            return
        if request["op"] == "mutation.reconcile":
            raise LinkError("unsupported_reconciliation", "admission")
        if request["op"] in ("git.snapshot", "repo.origin"):
            if (
                set(args) != {"directory"}
                or not os.path.isabs(args["directory"])
                or has_body
            ):
                raise LinkError("invalid_directory", "admission")
        elif request["op"] == "worker.preflight" and "dispatch_item" in args:
            Operation.worker_dispatch_command(args)
            if has_body:
                raise LinkError("invalid_preflight", "admission")
        elif (
            "runtime" in args
            and set(args) <= {"runtime", "command", "directory", "socket"}
            and {"runtime", "command", "directory"} <= set(args)
        ):
            socket = args.get("socket", "holy")
            if (
                not has_body
                or args["runtime"] != "antigravity"
                or not os.path.isabs(args["directory"])
                or not args["command"]
                or not socket
                or not host_socket_is_valid(socket)
            ):
                raise LinkError("invalid_preflight", "admission")
        elif (
            set(args) not in ({"directory"}, {"executable"})
            or has_body
            or ("directory" in args and not os.path.isabs(args["directory"]))
            or (
                "executable" in args
                and args["executable"] not in ("claude", "codex", "agy", "holy-shoggoth", "shoggoth", "opencode", "droid", "cursor-agent", "agent", "amp")
            )
        ):
            raise LinkError("invalid_preflight", "admission")

    @staticmethod
    def worker_dispatch_command(args):
        if (set(args) != {"dispatch_item", "directory", "runtime", "model", "level", "isolation"}
                or re.fullmatch(r"mn-[0-9a-f]{6}", args["dispatch_item"]) is None
                or not os.path.isabs(args["directory"])
                or args["runtime"] not in ("codex", "claude", "antigravity")
                or args["level"] not in ("low", "med", "high", "xhigh", "max")
                or args["isolation"] not in ("worktree", "checkout")):
            raise LinkError("invalid_preflight", "admission")
        return ["manna", "dispatch", args["dispatch_item"], "--plan-only", "--json",
                "--runtime", args["runtime"], "--model", args["model"],
                "--level", args["level"], "--isolation", args["isolation"]]

    @staticmethod
    def coord_wake_command(args):
        """The coord-wake/1 verbs as fixed argv; every value is data for agent-do's own parser."""
        allowed = {
            "directory",
            "verb",
            "consumer",
            "drop_id",
            "request_id",
            "revision",
            "after",
            "evidence",
            "waiting",
            "outcome",
            "dispatching",
        }
        if (
            set(args) - allowed
            or not {"directory", "verb", "consumer"} <= set(args)
            or not os.path.isabs(args["directory"])
            or args["verb"] not in Operation.COORD_WAKE_VERBS
            or not re.fullmatch(r"[A-Za-z0-9._:/-]{1,128}", args["consumer"])
        ):
            raise LinkError("invalid_coord_wake_request", "admission")
        verb = args["verb"]
        if verb == "list":
            if set(args) != {"directory", "verb", "consumer"}:
                raise LinkError("invalid_coord_wake_request", "admission")
            return ["coord", "drops", "--wake", "--json"]
        if verb == "role":
            if set(args) != {"directory", "verb", "consumer"}:
                raise LinkError("invalid_coord_wake_request", "admission")
            return ["coord", "role", "set", "overseer", "--territory", "."]
        if not re.fullmatch(r"drp-[0-9a-f]{1,64}", args.get("drop_id", "")):
            raise LinkError("invalid_coord_wake_request", "admission")
        command = ["coord", "drop", "wake", args["drop_id"]]
        if verb == "request":
            if set(args) - {
                "directory",
                "verb",
                "consumer",
                "drop_id",
                "revision",
                "after",
                "evidence",
            }:
                raise LinkError("invalid_coord_wake_request", "admission")
            if "revision" in args:
                if not re.fullmatch(r"[1-9][0-9]{0,9}", args["revision"]):
                    raise LinkError("invalid_coord_wake_request", "admission")
                command += ["--revision", args["revision"]]
            if "after" in args:
                if (
                    not re.fullmatch(r"wrq-[0-9a-f]{1,64}", args["after"])
                    or not args.get("evidence", "").strip()
                ):
                    raise LinkError("invalid_coord_wake_request", "admission")
                command += ["--after", args["after"], "--evidence", args["evidence"]]
            return command + ["--json"]
        if not re.fullmatch(r"wrq-[0-9a-f]{1,64}", args.get("request_id", "")):
            raise LinkError("invalid_coord_wake_request", "admission")
        command += ["--request", args["request_id"]]
        if verb == "waiting":
            if (
                set(args)
                != {"directory", "verb", "consumer", "drop_id", "request_id", "waiting"}
                or not args["waiting"].strip()
            ):
                raise LinkError("invalid_coord_wake_request", "admission")
            return command + ["--waiting", args["waiting"], "--json"]
        if verb == "dispatching":
            if (
                set(args)
                != {
                    "directory",
                    "verb",
                    "consumer",
                    "drop_id",
                    "request_id",
                    "dispatching",
                }
                or not args["dispatching"].strip()
            ):
                raise LinkError("invalid_coord_wake_request", "admission")
            return command + ["--dispatching", args["dispatching"], "--json"]
        if (
            set(args)
            != {
                "directory",
                "verb",
                "consumer",
                "drop_id",
                "request_id",
                "outcome",
                "evidence",
            }
            or args["outcome"] not in Operation.COORD_WAKE_OUTCOMES
            or not args["evidence"].strip()
        ):
            raise LinkError("invalid_coord_wake_request", "admission")
        return command + [
            "--outcome",
            args["outcome"],
            "--evidence",
            args["evidence"],
            "--json",
        ]

    @staticmethod
    def validate_target(args):
        if (
            not Operation.TARGET_KEYS.issubset(args)
            or not args["socket"]
            or not host_socket_is_valid(args["socket"])
            or not re.fullmatch(r"[a-f0-9]{64}", args["server_epoch"])
            or not re.fullmatch(r"\$[0-9]+", args["session_id"])
            or not args["created"].isdecimal()
            or args["uid"] != str(os.getuid())
        ):
            raise LinkError("invalid_target", "admission")

    def __init__(
        self,
        request,
        collector,
        wake,
        frame_bytes,
        history=None,
        cached=None,
        body=None,
    ):
        self.request_id, self.request = request["request_id"], request
        self.collector, self.wake = collector, wake
        self.cancel = threading.Event()
        self.output = queue.Queue(1)
        self.part_bytes = frame_bytes // 2
        self.deadline = time.monotonic() + request["budget_ms"] / 1000
        self.history, self.cached, self.dispatched = history, cached, False
        self.finished_execution = False
        self.body = body
        self.thread = threading.Thread(target=self.run, name="holy-operation")
        self.thread.start()

    def emit(self, kind, **values):
        while not self.cancel.is_set():
            try:
                self.output.put((kind, values), timeout=0.05)
                self.wake()
                return
            except queue.Full:
                pass
        raise LinkError("canceled", "operation")

    def command(self, arguments, mutation=False, input_data=None):
        remaining = self.deadline - time.monotonic()
        if remaining <= 0:
            raise LinkError("deadline_before_start", "operation")
        if self.cancel.is_set():
            raise LinkError("canceled_before_start", "admission")
        if mutation:
            self.collector.children.require_mutation(self.request["args"].get("socket"))
            self.dispatched = True
        result = bytearray()
        self.collector.children.run(
            arguments,
            self.cancel,
            remaining,
            result.extend,
            self.collector.environment,
            total_budget=True,
            input_data=input_data,
            cleanup_scope=self.request["args"].get("socket"),
        )
        return result.decode("utf-8", "strict")

    @staticmethod
    def require_receipt(output, expected):
        if output.strip() == expected:
            return
        if output.strip() == "HOLY_CONFLICT":
            raise LinkError("conflict", "precondition")
        # A zero CLI exit without its positive marker does not prove either
        # completion or rejection. Preserve the durable unresolved intent.
        raise LinkError("outcome_unknown", "operation")

    @staticmethod
    def _manna_core_binary(agent_do_binary):
        resolved = os.path.realpath(agent_do_binary)
        if os.path.basename(resolved) != "agent-do":
            return None
        tool_dir = os.path.join(os.path.dirname(resolved), "tools", "agent-manna")
        candidate = os.path.join(tool_dir, "target", "release", "manna-core")
        src_dir = os.path.join(tool_dir, "src")
        if not (
            os.path.isfile(candidate)
            and os.access(candidate, os.X_OK)
            and os.path.isdir(src_dir)
        ):
            return None
        try:
            built = os.stat(candidate).st_mtime
            sources = [os.path.join(tool_dir, "Cargo.toml")] + [
                os.path.join(src_dir, name)
                for name in os.listdir(src_dir)
                if name.endswith(".rs")
            ]
            if any(
                os.stat(item).st_mtime > built
                for item in sources
                if os.path.exists(item)
            ):
                return None
        except OSError:
            return None
        return candidate

    @staticmethod
    def board_command(args, op, reconcile=False):
        allowed = {"directory"}
        if "directory" in args and not os.path.isabs(args["directory"]):
            raise LinkError("invalid_directory", "admission")
        if op == "board.estate":
            command = ["manna", "estate", "--json"]
        elif op == "board.locate":
            allowed = {"id"}
            if not re.fullmatch(r"mn-[a-f0-9]{6,}", args.get("id", "")):
                raise LinkError("invalid_id", "admission")
            command = ["manna", "locate", args["id"], "--json"]
        elif op == "board.state":
            allowed = {"directory", "mode", "linked"}
            if not args.get("directory"):
                raise LinkError("missing_board", "admission")
            if args.get("mode", "full") not in ("fast", "full"):
                raise LinkError("invalid_board_arguments", "admission")
            command = ["manna", "state", "--json"]
            try:
                linked = json.loads(args.get("linked", "[]"))
                if not isinstance(linked, list) or any(
                    not isinstance(root, str) or not os.path.isabs(root) or "\0" in root
                    for root in linked
                ):
                    raise ValueError()
            except (TypeError, ValueError):
                raise LinkError("invalid_board_arguments", "admission")
            for root in dict.fromkeys(linked):
                command.extend(["--linked", root])
        else:
            allowed |= {
                "argv",
                "action_id",
                "claimant_id",
                "claimant_token",
                "root_device",
                "root_inode",
                "uid",
                "host_boot_id",
                "operator",
            }
            try:
                command = json.loads(args["argv"])
                uuid.UUID(args["action_id"])
                uuid.UUID(args["host_boot_id"])
                if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", args["claimant_id"]):
                    raise ValueError()
                if not reconcile and not args.get("claimant_token"):
                    raise ValueError()
                if (
                    args["uid"] != str(os.getuid())
                    or not args["root_device"].isdecimal()
                    or not args["root_inode"].isdecimal()
                ):
                    raise ValueError()
                if not isinstance(command, list) or any(
                    not isinstance(word, str) for word in command
                ):
                    raise ValueError()
                issue = lambda word: re.fullmatch(r"mn-[a-zA-Z0-9]+", word) is not None
                valid = (
                    len(command) == 3
                    and command[0] == "manna"
                    and command[1] in ("claim", "done", "abandon", "delete")
                    and issue(command[2])
                )
                valid |= (
                    len(command) == 4
                    and command[0] == "manna"
                    and command[1] in ("block", "unblock")
                    and all(issue(word) for word in command[2:])
                )
                valid |= (
                    len(command) == 5
                    and command[:2] == ["manna", "update"]
                    and issue(command[2])
                    and command[3] == "--type"
                    and command[4] in ("item", "dream")
                )
                valid |= command in (
                    ["manna", "sync"],
                    ["manna", "reconcile", "--fix", "--json"],
                )
                if not valid or not args.get("directory"):
                    raise ValueError()
                if "operator" in args and (
                    args["operator"] != "holy-gui" or command[:2] != ["manna", "done"]
                ):
                    raise ValueError()
            except (KeyError, ValueError, TypeError, AttributeError):
                raise LinkError("invalid_board_action", "admission")
        if reconcile:
            allowed.add("original_op")
        if set(args) - allowed:
            raise LinkError("invalid_board_arguments", "admission")
        return command

    def bounded_process(
        self,
        argv,
        limit,
        input_data=None,
        environment=None,
        descriptor=None,
        mutation=False,
        input_file=None,
        diagnostic_limit=DIAGNOSTIC_BYTES,
    ):
        remaining = self.deadline - time.monotonic()
        if remaining <= 0 or self.cancel.is_set():
            raise LinkError("deadline_before_start", "admission")
        output = bytearray()

        def accept(block):
            if len(output) + len(block) > limit:
                raise LinkError("response_too_large", "child")
            output.extend(block)

        if descriptor is not None:
            # fchdir pins the already-open directory through rename/replacement.
            # preexec_fn is deliberately avoided in this threaded helper.
            argv = [
                sys.executable,
                "-c",
                "import os,sys; f=int(sys.argv[1]); os.fchdir(f); os.close(f); os.execve(sys.argv[2],sys.argv[2:],os.environ)",
                str(descriptor),
            ] + argv
        if mutation:
            self.collector.children.require_mutation(self.request["args"].get("socket"))
            self.dispatched = True
        code, diagnostic = self.collector.children.run(
            argv,
            self.cancel,
            remaining,
            accept,
            self.collector.environment if environment is None else environment,
            total_budget=True,
            input_data=input_data,
            input_file=input_file,
            pass_fds=() if descriptor is None else (descriptor,),
            check=False,
            diagnostic_limit=diagnostic_limit,
            cleanup_scope=self.request["args"].get("socket"),
        )
        return {
            "stdout": output.decode("utf-8", "strict"),
            "stderr": diagnostic.decode("utf-8", "replace"),
            "exit_code": str(code),
        }

    @staticmethod
    def holy_operator_identity():
        path = os.path.expanduser(
            "~/Library/Application Support/org.holyghostty.app/HolyGhostty/manna-actor.json"
        )
        try:
            descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(descriptor, "rb") as stream:
                info = os.fstat(stream.fileno())
                if (
                    not stat.S_ISREG(info.st_mode)
                    or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o600
                ):
                    raise ValueError()
                content = stream.read(
                    4097
                )  # Same credential bound as Holy's identity store.
            if len(content) > 4096:
                raise ValueError()
            actor = json.loads(content)
            if not re.fullmatch(
                r"holy-[a-z0-9-]{1,75}", actor.get("session_id", "")
            ) or not re.fullmatch(r"[a-f0-9]{64}", actor.get("token", "")):
                raise ValueError()
            return actor
        except (OSError, ValueError, TypeError, AttributeError):
            raise LinkError(
                "holy_operator_credential_unavailable", "authorization"
            ) from None

    def board(self, reconcile=False):
        args = self.request["args"]
        op = args.get("original_op") if reconcile else self.request["op"]
        command = self.board_command(args, op, reconcile)
        binary = self.executable("agent-do")
        if not binary:
            raise LinkError("dependency_missing", "agent-do")
        directory = args.get("directory", os.path.expanduser("~"))
        descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            info = os.fstat(descriptor)
            identity = {
                "root_device": str(info.st_dev),
                "root_inode": str(info.st_ino),
                "uid": str(os.getuid()),
                "host_boot_id": self.collector.boot,
            }
            if op not in ("board.estate", "board.locate"):
                board = os.open(
                    ".manna",
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                    dir_fd=descriptor,
                )
                os.close(board)
            if op == "board.action" and any(
                args[key] != value for key, value in identity.items()
            ):
                raise LinkError("board_identity_changed", "precondition")
            environment = dict(self.collector.environment)
            # Do not erase agent markers: manna-core independently checks
            # ancestry and the complete inherited runtime environment.
            for key in ("MANNA_SESSION_ID", "MANNA_SESSION_TOKEN", "MANNA_OPERATOR"):
                environment.pop(key, None)
            if op == "board.action" and not reconcile:
                environment.update(
                    MANNA_SESSION_ID=args["claimant_id"],
                    MANNA_SESSION_TOKEN=args["claimant_token"],
                )
                if args.get("operator") == "holy-gui":
                    # SSH authenticates the target account. Its own existing
                    # Holy credential authenticates operator authority there;
                    # the remote caller's arbitrary label/token never does.
                    actor = self.holy_operator_identity()
                    environment.update(
                        MANNA_SESSION_ID=actor["session_id"],
                        MANNA_SESSION_TOKEN=actor["token"],
                        MANNA_OPERATOR="holy-gui",
                    )
            if reconcile or op == "board.state":
                environment["MANNA_STATE_LIVE_DRIFT"] = "0"
                if reconcile or args.get("mode") == "fast":
                    environment["MANNA_STATE_AGENT_DO"] = "none"
                else:
                    environment.setdefault("MANNA_STATE_AGENT_DO", binary)
            exec_argv = [binary] + (
                ["manna", "state", "--json"] if reconcile else command
            )
            if not reconcile and op in ("board.state", "board.locate"):
                manna_core = self._manna_core_binary(binary)
                if manna_core:
                    exec_argv = [manna_core] + command[1:]
            result = self.bounded_process(
                exec_argv,
                8 * 1024 * 1024,
                environment=environment,
                descriptor=descriptor,
                mutation=op == "board.action" and not reconcile,
                diagnostic_limit=8 * 1024 * 1024,
            )
            if reconcile:
                state = json.loads(result["stdout"])
                if result["exit_code"] != "0" or state.get("success") is not True:
                    return {"status": "unknown"}
                item = (
                    next(
                        (
                            item
                            for item in state.get("all", [])
                            if item.get("id") == command[2]
                        ),
                        None,
                    )
                    if len(command) > 2
                    else None
                )
                verb = command[1]
                applied = verb == "delete" and item is None
                if item:
                    applied |= (
                        verb == "claim"
                        and item.get("status") == "in_progress"
                        and item.get("claimed_by") == args["claimant_id"]
                    )
                    applied |= verb == "done" and item.get("status") == "done"
                    applied |= (
                        verb == "abandon"
                        and item.get("status") == "open"
                        and not item.get("claimed_by")
                    )
                    applied |= (
                        verb == "update"
                        and item.get("kind", item.get("type")) == "item"
                    )
                    applied |= verb == "block" and command[3] in item.get(
                        "blocked_by", []
                    )
                    applied |= verb == "unblock" and command[3] not in item.get(
                        "blocked_by", []
                    )
                # Sync and reconcile --fix have no unique observable postcondition.
                # Keep their lost replies unknown; never rerun them automatically.
                return {
                    "status": "applied" if applied else "unknown",
                    "stdout": "Verified from canonical Manna state" if applied else "",
                    "stderr": "",
                    "exit_code": "0" if applied else "1",
                }
            result.update(identity)
            return result
        finally:
            os.close(descriptor)

    def bridge(self, reconcile=False):
        args = self.request["args"]
        op = args.get("original_op") if reconcile else self.request["op"]
        home = os.path.realpath(os.path.expanduser("~"))
        if op != "bridge.probe":
            self.collector.children.require_mutation()  # Reconciliation may roll back configuration.
        if (
            args["expected_home"] != home
            or args["uid"] != str(os.getuid())
            or args["host_boot_id"] != self.collector.boot
        ):
            raise LinkError("bridge_identity_changed", "precondition")
        raw = self.body.read(1024 * 1024 + 1)
        if len(raw) > 1024 * 1024:
            raise LinkError("bridge_request_too_large", "admission")
        request = json.loads(raw)
        action = {
            "bridge.probe": "inspect",
            "bridge.install": "install",
            "bridge.remove": "remove",
        }[op]
        if request.get("action") != action or request.get("expectedHome") != home:
            raise LinkError("invalid_bridge_request", "admission")
        request.update(
            operationID=args.get("original_operation_id")
            if reconcile
            else self.request.get("operation_id", str(uuid.uuid4())),
            payloadDigest=self.request["body_sha256"],
            reconcile=reconcile,
            budgetMs=max(1, int((self.deadline - time.monotonic()) * 1000)),
        )
        if request.get("readiness") is True:
            # Use this execution host's launcher resolution, never a client path.
            request["readinessExecutables"] = {
                name: self.executable(name) for name in ("claude", "codex", "agy", "droid", "cursor-agent", "amp", "opencode", "holy-shoggoth")
            }
        result = self.bounded_process(
            [sys.executable, "-c", BRIDGE_PROGRAM],
            65536,
            input_data=encode(request),
            mutation=op != "bridge.probe" and not reconcile,
        )
        if result["exit_code"] != "0":
            raise LinkError("bridge_worker_failed", "operation")
        response = json.loads(result["stdout"])
        status = response.get("outcome", "applied" if response.get("ok") else "unknown")
        if status == "unknown" and (op != "bridge.probe" or reconcile):
            raise LinkError("outcome_unknown", "operation")
        result["status"] = status
        return result

    @staticmethod
    def executable(name):
        cache_key = (name, os.environ.get("PATH", ""), os.environ.get("HOME", ""))
        with Operation._CACHE_LOCK:
            cached = Operation._EXECUTABLE_CACHE.get(cache_key)
        if (
            cached
            and os.path.isabs(cached)
            and os.path.isfile(cached)
            and os.access(cached, os.X_OK)
            and (name not in ("agent", "cursor-agent") or os.path.basename(cached) != "agent"
                 or "/.local/share/cursor-agent/" in os.path.realpath(cached))
        ):
            return cached
        # The helper already runs under the SSH account's login-shell PATH.
        home = os.path.expanduser("~")
        versions = glob.glob(os.path.join(home, ".nvm/versions/node/v*"))
        versions.sort(
            key=lambda path: tuple(
                int(n) for n in re.findall(r"[0-9]+", os.path.basename(path))
            ),
            reverse=True,
        )
        candidates = [shutil.which(name)] + [
            os.path.join(path, "bin", name) for path in versions
        ]
        if name in ("cursor-agent", "agent"):
            candidates += sorted(glob.glob(os.path.join(home, ".local/share/cursor-agent/versions/*/", name)), reverse=True)
            candidates += [os.path.join(home, ".local/share/cursor-agent", name)]
        candidates += [
            os.path.join(home, folder, name)
            for folder in (
                ".volta/bin",
                ".bun/bin",
                ".opencode/bin",
                ".factory/bin",
                ".amp/bin",
                ".pyenv/shims",
                ".local/bin",
            )
        ]
        candidates += [
            os.path.join(folder, name)
            for folder in ("/opt/homebrew/bin", "/usr/local/bin")
        ]
        candidates += [
            os.path.join(home, folder, name)
            for folder in (".npm-global/bin", ".npm/bin")
        ]
        resolved = next(
            (
                path
                for path in candidates
                if path
                and os.path.isabs(path)
                and os.path.isfile(path)
                and os.access(path, os.X_OK)
                and (name != "agent" or "/.local/share/cursor-agent/" in os.path.realpath(path))
                and not any(ord(char) < 32 or ord(char) == 127 for char in path)
            ),
            "",
        )
        # Cursor ships both names. Resolve the native alias here so readiness,
        # worker preflight and restore share one executable identity.
        if not resolved and name == "cursor-agent":
            resolved = Operation.executable("agent")
        if resolved:
            with Operation._CACHE_LOCK:
                Operation._EXECUTABLE_CACHE[cache_key] = resolved
        return resolved

    @contextlib.contextmanager
    def target_lock(self):
        # Byte-range locks give distinct targets independent ordering without
        # retaining one lock file per departed session. A hash collision only
        # serializes two unrelated targets; it cannot merge their identities.
        directory = os.path.expanduser("~/.holy-host-link")
        try:
            os.mkdir(directory, 0o700)
        except FileExistsError:
            pass
        parent = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        descriptor = None
        try:
            info = os.fstat(parent)
            if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
                raise LinkError("unsafe_lock_directory", "precondition")
            # Competing first opens with O_CREAT | O_NOFOLLOW can report
            # ENOENT on macOS even after the other process created the file.
            # Elect one creator, then open its existing inode without O_CREAT.
            try:
                descriptor = os.open(
                    "operations.lock",
                    os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW,
                    0o600,
                    dir_fd=parent,
                )
            except FileExistsError:
                descriptor = os.open(
                    "operations.lock", os.O_RDWR | os.O_NOFOLLOW, dir_fd=parent
                )
            info = os.fstat(descriptor)
            if (
                not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o600
            ):
                raise LinkError("unsafe_lock_file", "precondition")
            args = self.request["args"]
            if "creation_id" in args:
                operation_id = args.get(
                    "original_operation_id", self.request.get("operation_id")
                )
                keys = [
                    encode(["creation", args["host_boot_id"], args["creation_id"]]),
                    encode(["creation-operation", args["host_boot_id"], operation_id]),
                ]
            elif "root_inode" in args:
                keys = [encode(["board", args["root_device"], args["root_inode"]])]
            else:
                keys = [
                    encode(
                        [
                            args["socket"],
                            args["server_epoch"],
                            args["session_id"],
                            args["created"],
                        ]
                    )
                ]
            offsets = sorted(
                {
                    int.from_bytes(hashlib.sha256(key).digest()[:7], "big")
                    for key in keys
                }
            )
            for offset in offsets:
                while True:
                    if self.cancel.is_set() or time.monotonic() >= self.deadline:
                        raise LinkError("deadline_before_start", "admission")
                    try:
                        fcntl.lockf(
                            descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB, 1, offset
                        )
                        break
                    except BlockingIOError:
                        self.cancel.wait(0.02)
            yield
        finally:
            if descriptor is not None:
                os.close(descriptor)
            os.close(parent)

    def target_row(self):
        args = self.request["args"]
        fields = list(
            dict.fromkeys(
                FIELDS
                + IDENTITY_FIELDS
                + ("@holy_model_label", "@holy_model_source", "pane_pid", "version")
            )
        )
        decoder = TmuxDecoder()
        fmt = "\t".join("#{q:" + field + "}" for field in fields)
        prefix = [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"])
        raw = self.command(
            prefix + ["display-message", "-p", "-t", args["session_id"] + ":", fmt]
        )
        rows = list(decoder.feed(raw.encode("utf-8")))
        decoder.finish()
        if len(rows) != 1 or len(rows[0]) != len(fields):
            raise LinkError("identity_changed", "precondition")
        row = dict(zip(fields, rows[0]))
        info = os.stat(row["socket_path"])
        epoch = host_server_epoch(
            self.collector.boot,
            row["pid"],
            row["start_time"],
            row["socket_path"],
            row["uid"],
            info,
        )
        if (
            not stat.S_ISSOCK(info.st_mode)
            or info.st_uid != os.getuid()
            or row["uid"] != args["uid"]
            or epoch != args["server_epoch"]
            or row["session_id"] != args["session_id"]
            or row["session_created"] != args["created"]
        ):
            raise LinkError("identity_changed", "precondition")
        return row

    @staticmethod
    def conjunction(conditions):
        result = "1"
        for condition in conditions:
            result = "#{&&:" + condition + "," + result + "}"
        return result

    @staticmethod
    def identity_conditions(row):
        conditions = []
        for key in ("pid", "start_time", "session_id", "session_created", "pane_id"):
            if not re.fullmatch(r"[$%]?[0-9]+", row[key]):
                raise LinkError("invalid_target", "precondition")
            conditions.append("#{==:#{" + key + "}," + row[key] + "}")
        return conditions

    def viewers_inspect(self):
        """One bracketed census per socket, with a separate verdict per viewer.

        No cached client presence authorizes attachment. Before/after session
        rows and socket incarnation must agree for each requested identity.
        """
        queries = json.loads(self.request["args"]["queries"])
        by_socket, results = {}, {}
        for query in queries:
            by_socket.setdefault(query["socket"], []).append(query)
        for socket, group in by_socket.items():
            try:
                prefix = [self.collector.tmux, "-N"] + host_socket_arguments(socket)
                fields = (
                    "pid",
                    "start_time",
                    "socket_path",
                    "uid",
                    "session_id",
                    "session_created",
                    "version",
                )

                def rows():
                    decoder = TmuxDecoder()
                    fmt = "\t".join("#{q:" + key + "}" for key in fields)
                    decoded = list(
                        decoder.feed(
                            self.command(prefix + ["list-sessions", "-F", fmt]).encode(
                                "utf-8"
                            )
                        )
                    )
                    decoder.finish()
                    if any(len(row) != len(fields) for row in decoded):
                        raise LinkError("invalid_target", "precondition")
                    mapped = [dict(zip(fields, row)) for row in decoded]
                    if len({row["session_id"] for row in mapped}) != len(mapped):
                        raise LinkError("identity_changed", "precondition")
                    return {row["session_id"]: row for row in mapped}

                before = rows()

                # Socket metadata is captured on both sides of the client read.
                def epochs(values):
                    found = {}
                    for row in values.values():
                        info = os.stat(row["socket_path"])
                        if (
                            not stat.S_ISSOCK(info.st_mode)
                            or info.st_uid != os.getuid()
                        ):
                            raise LinkError("identity_changed", "precondition")
                        found[row["session_id"]] = host_server_epoch(
                            self.collector.boot,
                            row["pid"],
                            row["start_time"],
                            row["socket_path"],
                            row["uid"],
                            info,
                        )
                    return found

                first_epochs = epochs(before)
                fmt = (
                    "\t".join(
                        "#{q:" + key + "}"
                        for key in (
                            "client_name",
                            "client_pid",
                            "client_created",
                            "session_id",
                        )
                    )
                    + "\t#{q:#{I/e:HOLY_VIEWER_ID}}"
                )
                decoder = TmuxDecoder()
                clients = list(
                    decoder.feed(
                        self.command(prefix + ["list-clients", "-F", fmt]).encode(
                            "utf-8"
                        )
                    )
                )
                decoder.finish()
                if any(len(client) != 5 for client in clients):
                    raise LinkError("invalid_viewer_identity", "precondition")
                after = rows()
                last_epochs = epochs(after)
                for query in group:
                    try:
                        row = before.get(query["session_id"])
                        if (
                            not row
                            or row != after.get(query["session_id"])
                            or row["uid"] != query["uid"]
                            or row["session_created"] != query["created"]
                            or first_epochs.get(query["session_id"])
                            != query["server_epoch"]
                            or last_epochs.get(query["session_id"])
                            != query["server_epoch"]
                        ):
                            raise LinkError("identity_changed", "precondition")
                        version = re.match(r"([0-9]+)\.([0-9]+)", row["version"])
                        if not version or tuple(map(int, version.groups())) < (3, 8):
                            raise LinkError(
                                "viewer_identity_unsupported", "precondition"
                            )
                        matching = [
                            client
                            for client in clients
                            if client[4] == query["viewer_id"]
                        ]
                        if len(matching) > 1:
                            raise LinkError("ambiguous_viewer", "precondition")
                        result = {"status": "prepared"}
                        if matching:
                            name, pid, created, session_id, _ = matching[0]
                            if session_id != query["session_id"]:
                                raise LinkError("viewer_moved", "precondition")
                            if (
                                not re.fullmatch(r"/dev/[A-Za-z0-9/_-]+", name)
                                or not pid.isdecimal()
                                or not created.isdecimal()
                            ):
                                raise LinkError(
                                    "invalid_viewer_identity", "precondition"
                                )
                            result = {
                                "status": "attached",
                                "client_name": name,
                                "client_pid": pid,
                                "client_created": created,
                            }
                        results[query["key"]] = result
                    except LinkError as error:
                        results[query["key"]] = {
                            "error": error.code,
                            "stage": error.stage,
                        }
            except (LinkError, OSError) as error:
                for query in group:
                    results[query["key"]] = {
                        "error": error.code
                        if isinstance(error, LinkError)
                        else "identity_unavailable",
                        "stage": error.stage
                        if isinstance(error, LinkError)
                        else "precondition",
                    }
        return {"viewers": encode(results).decode("utf-8")}

    def viewer_inspect(self):
        """Read-only preparation/attachment proof for the pane pool."""
        args = self.request["args"]
        row = self.target_row()
        version = re.match(r"([0-9]+)\.([0-9]+)", row["version"])
        if not version or tuple(map(int, version.groups())) < (3, 8):
            raise LinkError("viewer_identity_unsupported", "precondition")
        prefix = [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"])
        fields = ("client_name", "client_pid", "client_created", "session_id")
        fmt = (
            "\t".join("#{q:" + key + "}" for key in fields)
            + "\t#{q:#{I/e:HOLY_VIEWER_ID}}"
        )
        decoder = TmuxDecoder()
        clients = list(
            decoder.feed(
                self.command(prefix + ["list-clients", "-F", fmt]).encode("utf-8")
            )
        )
        decoder.finish()
        if any(len(client) != 5 for client in clients):
            raise LinkError("invalid_viewer_identity", "precondition")
        matching = [client for client in clients if client[4] == args["viewer_id"]]
        if len(matching) > 1:
            raise LinkError("ambiguous_viewer", "precondition")
        self.target_row()  # Reject server/session replacement during inspection.
        if not matching:
            return {"status": "prepared"}
        name, pid, created, session_id, _ = matching[0]
        if session_id != args["session_id"]:
            raise LinkError("viewer_moved", "precondition")
        if (
            not re.fullmatch(r"/dev/[A-Za-z0-9/_-]+", name)
            or not pid.isdecimal()
            or not created.isdecimal()
        ):
            raise LinkError("invalid_viewer_identity", "precondition")
        return {
            "status": "attached",
            "client_name": name,
            "client_pid": pid,
            "client_created": created,
        }

    def viewer_detach(self, reconcile=False):
        args = self.request["args"]
        if not self.session_presence():
            return {"status": "applied", "outcome": "already_absent"}
        try:
            row = self.target_row()
        except LinkError as error:
            # display-message can succeed with no target row when the session
            # was reaped after our census. Only fresh same-server absence
            # resolves that race; CLI/transport failures remain errors.
            if error.code == "identity_changed" and not self.session_presence():
                return {"status": "applied", "outcome": "already_absent"}
            raise
        version = re.match(r"([0-9]+)\.([0-9]+)", row["version"])
        if not version or tuple(map(int, version.groups())) < (3, 8):
            # I/e exposes each terminal client's own environment from 3.8.
            # Older servers cannot prove token ownership; never broad-detach.
            raise LinkError("viewer_identity_unsupported", "precondition")
        prefix = [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"])
        decoder = TmuxDecoder()
        fields = ("client_name", "client_pid", "client_created", "session_id")
        fmt = (
            "\t".join("#{q:" + key + "}" for key in fields)
            + "\t#{q:#{I/e:HOLY_VIEWER_ID}}"
        )
        raw = self.command(prefix + ["list-clients", "-F", fmt])
        clients = list(decoder.feed(raw.encode("utf-8")))
        decoder.finish()
        if any(len(client) != 5 for client in clients):
            raise LinkError("invalid_viewer_identity", "precondition")
        matching = [
            client
            for client in clients
            if client[3] == args["session_id"] and client[4] == args["viewer_id"]
        ]
        if len(matching) > 1:
            raise LinkError("ambiguous_viewer", "precondition")
        if not matching:
            if not self.session_presence():
                return {"status": "applied", "outcome": "already_absent"}
            return {"status": "applied", "outcome": "already_detached"}
        if reconcile:
            return {"status": "unknown"}
        name, pid, created, session_id, token = matching[0]
        if (
            not re.fullmatch(r"/dev/[A-Za-z0-9/_-]+", name)
            or not pid.isdecimal()
            or not created.isdecimal()
        ):
            raise LinkError("invalid_viewer_identity", "precondition")
        own_client = self.conjunction(
            [
                "#{==:#{client_name}," + name + "}",
                "#{==:#{client_pid}," + pid + "}",
                "#{==:#{client_created}," + created + "}",
                # L: retains the outer target's session context. client_session
                # is the actual loop client's current session, including moves.
                "#{==:#{client_session},#{session_name}}",
                "#{==:#{I/e:HOLY_VIEWER_ID}," + token + "}",
            ]
        )
        owns = "#{==:#{L:#{?" + own_client + ",OWNED,}},OWNED}"
        condition = self.conjunction(self.identity_conditions(row) + [owns])
        output = self.command(
            prefix
            + [
                "if-shell",
                "-F",
                "-t",
                row["pane_id"],
                condition,
                "detach-client -t "
                + journal_quote(name)
                + " ; display-message -p HOLY_DETACHED",
                "display-message -p HOLY_CONFLICT",
            ],
            mutation=True,
        )
        self.require_receipt(output, "HOLY_DETACHED")
        return {"status": "applied", "outcome": "detached"}

    def session_presence(self):
        args = self.request["args"]
        prefix = [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"])
        fields = ("socket_path", "pid", "start_time", "uid")
        fmt = "\t".join("#{q:" + field + "}" for field in fields)
        # Bracket the session census with server-only probes. Unlike list-panes,
        # these can identify a live server after its last session was reaped.
        for index in range(2):
            decoder = TmuxDecoder()
            raw = self.command(prefix + ["display-message", "-p", fmt])
            rows = list(decoder.feed(raw.encode("utf-8")))
            decoder.finish()
            if len(rows) != 1 or len(rows[0]) != len(fields):
                raise LinkError("server_identity_unavailable", "precondition")
            path, pid, started, uid = rows[0]
            info = os.stat(path)
            if (
                not stat.S_ISSOCK(info.st_mode)
                or info.st_uid != os.getuid()
                or uid != args["uid"]
                or not pid.isdecimal()
                or not started.isdecimal()
            ):
                raise LinkError("invalid_server_identity", "precondition")
            epoch = host_server_epoch(self.collector.boot, pid, started, path, uid, info)
            if epoch != args["server_epoch"]:
                raise LinkError("identity_changed", "precondition")
            if index == 0:
                decoder = TmuxDecoder()
                raw = self.command(prefix + ["list-sessions", "-F", "#{q:session_id}\t#{q:session_created}"])
                members = list(decoder.feed(raw.encode("utf-8")))
                decoder.finish()
        if any(
            len(member) != 2
            or not re.fullmatch(r"\$[0-9]+", member[0])
            or not member[1].isdecimal()
            for member in members
        ) or len({m[0] for m in members}) != len(members):
            raise LinkError("invalid_tmux_identity", "precondition")
        matching = [member for member in members if member[0] == args["session_id"]]
        if matching and matching[0][1] != args["created"]:
            raise LinkError("identity_changed", "precondition")
        # A failed command above propagates, never becoming absence authority.
        return bool(matching)

    def socket_rows(self):
        args = self.request["args"]
        epoch, members, _ = self.collector.census(
            args["socket"], self.cancel, self.deadline - time.monotonic()
        )
        if epoch != args["server_epoch"]:
            raise LinkError("identity_changed", "precondition")
        if not members:
            return {}
        fields = (
            "session_id",
            "session_created",
            "session_name",
            "pane_id",
            "pane_current_path",
            "pane_pid",
            "uid",
        )
        decoder = TmuxDecoder()
        fmt = "\t".join("#{q:" + field + "}" for field in fields)
        raw = self.command(
            [
                self.collector.tmux,
                "-N",
                *host_socket_arguments(args["socket"]),
                "list-sessions",
                "-F",
                fmt,
            ]
        )
        rows = list(decoder.feed(raw.encode("utf-8")))
        decoder.finish()
        if any(len(row) != len(fields) for row in rows):
            raise LinkError("identity_changed", "precondition")
        mapped = {}
        for row in rows:
            item = dict(zip(fields, row))
            if item["uid"] != args["uid"] or item["session_id"] in mapped:
                raise LinkError("identity_changed", "precondition")
            # Active pane, cwd and process changes do not replace the session.
            mapped[item["session_id"]] = (
                item["session_created"],
                item["session_name"],
            )
        if set(mapped.items()) != {(m[0], mapped.get(m[0])) for m in members} or any(
            mapped.get(m[0], (None,))[0] != m[1] for m in members
        ):
            raise LinkError("identity_changed", "precondition")
        return mapped

    def sessions_inspect(self):
        args = self.request["args"]
        for attempt in range(2):
            before = self.socket_rows()
            if not before:
                return {"sessions": "{}"}
            output = self.command(
                [
                    "/bin/zsh",
                    "-c",
                    INSPECT_PROGRAM,
                    "holy-session-inspect",
                    args["socket"],
                    "",
                    "1",
                    "",
                    "1",
                ]
            )
            after = self.socket_rows()
            if before == after:
                break
        else:
            raise LinkError("identity_changed", "precondition")
        parsed = {}
        for line in output.splitlines():
            if not line:
                continue
            if "\t" not in line:
                raise LinkError("identity_changed", "precondition")
            session_id, row_line = line.split("\t", 1)
            if session_id in parsed:
                raise LinkError("identity_changed", "precondition")
            parsed[session_id] = row_line + "\n"
        if set(parsed) != set(before):
            raise LinkError("identity_changed", "precondition")
        return {"sessions": encode(parsed).decode("utf-8")}

    def reap_process(
        self, arguments, limit, environment, *, inventory=b"", mutation=False
    ):
        # The collector-bearing bundle exceeds Linux's per-argument limit.
        # Stream its trusted bytes before any inventory, rather than using -c
        # for the whole source. The small loader consumes exactly that prefix.
        source = REAP_PROGRAM.encode("utf-8")
        loader = "import sys; exec(compile(sys.stdin.buffer.read(int(sys.argv.pop(1))), '<holy-host-reap>', 'exec'))"
        return self.bounded_process(
            [sys.executable, "-B", "-c", loader, str(len(source))] + arguments,
            limit,
            input_data=source + inventory,
            environment=environment,
            mutation=mutation,
        )

    def worker_worktree(self):
        args = self.request["args"]
        environment = dict(self.collector.environment)
        if self.request["op"] == "mutation.reconcile":
            binary = shutil.which("agent-do", path=environment.get("PATH"))
            if binary:
                environment["HOLY_REAP_AGENT_DO"] = binary
            result = self.reap_process(
                [
                    "--worktree-action",
                    args["action"],
                    "--reconcile",
                    "--board-root",
                    args["directory"],
                    "--item",
                    args["item"],
                    "--token",
                    args["token"],
                ],
                65536,
                environment,
                mutation=False,
            )
            if result["exit_code"] != "0":
                return {"status": "unknown"}
            try:
                reconciled = json.loads(result["stdout"])
            except ValueError:
                return {"status": "unknown"}
            if not isinstance(reconciled, dict) or reconciled.get("status") not in (
                "applied",
                "not_applied",
                "unknown",
            ):
                return {"status": "unknown"}
            return {k: str(v) for k, v in reconciled.items()}
        environment["HOLY_REAP_AGENT_DO"] = self.executable("agent-do")
        result = self.reap_process(
            [
                "--worktree-action",
                args["action"],
                "--board-root",
                args["directory"],
                "--item",
                args["item"],
                "--token",
                args["token"],
            ],
            65536,
            environment,
            mutation=True,
        )
        # Report the actual failure; callers never substitute the board root.
        return result

    def roster_reap(self):
        """Run the shared reap policy over this helper's own complete census. Reads only:
        no tmux write, no presence renewal (Coord peers --observe, the drops ledger file)."""
        socket_name = self.request["args"]["socket"]
        rows = []
        self.collector.collect(
            socket_name, self.cancel, self.deadline - time.monotonic(), rows.append
        )
        environment = dict(self.collector.environment)
        for key in self.COORD_CONSUMER_STRIP:
            environment.pop(key, None)
        binary = self.executable("agent-do")
        if binary:
            environment["HOLY_REAP_AGENT_DO"] = binary
        result = self.reap_process(
            ["--json", "--socket", socket_name, "--inventory-stdin"],
            self.ROSTER_REAP_OUTPUT_BYTES,
            environment,
            inventory=json.dumps(rows).encode("utf-8"),
        )
        return {"roster": result["stdout"], "exit_code": result["exit_code"]}

    def session(self, reconcile=False):
        args = self.request["args"]
        op = args.get("original_op") if reconcile else self.request["op"]
        present = self.session_presence()
        if reconcile:
            return {
                "status": "unknown" if present else "applied",
                "outcome": "already_absent",
            }
        if op == "session.probe":
            return {"status": "present" if present else "absent"}
        if not present:
            if op == "session.killVerified":
                return {"status": "applied", "outcome": "already_absent"}
            raise LinkError("identity_changed", "precondition")
        row = self.target_row()
        if op == "session.inspect":
            # Fixed classifier shared with local discovery. Target names are
            # data; every query uses the immutable ID. Publish only if the
            # target and selected pane still match the before observation.
            output = self.command(
                [
                    "/bin/zsh",
                    "-c",
                    INSPECT_PROGRAM,
                    "holy-session-inspect",
                    args["socket"],
                    row["session_name"],
                    "1",
                    args["session_id"],
                ]
            )
            after = self.target_row()
            if any(
                row[key] != after[key]
                for key in ("session_name", "pane_id", "pane_current_path", "pane_pid")
            ):
                raise LinkError("identity_changed", "precondition")
            return {"stdout": output}
        output = self.command(
            [
                self.collector.tmux,
                "-N",
                *host_socket_arguments(args["socket"]),
                "if-shell",
                "-F",
                "-t",
                row["pane_id"],
                self.conjunction(self.identity_conditions(row)),
                "kill-session -t "
                + row["session_id"]
                + " ; display-message -p HOLY_KILLED",
                "display-message -p HOLY_CONFLICT",
            ],
            mutation=True,
        )
        # kill-session destroys synchronously. This marker is queued after
        # destruction, even when the last session causes server shutdown.
        # Lost marker/reply remains unknown; never infer absence from stderr.
        self.require_receipt(output, "HOLY_KILLED")
        return {"status": "applied", "outcome": "killed"}

    def coord_wake(self):
        """Run one coord-wake/1 verb in the pinned board root as Holy's consumer identity. Reads and ledger writes alike go through agent-do's own lock and idempotency."""
        args = self.request["args"]
        command = self.coord_wake_command(args)
        binary = self.executable("agent-do")
        if not binary:
            raise LinkError("dependency_missing", "agent-do")
        descriptor = os.open(
            args["directory"], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        )
        try:
            environment = dict(self.collector.environment)
            for key in self.COORD_CONSUMER_STRIP:
                environment.pop(key, None)
            # The helper is the consumer's process on this host: coord verifies
            # its presence by pid and start time, so a dead helper lapses.
            with Operation._CACHE_LOCK:
                self_lstart = Operation._SELF_LSTART
            if not self_lstart:
                self_lstart = notify_ps(os.getpid(), "lstart", self.deadline) or ""
                if self_lstart:
                    with Operation._CACHE_LOCK:
                        Operation._SELF_LSTART = self_lstart
            environment.update(
                AGENT_DO_COORD_SESSION=args["consumer"],
                AGENT_DO_COORD_PID=str(os.getpid()),
                AGENT_DO_COORD_PID_START=self_lstart,
                AGENT_DO_COORD_RUNTIME="other",
                AGENT_DO_COORD_WAKE_RUNTIMES="claude,antigravity,codex,opencode",
            )
            result = self.bounded_process(
                [binary] + command,
                self.COORD_WAKE_OUTPUT_BYTES,
                environment=environment,
                descriptor=descriptor,
                diagnostic_limit=self.COORD_WAKE_OUTPUT_BYTES,
            )
            result.update(
                verb=args["verb"],
                consumer=args["consumer"],
                host=socket.gethostname(),
                helper_pid=str(os.getpid()),
            )
            return result
        finally:
            os.close(descriptor)

    def session_notify(self, reconcile=False):
        """Deliver Coord's fixed instruction through the runtime's inbox socket after re-checking the exact pinned recipient."""
        args = self.request["args"]
        request = {key: args[key] for key in args if key in self.NOTIFY_KEYS}
        if reconcile:
            # After a lost reply only this host's own send record speaks. The
            # live target is not consulted: it may be gone, and whatever the
            # terminal shows now says nothing about this request.
            receipt = {"mode": "receipt", "request_id": request["request_id"]}
            if request.get("expected_store"):
                receipt["expected_store"] = request["expected_store"]
            result = notify_execute(
                receipt, [], self.collector.environment, self.deadline
            )
            if result["status"] == "submitted":
                return dict(result, status="applied", outcome="submitted")
            if result["status"] == "not_sent":
                return dict(result, status="not_applied", outcome="not_sent")
            return dict(result, status="unknown")
        if "antigravity_command" in request:
            # Validate the bounded caller command; bundled source is host-owned.
            request["bootstrap_command"] = request.pop("antigravity_command")
        row = self.target_row()
        request["tmux_session_id"] = row["session_id"]
        prefix = [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"])

        def dispatching():
            self.collector.children.require_mutation(args["socket"])
            self.dispatched = True

        reload_source = None
        if "antigravity_command" in args:
            reload_source = " ".join(tmux_source_word(word) for word in [
                "respawn-pane", "-k", "-t", request["pane"], "-c", request["working_directory"],
                self.antigravity_reload_bootstrap(request["bootstrap_command"], request["working_directory"]),
            ]) + "\n"
        result = notify_execute(
            request, prefix, self.collector.environment, self.deadline, dispatching, reload_source=reload_source
        )
        if result["status"] == "not_sent":
            # A refused precondition, a sealed request or a connection that never opened: nothing was written.
            raise LinkError(result["reason"], "precondition")
        if result["status"] == "unknown":
            raise LinkError("outcome_unknown", "operation")
        return dict(result, status="applied", outcome="submitted")

    def notify_receipt(self):
        """What this host's send record says about one request, or the record store's identity. Never touches a session."""
        return notify_execute(
            dict(self.request["args"]), [], self.collector.environment, self.deadline
        )

    @staticmethod
    def parse_freshness_queries(raw):
        if not isinstance(raw, str):
            raise LinkError("invalid_freshness_arguments", "admission")
        if not raw:
            return []
        items = raw.split(",")
        if len(items) > 256:
            raise LinkError("invalid_freshness_arguments", "admission")
        parsed, seen = [], set()
        for item in items:
            parts = item.split("|")
            if (
                len(parts) != 2
                or parts[0] not in ("claude", "codex", "antigravity")
                or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", parts[1])
            ):
                raise LinkError("invalid_freshness_arguments", "admission")
            pair = (parts[0], parts[1])
            if pair not in seen:
                seen.add(pair)
                parsed.append(pair)
        return parsed

    @staticmethod
    def _freshness_int(value):
        if type(value) is int:
            return value
        if isinstance(value, str):
            trimmed = value.strip()
            if re.fullmatch(r"-?[0-9]{1,18}", trimmed):
                return int(trimmed)
        return None

    @classmethod
    def _freshness_observation(cls, line, runtime):
        if runtime == "claude":
            if b"compact_boundary" not in line and b'"usage"' not in line:
                return None
        elif runtime == "codex":
            if b'"compacted"' not in line and b"token_count" not in line:
                return None
        elif runtime == "antigravity":
            if (
                b"CHECKPOINT" not in line
                and b"CONTEXT_SUMMARY" not in line
                and b"input_tokens" not in line
            ):
                return None
        else:
            return None
        try:
            row = json.loads(line)
        except (ValueError, UnicodeError):
            return None
        if not isinstance(row, dict):
            return None
        kind = row.get("type")
        if runtime == "claude":
            if kind == "system" and row.get("subtype") == "compact_boundary":
                meta = row.get("compactMetadata")
                post = (
                    cls._freshness_int(meta.get("postTokens"))
                    if isinstance(meta, dict)
                    else None
                )
                return ("compaction", post)
            if kind == "assistant" and row.get("isSidechain") is not True:
                msg = row.get("message")
                usage = msg.get("usage") if isinstance(msg, dict) else None
                if isinstance(usage, dict):
                    nums = [
                        cls._freshness_int(usage.get(k))
                        for k in (
                            "input_tokens",
                            "cache_creation_input_tokens",
                            "cache_read_input_tokens",
                        )
                    ]
                    present = [n for n in nums if n is not None]
                    if present:
                        return ("context", sum(present))
        elif runtime == "codex":
            if kind == "compacted":
                return ("compaction", None)
            if kind == "event_msg":
                payload = row.get("payload")
                if isinstance(payload, dict) and payload.get("type") == "token_count":
                    info = payload.get("info")
                    last = (
                        info.get("last_token_usage") if isinstance(info, dict) else None
                    )
                    inp = (
                        cls._freshness_int(last.get("input_tokens"))
                        if isinstance(last, dict)
                        else None
                    )
                    if inp is not None:
                        return ("context", inp)
        elif runtime == "antigravity":
            if kind in ("CHECKPOINT", "CONTEXT_SUMMARY"):
                return ("compaction", None)
            if kind == "PLANNER_RESPONSE":
                inp = cls._freshness_int(row.get("input_tokens"))
                if inp is not None:
                    cache = cls._freshness_int(row.get("cache_read_tokens")) or 0
                    return ("context", inp + cache)
        return None

    @classmethod
    def _resolve_transcript_path(cls, home, runtime, conversation):
        if runtime == "antigravity":
            return os.path.join(
                home,
                ".gemini",
                "antigravity-cli",
                "brain",
                conversation,
                ".system_generated",
                "logs",
                "transcript.jsonl",
            )
        root = (
            os.path.join(home, ".claude", "projects")
            if runtime == "claude"
            else os.path.join(home, ".codex", "sessions")
        )
        max_level = 2 if runtime == "claude" else 4
        if not os.path.isdir(root) or os.path.islink(root):
            return None
        visited, candidates, stack = 0, [], [(root, 1)]
        while stack:
            current, level = stack.pop()
            try:
                with os.scandir(current) as it:
                    entries = sorted(it, key=lambda e: e.name, reverse=True)
            except OSError:
                continue
            for entry in entries:
                if entry.name.startswith("."):
                    continue
                visited += 1
                if visited > cls._FRESHNESS_MAX_WALK:
                    return None
                try:
                    if entry.is_symlink():
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        if level < max_level:
                            stack.append((entry.path, level + 1))
                        continue
                    if not entry.is_file(follow_symlinks=False):
                        continue
                except OSError:
                    continue
                name = entry.name
                matched = (
                    (name == conversation + ".jsonl")
                    if runtime == "claude"
                    else (
                        name == conversation + ".jsonl"
                        or name.endswith("-" + conversation + ".jsonl")
                    )
                )
                if matched:
                    candidates.append(entry.path)
                    if len(candidates) > 1:
                        return None
        return candidates[0] if len(candidates) == 1 else None

    def session_freshness(self):
        queries = self.parse_freshness_queries(self.request["args"]["queries"])
        home = (
            self.collector.environment.get("HOME") or pwd.getpwuid(os.getuid()).pw_dir
        )
        results = {}
        for runtime, conversation in queries:
            if self.cancel.is_set() or time.monotonic() >= self.deadline:
                raise LinkError(
                    "read_timed_out" if not self.cancel.is_set() else "canceled",
                    "operation",
                )
            key = (home, runtime, conversation)
            with self._CACHE_LOCK:
                cached = (
                    dict(self._FRESHNESS_CACHE[key])
                    if key in self._FRESHNESS_CACHE
                    else None
                )
            path = (
                cached["path"]
                if cached
                else self._resolve_transcript_path(home, runtime, conversation)
            )
            if not path:
                continue
            try:
                st = os.lstat(path)
                if not stat.S_ISREG(st.st_mode):
                    raise OSError("not regular file")
            except OSError:
                with self._CACHE_LOCK:
                    self._FRESHNESS_CACHE.pop(key, None)
                continue
            if (
                cached is None
                or (st.st_dev, st.st_ino) != (cached["dev"], cached["ino"])
                or st.st_size < cached["offset"]
            ):
                state = {
                    "path": path,
                    "dev": st.st_dev,
                    "ino": st.st_ino,
                    "offset": 0,
                    "partial": b"",
                    "compactions": 0,
                    "context_tokens": None,
                }
            else:
                state = cached
            if st.st_size > state["offset"]:
                try:
                    with open(path, "rb") as handle:
                        handle.seek(state["offset"])
                        while True:
                            if (
                                self.cancel.is_set()
                                or time.monotonic() >= self.deadline
                            ):
                                raise LinkError(
                                    "read_timed_out"
                                    if not self.cancel.is_set()
                                    else "canceled",
                                    "operation",
                                )
                            chunk = handle.read(self._FRESHNESS_CHUNK_BYTES)
                            if not chunk:
                                break
                            state["offset"] += len(chunk)
                            buf = state["partial"] + chunk
                            lines = buf.split(b"\n")
                            state["partial"] = lines.pop()
                            for raw_line in lines:
                                obs = self._freshness_observation(raw_line, runtime)
                                if obs is None:
                                    continue
                                if obs[0] == "compaction":
                                    state["compactions"] += 1
                                    if obs[1] is not None:
                                        state["context_tokens"] = obs[1]
                                elif obs[0] == "context":
                                    state["context_tokens"] = obs[1]
                except OSError:
                    continue
            with self._CACHE_LOCK:
                if (
                    key not in self._FRESHNESS_CACHE
                    and len(self._FRESHNESS_CACHE) >= self._FRESHNESS_MAX_ENTRIES
                ):
                    self._FRESHNESS_CACHE.pop(next(iter(self._FRESHNESS_CACHE)))
                self._FRESHNESS_CACHE[key] = state
            ctx = (
                "" if state["context_tokens"] is None else str(state["context_tokens"])
            )
            results[runtime + "|" + conversation] = f"{state['compactions']}|{ctx}"
        return results

    @staticmethod
    def _is_antigravity_placeholder(after_prompt, cursor_x=None):
        trimmed = after_prompt.strip()
        if not trimmed:
            return True
        if cursor_x is not None and cursor_x > 4:
            return False
        return bool(re.search(r"\(shift\+tab\s+to\s+cycle\)\Z", trimmed, re.IGNORECASE))

    @classmethod
    def _inspect_antigravity_screen(cls, screen, cursor_x=None):
        lines = screen.replace("\r\n", "\n").split("\n")
        while lines and not lines[-1].strip():
            lines.pop()
        window = lines[-24:]
        dividers = [
            idx
            for idx, line in enumerate(window)
            if len(line.strip()) >= 10 and all(ch == "\u2500" for ch in line.strip())
        ]
        if len(dividers) < 2:
            return "prompt box is not idle"
        top, bottom = dividers[-2], dividers[-1]
        if bottom <= top + 1:
            return "prompt box is not idle"
        prompt_lines = window[top + 1 : bottom]
        first = prompt_lines[0].strip() if prompt_lines else ""
        if len(prompt_lines) > 1:
            if not (first.startswith(">") or first.startswith("\u276f")):
                return "unsent draft in prompt"
            fragments = [first[1:].strip()] + [ln.strip() for ln in prompt_lines[1:]]
            joined = " ".join(frag for frag in fragments if frag)
            if not joined or not cls._is_antigravity_placeholder(joined, cursor_x):
                return "unsent draft in prompt"
        else:
            if not (first.startswith(">") or first.startswith("\u276f")):
                return "prompt box is not idle"
            if not cls._is_antigravity_placeholder(first[1:], cursor_x):
                return "unsent draft in prompt"
        footer = "\n".join(window[bottom + 1 :])
        if re.search(r"(?i)\besc\s+to\s+cancel\b", footer):
            return "turn still running"
        if re.search(r"(?i)\b[1-9][0-9]*\s+tasks?(?:\(s\))?\b", footer) or "/tasks" in footer:
            return "background tasks still running"
        return None

    def antigravity_reload_bootstrap(self, command, directory):
        """Compose on the execution host; no viewing-Mac bundle paths cross SSH."""
        tmux = shlex.quote(self.collector.tmux)
        lines = ["unset " + " ".join(CREATION_SESSION_IDENTITY_KEYS),
                 tmux + ' set-option -pq -t "$TMUX_PANE" @holy_agent_state_owner_v1 holy',
                 tmux + ' set-option -pq -t "$TMUX_PANE" @holy_runtime antigravity']
        database = self.collector.environment.get("HOLY_HOST_STATE_DATABASE", "")
        if database:
            lines.append(tmux + ' set-option -pq -t "$TMUX_PANE" @holy_host_state_db_v1 ' + shlex.quote(database))
        launch = shlex.join([sys.executable, "-c", ANTIGRAVITY_PROGRAM, "launch", "--command", command,
                             "--directory", directory, "--tmux", self.collector.tmux])
        # Failed ownership setup must not run the provider under another owner.
        script = " && ".join(lines + [launch])
        script += '; holy_status=$?; if [ "$holy_status" -ne 0 ]; then '
        script += 'printf "\\n[holy] command exited with status %s; keeping shell open in %s\\n" "$holy_status" "$PWD"; '
        script += 'fi; exec "${SHELL:-/bin/zsh}" -l'
        return "sh -c " + shlex.quote(script)

    def session_antigravity_reload(self):
        args = self.request["args"]
        expected = args["expected_session"].strip().lower()
        try:
            if str(uuid.UUID(expected)) != expected:
                raise ValueError()
        except ValueError:
            return {"outcome": "not_sent", "reason": "the Antigravity conversation UUID is invalid"}
        home = self.collector.environment.get("HOME") or pwd.getpwuid(os.getuid()).pw_dir
        send_dir = os.path.join(home, ".agent-do", "holy", "fresh-lead-sends")
        record_path = os.path.join(send_dir, f"{args['request_id']}.json")
        if os.path.exists(record_path):
            return {"outcome": "unknown", "evidence": f"request {args['request_id']} already recorded"}

        tmux_prefix = [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"])
        target = f"={args['session_name']}:"
        fmt = "#{pane_id}\x1f#{pane_pid}\x1f#{pane_dead}\x1f#{pane_in_mode}\x1f#{@holy_agent_state_v1}\x1f#{@holy_harness_identity_v1}\x1f#{cursor_x}"
        try:
            list_out = self.command(tmux_prefix + ["list-panes", "-s", "-t", target, "-F", fmt])
        except LinkError:
            return {"outcome": "not_sent", "reason": "the fresh lead's tmux pane could not be inspected"}
        rows = [row for row in list_out.splitlines() if row]
        if len(rows) != 1:
            return {"outcome": "not_sent", "reason": "expected one pane in tmux session"}
        fields = rows[0].split("\x1f")
        if len(fields) not in (6, 7) or not re.fullmatch(r"%[0-9]+", fields[0]):
            return {"outcome": "not_sent", "reason": "pane state could not be read"}
        try:
            pid = int(fields[1])
            if pid <= 1:
                raise ValueError()
            cursor_x = int(fields[6]) if len(fields) == 7 and fields[6] else None
        except ValueError:
            return {"outcome": "not_sent", "reason": "pane state could not be read"}
        if fields[2] == "1":
            return {"outcome": "not_sent", "reason": "pane process has exited"}
        if fields[3] != "0":
            return {"outcome": "not_sent", "reason": "pane is in scroll/copy mode"}
        state_parts = fields[4].split("|")
        if len(state_parts) != 7 or state_parts[0] != "v1":
            return {"outcome": "not_sent", "reason": "no lifecycle register on pane"}
        if state_parts[1] not in ("gemini", "antigravity"):
            return {"outcome": "not_sent", "reason": f"pane lifecycle belongs to {state_parts[1]}"}
        if state_parts[2] not in ("finished", "idle"):
            return {"outcome": "not_sent", "reason": f"lifecycle_{state_parts[2]}"}
        if state_parts[5].strip().lower() != expected:
            return {"outcome": "not_sent", "reason": "conversation identity changed in pane"}
        if fields[5]:
            id_parts = fields[5].split("|")
            if len(id_parts) == 7 and id_parts[0] == "v1" and id_parts[5] and id_parts[5].strip().lower() != expected:
                return {"outcome": "not_sent", "reason": "harness identity register changed in pane"}
        try:
            screen = self.command(tmux_prefix + ["capture-pane", "-p", "-t", fields[0]])
        except LinkError:
            return {"outcome": "not_sent", "reason": "the fresh lead's prompt box could not be inspected"}
        hold = self._inspect_antigravity_screen(screen, cursor_x)
        if hold:
            return {"outcome": "not_sent", "reason": hold}

        os.makedirs(send_dir, mode=0o700, exist_ok=True)
        record = {
            "requestID": args["request_id"],
            "conversationID": expected,
            "round": int(args["round"]),
            "pane": fields[0],
            "previousPID": pid,
            "state": "dispatching",
            "recordedAtMilliseconds": int(time.time() * 1000),
        }
        try:
            fd = os.open(record_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(record, handle)
                handle.flush()
                os.fsync(handle.fileno())
        except FileExistsError:
            return {"outcome": "unknown", "evidence": f"request {args['request_id']} already recorded"}
        except OSError:
            return {"outcome": "not_sent", "reason": "could not persist reload send record"}

        try:
            respawn = ["respawn-pane", "-k", "-t", fields[0], "-c", args["working_directory"]]
            if "antigravity_command" in args:
                respawn.append(self.antigravity_reload_bootstrap(args["antigravity_command"], args["working_directory"]))
                source = " ".join(tmux_source_word(word) for word in respawn) + "\n"
                self.command(tmux_prefix + ["source-file", "-"], mutation=True, input_data=source.encode("utf-8"))
            else:
                self.command(tmux_prefix + respawn + [args["bootstrap_command"]], mutation=True)
            try:
                self.command(tmux_prefix + ["clear-history", "-t", fields[0]])
            except LinkError:
                pass
            record["state"] = "submitted"
            tmp_path = f"{record_path}.tmp.{uuid.uuid4()}"
            with open(tmp_path, "w", encoding="utf-8") as handle:
                json.dump(record, handle)
            os.replace(tmp_path, record_path)
            return {"outcome": "submitted", "evidence": f"antigravity reload {args['request_id']} on {fields[0]}"}
        except Exception as err:
            record["state"] = "unknown_interrupted"
            try:
                tmp_path = f"{record_path}.tmp.{uuid.uuid4()}"
                with open(tmp_path, "w", encoding="utf-8") as handle:
                    json.dump(record, handle)
                os.replace(tmp_path, record_path)
            except OSError:
                pass
            return {"outcome": "unknown", "evidence": f"respawn-pane failed: {err}"}

    def metadata(self, reconcile=False):
        args = self.request["args"]
        row = self.target_row()
        op = args.get("original_op") if reconcile else self.request["op"]
        conditions = self.identity_conditions(row)
        commands = []
        expected = {}
        current_or_newer = []
        strictly_older = []
        allowed = set(self.TARGET_KEYS) | {"original_op"}
        target = row["session_id"]
        if op == "metadata.compareAndSet":
            allowed.update(("title_reset", "title_reset_stamp"))
            if "title_reset" in args or "title_reset_stamp" in args:
                value, stamp = (
                    args.get("title_reset"),
                    args.get("title_reset_stamp", ""),
                )
                if (
                    value is None
                    or not re.fullmatch(r"[0-9]{1,19}", stamp)
                    or int(stamp) > (1 << 63) - 1
                    or "title" in args
                ):
                    raise LinkError("invalid_metadata", "admission")
                try:
                    decoded = base64.b64decode(value, validate=True)
                    text = decoded.decode("utf-8", "strict").strip()
                    generated = (
                        not text
                        or text.lower() in ("shell", "claude", "codex", "opencode", "shoggoth", "holy-shoggoth", "holy shoggoth")
                        or re.fullmatch(r"Shell\s+\d+", text, re.IGNORECASE)
                        or any(
                            re.fullmatch(r"holy-[a-z0-9-]+-[0-9A-Fa-f]{8}", part)
                            for part in re.split(r"[/: ]", text)
                        )
                    )
                    if len(decoded) > 4096 or not generated:
                        raise ValueError("not a generated title")
                except (ValueError, UnicodeError):
                    raise LinkError("invalid_metadata", "admission")
                previous, previous_stamp = (
                    row["@holy_title_v1"],
                    row["@holy_title_updated_at_v1"],
                )
                contaminated = previous == value and previous_stamp == stamp
                empty = not previous and not previous_stamp
                if not reconcile and not (contaminated or empty):
                    raise LinkError("conflict", "precondition")
                expected.update({"@holy_title_v1": "", "@holy_title_updated_at_v1": ""})
                current_or_newer.append(
                    empty or (not contaminated and previous_stamp.isdecimal())
                )
                strictly_older.append(contaminated)
                # Repair and retry are one atomic compare/unset, fenced by the
                # same exact host identity as normal edits. Never clear a new
                # rename that landed after this discovery snapshot.
                matches = (
                    "#{&&:#{==:#{@holy_title_v1},"
                    + value
                    + "},#{==:#{@holy_title_updated_at_v1},"
                    + stamp
                    + "}}"
                )
                empty_condition = (
                    "#{&&:#{==:#{@holy_title_v1},},#{==:#{@holy_title_updated_at_v1},}}"
                )
                conditions.append("#{||:" + matches + "," + empty_condition + "}")
                commands.extend(
                    [
                        "set-option -u -t " + target + " @holy_title_v1",
                        "set-option -u -t " + target + " @holy_title_updated_at_v1",
                    ]
                )
            for field, option, stamp_option in (
                ("title", "@holy_title_v1", "@holy_title_updated_at_v1"),
                ("note", "@holy_note_v1", "@holy_note_updated_at_v1"),
                ("pin", "@holy_today_pin_v1", "@holy_today_pin_updated_at_v1"),
                ("lead", "@holy_lead_v1", "@holy_lead_updated_at_v1"),
                (
                    "parent_lead",
                    "@holy_parent_lead_v1",
                    "@holy_parent_lead_updated_at_v1",
                ),
            ):
                allowed.update((field, field + "_stamp"))
                if field not in args:
                    if field + "_stamp" in args:
                        raise LinkError("invalid_metadata", "admission")
                    continue
                value, stamp = args[field], args.get(field + "_stamp", "")
                if (
                    not re.fullmatch(r"[0-9]{1,19}", stamp)
                    or int(stamp) > (1 << 63) - 1
                ):
                    raise LinkError("invalid_metadata", "admission")
                if field in ("pin", "lead"):
                    if value not in ("0", "1"):
                        raise LinkError("invalid_metadata", "admission")
                elif field == "parent_lead":
                    if not PARENT_LEAD.fullmatch(value):
                        raise LinkError("invalid_metadata", "admission")
                else:
                    try:
                        decoded = base64.b64decode(value, validate=True)
                        text = decoded.decode("utf-8", "strict")
                        if (
                            len(decoded) > 4096
                            or "\x00" in text
                            or (field == "title" and not text)
                        ):
                            raise ValueError("invalid field")
                    except (ValueError, UnicodeError):
                        raise LinkError("invalid_metadata", "admission")
                expected.update({option: value, stamp_option: stamp})
                previous, previous_stamp = row[option], row[stamp_option]
                same = previous == value and previous_stamp == stamp
                absent = not previous_stamp and (not previous or previous == value)
                newer = previous_stamp.isdecimal() and int(previous_stamp) < int(stamp)
                current_or_newer.append(
                    same
                    or (previous_stamp.isdecimal() and int(previous_stamp) > int(stamp))
                )
                strictly_older.append(absent or newer)
                if not reconcile and not (same or absent or newer):
                    raise LinkError("conflict", "precondition")
                # Base64/digits are safe format operands; values are quoted for
                # tmux's own command parser and are never expanded with -F.
                remote_stamp, remote_value = (
                    "#{" + stamp_option + "}",
                    "#{" + option + "}",
                )
                condition = (
                    "#{||:#{&&:#{==:"
                    + remote_stamp
                    + ",},#{||:#{==:"
                    + remote_value
                    + ",},#{==:"
                    + remote_value
                    + ","
                    + value
                    + "}}},"
                )
                condition += (
                    "#{||:#{&&:#{m/r:^[0-9]+$,"
                    + remote_stamp
                    + "},#{e|<:"
                    + remote_stamp
                    + ","
                    + stamp
                    + "}},"
                )
                condition += (
                    "#{&&:#{==:"
                    + remote_stamp
                    + ","
                    + stamp
                    + "},#{==:"
                    + remote_value
                    + ","
                    + value
                    + "}}}}"
                )
                conditions.append(condition)
                commands.extend(
                    [
                        "set-option -t "
                        + target
                        + " "
                        + option
                        + " "
                        + journal_quote(value),
                        "set-option -t " + target + " " + stamp_option + " " + stamp,
                    ]
                )
                if field == "title":
                    commands.append(
                        "set-option -t "
                        + target
                        + " @holy_title "
                        + journal_quote(text)
                    )
            allowed.update(("seen", "journal_timeout_ms"))
            if "seen" in args:
                value = args["seen"]
                previous = row["@holy_seen_v1"]
                if not journal_valid("@holy_seen_v1", value):
                    raise LinkError("invalid_metadata", "admission")
                if previous and not journal_valid("@holy_seen_v1", previous):
                    raise LinkError("conflict", "precondition")
                if (
                    not reconcile
                    and previous
                    and (journal_stamp(previous), journal_canonical(previous))
                    > (journal_stamp(value), journal_canonical(value))
                ):
                    raise LinkError("conflict", "precondition")
                expected["@holy_seen_v1"] = value
                current_or_newer.append(
                    previous == value
                    or (
                        bool(previous)
                        and (journal_stamp(previous), journal_canonical(previous))
                        > (journal_stamp(value), journal_canonical(value))
                    )
                )
                strictly_older.append(
                    not previous
                    or (journal_stamp(previous), journal_canonical(previous))
                    < (journal_stamp(value), journal_canonical(value))
                )
                conditions.append("#{==:#{@holy_seen_v1}," + previous + "}")
                commands.append(
                    "set-option -t " + target + " @holy_seen_v1 " + journal_quote(value)
                )
        elif op == "modelLabel.update":
            allowed.add("label")
            label = args.get("label")
            if (
                label is None
                or len(label) > 64
                or any(
                    ord(char) < 32 or ord(char) == 127 or char == "#" for char in label
                )
            ):
                raise LinkError("invalid_model_label", "admission")
            target = row["pane_id"]
            if row["@holy_model_source"] not in ("", "app"):
                return {"status": "preserved_provider_label"}
            conditions.append(
                "#{||:#{==:#{@holy_model_source},},#{==:#{@holy_model_source},app}}"
            )
            if label:
                expected.update(
                    {"@holy_model_label": label, "@holy_model_source": "app"}
                )
                commands.extend(
                    [
                        "set-option -p -t "
                        + target
                        + " @holy_model_label "
                        + journal_quote(label),
                        "set-option -p -t " + target + " @holy_model_source app",
                    ]
                )
            else:
                expected.update({"@holy_model_label": "", "@holy_model_source": ""})
                commands.extend(
                    [
                        "set-option -pu -t " + target + " @holy_model_label",
                        "set-option -pu -t " + target + " @holy_model_source",
                    ]
                )
            if args["socket"] == "holy":
                for line in CREATE_MANAGED_CONFIG.splitlines():
                    if line.startswith("set -g status-"):
                        _, _, name, value = shlex.split(line)
                        commands.append(
                            "set-option -gq " + name + " " + journal_quote(value)
                        )
        else:
            raise LinkError("unsupported_operation", "admission")
        if "seen" in args:
            timeout = args.get("journal_timeout_ms", "")
            if not timeout.isdecimal() or not 0 < int(timeout) <= (1 << 31) - 1:
                raise LinkError("invalid_journal_timeout", "admission")
        if set(args) - allowed or not expected:
            raise LinkError("invalid_metadata", "admission")
        if reconcile:
            matches = all(row[key] == value for key, value in expected.items())
            superseded = (
                op == "metadata.compareAndSet"
                and bool(current_or_newer)
                and all(current_or_newer)
                and not matches
            )
            # Called under the exact target lock. Only wholly older/absent
            # versioned registers prove the requested state is not applied.
            # Mixed/equal-conflicting states and unversioned labels remain
            # unknown. Any later older write still faces the atomic CAS guard.
            not_applied = (
                op == "metadata.compareAndSet"
                and bool(strictly_older)
                and all(strictly_older)
                and not matches
            )
            if (matches or superseded) and "seen" in args:
                journal_sync(
                    [row],
                    self.collector.tmux,
                    int(args["journal_timeout_ms"]) / 1000,
                    restore=False,
                    canceled=self.cancel.is_set,
                )
            return {
                "status": "applied"
                if matches
                else (
                    "superseded"
                    if superseded
                    else ("not_applied" if not_applied else "unknown")
                )
            }
        command = "; ".join(commands + ["display-message -p HOLY_APPLIED"])
        output = self.command(
            [
                self.collector.tmux,
                "-N",
                *host_socket_arguments(args["socket"]),
                "if-shell",
                "-F",
                "-t",
                row["pane_id"],
                self.conjunction(conditions),
                command,
                "display-message -p HOLY_CONFLICT",
            ],
            mutation=True,
        )
        self.require_receipt(output, "HOLY_APPLIED")
        if "seen" in args:
            fresh = self.target_row()
            # Keep the existing host-owned journal and timeout, including
            # producer merge rules. A failed journal commit is not success.
            timeout = int(args.get("journal_timeout_ms", "0"))
            if timeout <= 0 or timeout > (1 << 31) - 1:
                raise LinkError("invalid_journal_timeout", "admission")
            journal_sync(
                [fresh],
                self.collector.tmux,
                timeout / 1000,
                restore=False,
                canceled=self.cancel.is_set,
            )
        return {"status": "applied"}

    def execute(self):
        op, args = self.request["op"], self.request["args"]
        if self.cached is not None:
            if isinstance(self.cached, Exception):
                raise self.cached
            return self.cached
        if op == "sources.discover":
            return {"sources": json.dumps(self.collector.sources(known=json.loads(args.get("known", "[]"))), sort_keys=True)}
        if op == "cleanup.status":
            return {
                "blocks": json.dumps(
                    CleanupBlocks(self.collector.boot).status(), sort_keys=True
                )
            }
        if op == "cleanup.unlock" or (
            op == "mutation.reconcile" and args.get("original_op") == "cleanup.unlock"
        ):
            # This is the explicit recovery operation, admitted even while
            # ordinary mutations are blocked. Never dispatch a child or signal.
            self.dispatched = op == "cleanup.unlock"
            return CleanupBlocks(self.collector.boot).unlock(
                args["marker"],
                args["digest"],
                args["actor"],
                args["reason"],
                reconcile=op == "mutation.reconcile",
            )
        if op in ("bridge.home", "session.createContext"):
            return {
                "home": os.path.realpath(os.path.expanduser("~")),
                "uid": str(os.getuid()),
                "host_boot_id": self.collector.boot,
            }
        if op in ("bridge.probe", "bridge.install", "bridge.remove") or args.get(
            "original_op"
        ) in ("bridge.install", "bridge.remove"):
            return self.bridge(reconcile=op == "mutation.reconcile")
        if op in ("session.inspect", "session.probe"):
            return self.session()
        if op == "session.restoreTarget":
            try:
                epoch, members, _ = self.collector.census(
                    args["socket"], self.cancel, self.deadline - time.monotonic()
                )
            except LinkError:
                if creation_socket_absent(self):
                    return {"status": "absent"}
                raise
            # A complete census on this execution host, not the viewer's
            # local inventory, is the authority for explicit recovery.
            names = self.command(
                [
                    self.collector.tmux,
                    "-N",
                    *host_socket_arguments(args["socket"]),
                    "list-sessions",
                    "-F",
                    "#{session_id}\t#{session_created}\t#{session_name}",
                ]
            )
            matches = [
                line.split("\t")
                for line in names.splitlines()
                if line.split("\t")[-1] == args["name"]
            ]
            live = restore_live_target(
                [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"]),
                "=" + args["name"] + ":", command=self.command,
            ) if matches else {}
            after, after_members, _ = self.collector.census(
                args["socket"], self.cancel, self.deadline - time.monotonic()
            )
            if epoch != after or members != after_members or len(matches) > 1:
                raise LinkError("identity_changed", "precondition")
            if not matches:
                return {"status": "absent"}
            if len(matches[0]) != 3:
                raise LinkError("invalid_recovery_target", "precondition")
            return {
                **live,
                "status": "present",
                "socket": args["socket"],
                "server_epoch": epoch,
                "session_id": matches[0][0],
                "created": matches[0][1],
                "uid": str(os.getuid()),
            }
        if op == "session.restoreObserve":
            before = self.target_row()
            result = restore_observe(
                [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"]),
                args["session_id"],
                args["attempt"],
                args["runtime"],
                args["conversation"],
                args["directory"],
                command=self.command,
            )
            after = self.target_row()
            if before != after:
                raise LinkError("identity_changed", "precondition")
            result.update(
                {
                    key: args[key]
                    for key in ("socket", "server_epoch", "session_id", "created")
                }
            )
            return result
        if op == "roster.replace" or args.get("original_op") == "roster.replace":
            try:
                document = roster_validate(json.load(self.body))
            except (ValueError, TypeError, KeyError):
                raise LinkError("invalid_roster_request", "admission")
            if op == "mutation.reconcile":
                return roster_reconcile(document)
            self.dispatched = True
            return roster_replace(document)
        if op == "sessions.inspect":
            return self.sessions_inspect()
        if op == "worker.worktree" or args.get("original_op") == "worker.worktree":
            return self.worker_worktree()
        if op == "roster.reap":
            return self.roster_reap()
        if op == "coord.wake":
            return self.coord_wake()
        if op == "session.notifyReceipt":
            return self.notify_receipt()
        if op == "session.freshness":
            return self.session_freshness()
        if op == "session.antigravityReload":
            return self.session_antigravity_reload()
        if op == "viewers.inspect":
            return self.viewers_inspect()
        if op == "viewer.inspect":
            return self.viewer_inspect()
        if op in self.WRITES or op == "mutation.reconcile":
            with self.target_lock():
                if op == "session.restoreRekey" or args.get("original_op") == "session.restoreRekey":
                    self.target_row()
                    return restore_rekey(
                        [self.collector.tmux, "-N"] + host_socket_arguments(args["socket"]),
                        args["session_id"] + ":", args["token"], args["attempt"], args["runtime"],
                        args["conversation"], args["directory"], args["bootstrap"], command=self.command,
                        mutate=lambda argv, input_data=None: self.command(argv, mutation=True, input_data=input_data),
                        reconcile=op == "mutation.reconcile",
                    )
                if (
                    op == "session.create"
                    or args.get("original_op") == "session.create"
                ):
                    return host_session_create(
                        self, reconcile=op == "mutation.reconcile"
                    )
                if op == "board.action" or args.get("original_op") == "board.action":
                    return self.board(reconcile=op == "mutation.reconcile")
                if op == "viewer.detach" or args.get("original_op") == "viewer.detach":
                    return self.viewer_detach(reconcile=op == "mutation.reconcile")
                if (
                    op == "session.killVerified"
                    or args.get("original_op") == "session.killVerified"
                ):
                    return self.session(reconcile=op == "mutation.reconcile")
                if (
                    op == "session.notify"
                    or args.get("original_op") == "session.notify"
                ):
                    return self.session_notify(reconcile=op == "mutation.reconcile")
                return self.metadata(reconcile=op == "mutation.reconcile")
        if op in ("board.state", "board.estate", "board.locate"):
            return self.board()
        if op == "archive.query":
            return self.bounded_process(
                [sys.executable, "-c", ARCHIVE_PROGRAM],
                16 * 1024 * 1024,
                input_file=self.body,
            )
        if op == "worker.preflight":
            if "dispatch_item" in args:
                binary = self.executable("agent-do")
                if not binary:
                    raise LinkError("dependency_missing", "agent-do")
                descriptor = os.open(args["directory"], os.O_RDONLY | os.O_DIRECTORY)
                try:
                    return self.bounded_process([binary] + self.worker_dispatch_command(args),
                                                1024 * 1024, descriptor=descriptor)
                finally:
                    os.close(descriptor)
            if "runtime" in args:
                environment = dict(self.collector.environment)
                raw = self.body.read()
                environment.update(creation_environment(decode(raw, limit=len(raw))))
                result = self.bounded_process(
                    [
                        sys.executable,
                        "-c",
                        ANTIGRAVITY_PROGRAM,
                        "check",
                        "--command",
                        args["command"],
                        "--directory",
                        args["directory"],
                        "--tmux",
                        self.collector.tmux,
                        "--socket",
                        args.get("socket", "holy"),
                    ],
                    1024 * 1024,
                    environment=environment,
                )
                return {"readiness": result["stdout"]}
            if "directory" in args:
                return {
                    "exists": "true" if os.path.isdir(args["directory"]) else "false"
                }
            return {"path": self.executable(args["executable"])}
        git = shutil.which("git")
        if not git:
            raise LinkError("dependency_missing", "git")
        prefix = [git, "-C", args["directory"]]
        if op == "repo.origin":
            return {
                "origin": self.command(prefix + ["remote", "get-url", "origin"]).rstrip(
                    "\n"
                )
            }
        rev_lines = [
            line
            for line in self.command(
                prefix
                + [
                    "rev-parse",
                    "--path-format=absolute",
                    "--show-toplevel",
                    "--git-common-dir",
                ]
            ).splitlines()
            if line
        ]
        if len(rev_lines) < 2:
            raise LinkError("invalid_git_rev_parse", "git")
        normal_status = self.command(
            prefix
            + ["status", "--porcelain=v1", "--branch", "--untracked-files=normal"]
        )
        normal_entries = [
            line
            for line in normal_status.splitlines()
            if line and not line.startswith("## ")
        ]
        status_output = normal_status
        if len(normal_entries) <= self.MAX_EXPANDED_GIT_STATUS_LINES and any(
            line.startswith("?? ") and (line.endswith("/") or line.endswith('/"'))
            for line in normal_entries
        ):
            expanded_status = self.command(
                prefix
                + ["status", "--porcelain=v1", "--branch", "--untracked-files=all"]
            )
            expanded_count = sum(
                1
                for line in expanded_status.splitlines()
                if line and not line.startswith("## ")
            )
            if expanded_count <= self.MAX_EXPANDED_GIT_STATUS_LINES:
                status_output = expanded_status
        return {
            "worktree": rev_lines[0],
            "common_directory": rev_lines[1],
            "status": status_output,
        }

    def run(self):
        try:
            result = self.execute()
            self.finished_execution = True
            if self.history:
                self.history.finish(result)
            raw = encode(result)
            self.emit("result_begin")
            count = 0
            for offset in range(0, len(raw), self.part_bytes):
                self.emit(
                    "result_part",
                    index=str(count),
                    data=base64.b64encode(
                        raw[offset : offset + self.part_bytes]
                    ).decode("ascii"),
                )
                count += 1
            self.emit(
                "result_end",
                parts=str(count),
                bytes=str(len(raw)),
                sha256=hashlib.sha256(raw).hexdigest(),
            )
        except Exception as error:
            failure = (
                error
                if isinstance(error, LinkError)
                else LinkError(type(error).__name__, "operation")
            )
            if (
                self.request["op"] in self.WRITES
                and self.dispatched
                and failure.stage != "precondition"
            ):
                failure = LinkError("outcome_unknown", "operation")
            if self.history and not self.finished_execution:
                self.history.finish(failure)
            # The terminal response owns the one queue slot even after cancel.
            while True:
                try:
                    self.output.get_nowait()
                except queue.Empty:
                    break
            self.output.put(
                (
                    "error",
                    {
                        "code": failure.code,
                        "stage": failure.stage,
                        "retry": "none",
                        "evidence": failure.evidence,
                    },
                )
            )
            self.wake()

    def close(self):
        self.cancel.set()
        self.thread.join(TERM_SECONDS + REAP_SECONDS + 0.25)
        if self.thread.is_alive():
            raise LinkError("operation_cleanup_failed", "cleanup")
        if self.body:
            self.body.close()


class OperationUpload:
    """One disk spool per admitted lane; no input-sized queue in the I/O loop."""

    def __init__(self, request):
        self.request = request
        length, digest = request.get("body_bytes"), request.get("body_sha256")
        if (
            not isinstance(length, str)
            or not re.fullmatch(r"[0-9]{1,19}", length)
            or int(length) > (1 << 63) - 1
            or not isinstance(digest, str)
            or not re.fullmatch(r"[0-9a-f]{64}", digest)
        ):
            raise LinkError("invalid_body", "admission")
        bridge = request["op"].startswith("bridge.") or request["args"].get(
            "original_op", ""
        ).startswith("bridge.")
        create = (
            request["op"] == "session.create"
            or request["args"].get("original_op") == "session.create"
        )
        preflight = request["op"] == "worker.preflight" and "runtime" in request["args"]
        if (
            request["op"] not in ("archive.query", "roster.replace")
            and request["args"].get("original_op") != "roster.replace"
            and not bridge
            and not create
            and not preflight
        ):
            raise LinkError("unsupported_body", "admission")
        if (bridge or preflight) and int(length) > 1024 * 1024:
            raise LinkError(
                "bridge_request_too_large" if bridge else "invalid_preflight",
                "admission",
            )
        self.length, self.digest = int(length), digest
        self.count, self.parts, self.hash = 0, 0, hashlib.sha256()
        self.deadline = time.monotonic() + request["budget_ms"] / 1000
        self.file = tempfile.TemporaryFile()

    def part(self, frame):
        if frame.get("index") != str(self.parts):
            raise LinkError("invalid_body_part", "admission")
        raw = base64.b64decode(frame.get("data", ""), validate=True)
        if not raw or self.count + len(raw) > self.length:
            raise LinkError("invalid_body_length", "admission")
        self.file.write(raw)
        self.count += len(raw)
        self.parts += 1
        self.hash.update(raw)

    def commit(self, frame):
        if (
            frame.get("parts") != str(self.parts)
            or self.count != self.length
            or self.hash.hexdigest() != self.digest
        ):
            raise LinkError("invalid_body_digest", "admission")
        remaining = int((self.deadline - time.monotonic()) * 1000)
        if remaining <= 0:
            raise LinkError("deadline_before_start", "admission")
        self.request["budget_ms"] = remaining
        self.file.seek(0)
        return self.file


class Agent:
    def __init__(self, stream, output, digest):
        self.stream, self.output, self.digest = stream, output, digest
        self.children, self.closed = Children(), threading.Event()
        self.incoming = bytearray()
        self.control = []
        self.identity = None
        self.inventory = None
        self.operation = None
        self.interactive = None
        self.mutation = None
        self.viewer = None
        self.mutations = MutationHistory()
        self.uploads = {}
        self.next_output_lane = 0
        self.journal = None
        self.seen_request = 0
        self.last_inventory = None
        self.frame_bytes = FRAME_BYTES
        self.pending = b""
        self.last_input = self.last_output = self.last_heartbeat = time.monotonic()
        self.wake_read, self.wake_write = os.pipe()
        os.set_blocking(self.wake_read, False)
        os.set_blocking(self.wake_write, False)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.wake_read, selectors.EVENT_READ)
        # The bootstrap may have read protocol bytes ahead into this buffer.
        # Keep that same stream, but let the protocol loop own all input. A
        # daemon blocked in BufferedReader.readline can abort Python at exit.
        os.set_blocking(stream.fileno(), False)
        self.selector.register(stream, selectors.EVENT_READ)
        os.set_blocking(output, False)

    def wake(self):
        try:
            os.write(self.wake_write, b".")
        except (BlockingIOError, OSError):
            pass

    def read_input(self):
        """At most one frame per turn; None means would-block, b'' means EOF."""
        if b"\n" not in self.incoming:
            remaining = self.frame_bytes + 1 - len(self.incoming)
            if remaining <= 0:
                raise LinkError("frame_too_large", "protocol")
            block = self.stream.read(min(READ_BYTES, remaining))
            if block is None:
                return False
            if not block:
                if self.incoming:
                    raise LinkError("truncated_frame", "protocol")
                self.closed.set()
                return False
            self.incoming.extend(block)
        boundary = self.incoming.find(b"\n")
        if boundary >= 0:
            raw = bytes(self.incoming[:boundary])
            del self.incoming[: boundary + 1]
            self.receive(decode(raw, self.frame_bytes))
            self.last_input = time.monotonic()
        return True

    def frame(self, kind, **values):
        value = dict(v=1, kind=kind, **self.identity)
        value.update(values)
        raw = encode(value)
        if len(raw) > self.frame_bytes:
            raise LinkError("frame_too_large", "output")
        return raw + b"\n"

    def enqueue(self, kind, **values):
        if len(self.control) == CONTROL_FRAMES:
            raise LinkError("control_queue_overloaded", "output")
        self.control.append(self.frame(kind, **values))

    def receive(self, value):
        if self.identity is None:
            connection, generation = value.get("connection_id"), value.get("generation")
            if (
                value.get("v") != 1
                or type(value.get("v")) is not int
                or value.get("kind") != "hello"
                or not isinstance(connection, str)
                or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", connection)
                or not isinstance(generation, str)
                or not re.fullmatch(r"0|[1-9][0-9]{0,19}", generation)
            ):
                raise LinkError("unsupported_version", "handshake")
            self.identity = {key: value[key] for key in ("connection_id", "generation")}
            limits = value.get("limits", {})
            if (
                not isinstance(limits, dict)
                or type(limits.get("frame_bytes")) is not int
                or limits["frame_bytes"] < 4096
                or limits.get("json_depth") != JSON_DEPTH
                or value.get("helper_sha256") != self.digest
            ):
                raise LinkError("incompatible_limits_or_digest", "handshake")
            self.frame_bytes = min(FRAME_BYTES, limits["frame_bytes"])
            tmux = shutil.which("tmux")
            if not tmux:
                self.enqueue(
                    "error",
                    code="dependency_missing",
                    stage="handshake",
                    component="tmux",
                    retry="blocked",
                )
                return
            boot = boot_identity(self.children)
            version = bytearray()
            self.children.run(
                [tmux, "-V"],
                self.closed,
                5,
                lambda block: version.extend(block[: DIAGNOSTIC_BYTES - len(version)]),
            )
            self.collector = Collector(os.path.realpath(tmux), boot, self.children)
            self.enqueue(
                "welcome",
                minor=0,
                helper_sha256=self.digest,
                uid=str(os.getuid()),
                boot_id=boot,
                python=sys.executable,
                python_version=sys.version.split()[0],
                tmux=self.collector.tmux,
                tmux_version=version.decode().strip(),
                capabilities=[
                    "inventory.v1",
                    "inventory.row_parts",
                    "inventory.delta",
                    "registers.v1",
                    "journal.v1",
                    "operations.v1",
                    "cancel",
                    "heartbeat",
                ],
                limits={"frame_bytes": self.frame_bytes, "json_depth": JSON_DEPTH},
            )
            return
        if (
            type(value.get("v")) is not int
            or value["v"] != 1
            or any(value.get(key) != item for key, item in self.identity.items())
        ):
            raise LinkError("wrong_generation", "protocol")
        kind = value.get("kind")
        if kind == "heartbeat":
            return
        if kind == "shutdown":
            self.closed.set()
            return
        if kind == "cancel":
            matched = (
                self.inventory is not None
                and value.get("request_id") == self.inventory.request_id
            )
            if matched:
                self.inventory.close()
                self.inventory = None
                self.enqueue(
                    "error",
                    request_id=value["request_id"],
                    code="canceled",
                    stage="inventory",
                    retry="none",
                )
            if self.operation and value.get("request_id") == self.operation.request_id:
                self.operation.cancel.set()
                matched = True
            if (
                self.interactive
                and value.get("request_id") == self.interactive.request_id
            ):
                self.interactive.cancel.set()
                matched = True
            if self.mutation and value.get("request_id") == self.mutation.request_id:
                self.mutation.cancel.set()
                matched = True
            if self.viewer and value.get("request_id") == self.viewer.request_id:
                self.viewer.cancel.set()
                matched = True
            upload = self.uploads.pop(value.get("request_id"), None)
            if upload:
                upload.file.close()
                matched = True
                self.enqueue(
                    "error",
                    request_id=value["request_id"],
                    code="canceled_before_start",
                    stage="admission",
                    retry="none",
                )
            self.enqueue(
                "cancel_result", request_id=value.get("request_id"), canceled=matched
            )
            return
        if kind in ("request_part", "request_commit"):
            self.upload_frame(value)
            return
        if kind not in ("request", "request_start"):
            raise LinkError("unsupported_frame", "protocol")
        request_id = value.get("request_id", "")
        # A monotonic request sequence gives bounded duplicate protection without
        # a growing tombstone dictionary. IDs are never reused in a generation.
        if (
            not isinstance(request_id, str)
            or not re.fullmatch(r"[1-9][0-9]{0,19}", request_id)
            or int(request_id) <= self.seen_request
        ):
            raise LinkError("invalid_request_id", "protocol")
        self.seen_request = int(request_id)
        if kind == "request_start":
            try:
                Operation.validate(value, has_body=True)
                if self.operation_lane_busy(self.operation_lane(value["op"])):
                    raise LinkError("overloaded", "admission")
                self.uploads[request_id] = OperationUpload(value)
            except Exception as error:
                self.upload_error(request_id, error)
            return
        if value.get("op") != "inventory.read":
            self.admit_operation(value)
            return
        args = value.get("args")
        scopes = args.get("scopes") if isinstance(args, dict) else None
        journal_timeout = (
            args.get("journal_timeout_ms") if isinstance(args, dict) else None
        )
        base_snapshot_id = (
            args.get("base_snapshot_id") if isinstance(args, dict) else None
        )
        if (
            value.get("op") != "inventory.read"
            or not isinstance(scopes, list)
            or not scopes
            or any(
                not isinstance(scope, str)
                or not scope
                or not host_socket_is_valid(scope)
                or "\x00" in scope
                for scope in scopes
            )
            or len(set(scopes)) != len(scopes)
            or (
                journal_timeout is not None
                and (
                    type(journal_timeout) is not int
                    or not 0 < journal_timeout <= (1 << 31) - 1
                )
            )
            or (
                base_snapshot_id is not None
                and (
                    not isinstance(base_snapshot_id, str)
                    or not base_snapshot_id
                    or len(base_snapshot_id) > 64
                )
            )
            or type(value.get("budget_ms")) is not int
            or not 0 < value["budget_ms"] <= (1 << 63) - 1
        ):
            self.enqueue(
                "error",
                request_id=request_id,
                code="invalid_request",
                stage="admission",
                retry="none",
            )
        elif self.inventory:
            self.enqueue(
                "error",
                request_id=request_id,
                code="overloaded",
                stage="admission",
                retry="after_current",
            )
        elif not hasattr(self, "collector"):
            self.enqueue(
                "error",
                request_id=request_id,
                code="dependency_missing",
                stage="inventory",
                retry="blocked",
            )
        else:
            if journal_timeout is not None:
                if self.journal is None:
                    self.journal = JournalWorker(
                        self.collector, journal_timeout / 1000, self.wake
                    )
                elif self.journal.timeout != journal_timeout / 1000:
                    self.enqueue(
                        "error",
                        request_id=request_id,
                        code="journal_policy_changed",
                        stage="journal",
                        retry="none",
                    )
                    return
            use_delta = bool(
                base_snapshot_id
                and self.last_inventory
                and self.last_inventory["snapshot_id"] == base_snapshot_id
            )
            base_scopes = self.last_inventory["scopes"] if use_delta else None
            self.inventory = Inventory(
                value,
                self.collector,
                self.wake,
                self.frame_bytes,
                self.journal,
                base_scopes=base_scopes,
            )
            self.enqueue("accepted", request_id=request_id)
            begin_extra = (
                {"mode": "delta", "base_snapshot_id": base_snapshot_id}
                if use_delta
                else {}
            )
            self.enqueue(
                "snapshot_begin",
                request_id=request_id,
                snapshot_id=request_id,
                component="inventory",
                schema="inventory.v1",
                started_at_ns=str(time.monotonic_ns()),
                scopes=scopes,
                **begin_extra,
            )

    def upload_error(self, request_id, error):
        upload = self.uploads.pop(request_id, None)
        if upload:
            upload.file.close()
        failure = (
            error
            if isinstance(error, LinkError)
            else LinkError(type(error).__name__, "admission")
        )
        self.enqueue(
            "error",
            request_id=request_id,
            code=failure.code,
            stage=failure.stage,
            retry="none",
        )

    def upload_frame(self, value):
        request_id = value.get("request_id")
        if (
            not isinstance(request_id, str)
            or not re.fullmatch(r"[1-9][0-9]{0,19}", request_id)
            or int(request_id) > self.seen_request
        ):
            raise LinkError("invalid_request_id", "protocol")
        upload = self.uploads.get(request_id)
        if not upload:
            return  # Parts already in flight after a rejected/canceled upload.
        try:
            if value["kind"] == "request_part":
                upload.part(value)
            else:
                body = upload.commit(value)
                del self.uploads[request_id]
                self.admit_operation(upload.request, body)
        except Exception as error:
            self.upload_error(request_id, error)

    @staticmethod
    def operation_lane(op):
        if op in ("viewer.inspect", "viewers.inspect"):
            return "viewer"
        if op in Operation.INTERACTIVE_READS:
            return "interactive"
        return "mutation" if op in Operation.WRITES else "operation"

    def operation_lane_busy(self, lane):
        return getattr(self, lane) is not None or any(
            self.operation_lane(item.request["op"]) == lane
            for item in self.uploads.values()
        )

    def admit_operation(self, value, body=None):
        request_id = value["request_id"]
        try:
            Operation.validate(value, has_body=body is not None)
            lane = self.operation_lane(value["op"])
            if self.operation_lane_busy(lane):
                raise LinkError("overloaded", "admission")
            history = self.mutations if lane == "mutation" else None
            cached = history.admit(value) if history else None
            operation = Operation(
                value,
                self.collector,
                self.wake,
                self.frame_bytes,
                history,
                cached,
                body,
            )
            setattr(self, lane, operation)
            self.enqueue("accepted", request_id=request_id)
        except LinkError as error:
            if body:
                body.close()
            self.enqueue(
                "error",
                request_id=request_id,
                code=error.code,
                stage=error.stage,
                retry="none",
            )

    def operation_frame(self, mutation=False, viewer=False, interactive=False):
        operation = (
            self.viewer
            if viewer
            else (
                self.interactive
                if interactive
                else (self.mutation if mutation else self.operation)
            )
        )
        if not operation:
            return b""
        try:
            kind, values = operation.output.get_nowait()
        except queue.Empty:
            return b""
        result = self.frame(kind, request_id=operation.request_id, **values)
        if kind in ("result_end", "error"):
            operation.close()
            if viewer:
                self.viewer = None
            elif interactive:
                self.interactive = None
            elif mutation:
                self.mutation = None
            else:
                self.operation = None
        return result

    def inventory_frame(self):
        work = self.inventory
        if work is None:
            return b""
        for _ in work.scopes:
            scope = work.active_scope or work.scopes[work.next_scope]
            if work.active_scope is None:
                work.next_scope = (work.next_scope + 1) % len(work.scopes)
            try:
                kind, value = work.queues[scope].get_nowait()
            except queue.Empty:
                continue
            if kind == "row":
                raw = self.frame(
                    "snapshot_chunk",
                    request_id=work.request_id,
                    snapshot_id=work.request_id,
                    index=str(work.chunks),
                    rows=[decode(value)],
                )
                work.rows += 1
                work.chunks += 1
                work.hash.update(raw)
                return raw
            if kind == "part":
                raw = self.frame(
                    "snapshot_row_part",
                    request_id=work.request_id,
                    snapshot_id=work.request_id,
                    index=str(work.chunks),
                    **value,
                )
                work.active_scope = None if value["final"] else scope
                if value["final"]:
                    work.rows += 1
                work.chunks += 1
                work.hash.update(raw)
                return raw
            if kind == "removed":
                raw = self.frame(
                    "snapshot_removed",
                    request_id=work.request_id,
                    snapshot_id=work.request_id,
                    index=str(work.chunks),
                    removed=value,
                )
                work.removed += len(value)
                work.chunks += 1
                work.hash.update(raw)
                return raw
            if work.active_scope:
                work.close()
                self.inventory = None
                return self.frame(
                    "error",
                    request_id=work.request_id,
                    code="observation_incomplete",
                    stage="inventory",
                    retry="read",
                    evidence=value.get("reason", "row_interrupted"),
                )
            work.coverage[scope] = value
        if len(work.coverage) == len(work.scopes):
            work.close()
            self.last_inventory = (
                {"snapshot_id": work.request_id, "scopes": dict(work.next_scopes)}
                if work.next_scopes
                else None
            )
            end_extra = {"removed": str(work.removed)} if work.is_delta else {}
            raw = self.frame(
                "snapshot_end",
                request_id=work.request_id,
                snapshot_id=work.request_id,
                finished_at_ns=str(time.monotonic_ns()),
                chunks=str(work.chunks),
                rows=str(work.rows),
                sha256=work.hash.hexdigest(),
                coverage=list(work.coverage.values()),
                children=self.children.counts(),
                journal=self.journal.status() if self.journal else None,
                **end_extra,
            )
            self.last_heartbeat = time.monotonic()
            self.inventory = None
            return raw
        return b""

    def run(self):
        try:
            while not self.closed.is_set():
                now = time.monotonic()
                for request_id, upload in list(self.uploads.items()):
                    if now >= upload.deadline:
                        self.upload_error(
                            request_id, LinkError("deadline_before_start", "admission")
                        )
                if now - self.last_input > SILENCE_SECONDS:
                    raise LinkError("client_silent", "transport")
                input_progress = self.read_input()
                if self.closed.is_set():
                    break
                if self.identity and now - self.last_heartbeat >= HEARTBEAT_SECONDS:
                    self.enqueue(
                        "heartbeat",
                        children=self.children.counts(),
                        journal=self.journal.status() if self.journal else None,
                    )
                    self.last_heartbeat = now
                if not self.pending:
                    if self.control:
                        self.pending = self.control.pop(0)
                    else:
                        # One frame per class per turn. A large Board/Archive
                        # result cannot monopolize the inventory or journal link.
                        lanes = (
                            self.inventory_frame,
                            self.operation_frame,
                            lambda: self.operation_frame(interactive=True),
                            lambda: self.operation_frame(mutation=True),
                            lambda: self.operation_frame(viewer=True),
                        )
                        for advance in range(len(lanes)):
                            lane = (self.next_output_lane + advance) % len(lanes)
                            self.pending = lanes[lane]()
                            if self.pending:
                                self.next_output_lane = (lane + 1) % len(lanes)
                                break
                if self.pending:
                    try:
                        written = os.write(self.output, self.pending)
                        self.pending = self.pending[written:]
                        self.last_output = time.monotonic()
                        continue
                    except BlockingIOError:
                        if now - self.last_output > SILENCE_SECONDS:
                            raise LinkError("output_stalled", "transport")
                if input_progress:
                    continue
                # Bounded wait lets cancellation and a healthy scope proceed
                # even while another collector or the output pipe is blocked.
                self.selector.select(0.02 if self.pending else 0.1)
                try:
                    os.read(self.wake_read, READ_BYTES)
                except BlockingIOError:
                    pass
        except (LinkError, OSError, ValueError, UnicodeError) as error:
            print("holy_host_agent: " + str(error), file=sys.stderr)
            return 1
        finally:
            self.closed.set()
            if self.inventory:
                self.inventory.close()
            if self.operation:
                self.operation.close()
            if self.interactive:
                self.interactive.close()
            if self.mutation:
                self.mutation.close()
            if self.viewer:
                self.viewer.close()
            for upload in self.uploads.values():
                upload.file.close()
            self.uploads.clear()
            if self.journal:
                self.journal.close()
            self.selector.close()
            os.close(self.wake_read)
            os.close(self.wake_write)
        return 0


def main():
    if (
        "HOST_LINK_INPUT" not in globals()
        and len(sys.argv) > 1
        and sys.argv[1] == "cleanup"
    ):
        import argparse
        # Direct cleanup CLI loads the same sibling contract that the bundled
        # Host Link program prepends before running this module.
        global host_socket_is_valid
        from holy_host_identity import host_socket_is_valid

        parser = argparse.ArgumentParser(
            description="Inspect or explicitly unlock Host Link cleanup blocks on this host. Never signals processes."
        )
        commands = parser.add_subparsers(dest="action", required=True)
        commands.add_parser("status")
        unlock = commands.add_parser(
            "unlock", help="Clear one reviewed block; the helper may still be running"
        )
        unlock.add_argument("marker")
        unlock.add_argument(
            "--evidence", required=True, help="Digest shown by cleanup status"
        )
        unlock.add_argument(
            "--reason", required=True, help="Why it is safe to allow mutations"
        )
        args = parser.parse_args(sys.argv[2:])
        blocks = CleanupBlocks(boot_identity(Children()))
        try:
            result = (
                blocks.status()
                if args.action == "status"
                else blocks.unlock(
                    args.marker,
                    args.evidence,
                    pwd.getpwuid(os.getuid()).pw_name + "@" + socket.gethostname(),
                    args.reason,
                )
            )
            print(json.dumps(result, indent=2, sort_keys=True))
            return 0
        except (LinkError, OSError) as error:
            print(str(error), file=sys.stderr)
            return 1
    agent = Agent(
        globals().get("HOST_LINK_INPUT", sys.stdin.buffer),
        sys.stdout.fileno(),
        globals().get("HOST_LINK_SOURCE_SHA256", ""),
    )
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, lambda *_: (agent.closed.set(), agent.wake()))
    return agent.run()


if __name__ == "__main__":
    sys.exit(main())
