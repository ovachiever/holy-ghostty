"""Host-owned register journal shared by producer hooks and the viewer helper.

No viewer database, schema migration, or background service. This source is
bundled into both entry points; old producer command arguments remain valid.
"""
import datetime
import glob
import json
import os
import re
import sqlite3
import subprocess
import sys
import time

JOURNAL_OPTIONS = ("@holy_agent_state_v1", "@holy_agent_last_finished_v1",
                   "@holy_agent_last_used_v1", "@holy_harness_identity_v1", "@holy_seen_v1")
JOURNAL_FIELDS = ("socket_path", "session_name", "session_id", "pane_id", "window_index", "pane_index",
                  "@holy_runtime", "@holy_agent_state_owner_v1", "@holy_host_state_db_v1") + JOURNAL_OPTIONS + (
                  "pane_dead", "pane_current_command", "window_activity", "@holy_watcher_v1")
JOURNAL_SCHEMA = """CREATE TABLE IF NOT EXISTS host_indicator_state (
socket_name TEXT NOT NULL, session_name TEXT NOT NULL, pane_key TEXT NOT NULL,
option_name TEXT NOT NULL, wire_value TEXT NOT NULL,
PRIMARY KEY (socket_name, session_name, pane_key, option_name));"""
# Bound monitor I/O independently of conversation history. A boundary outside
# this tail is unknown, never inferred from older cached evidence.
JOURNAL_CODEX_TAIL_BYTES = 256 * 1024


class JournalError(Exception):
    pass


def journal_stamp(wire):
    fields = wire.split("|")
    try:
        return int(fields[-1] if len(fields) == 4 else fields[3])
    except (ValueError, IndexError):
        return 0


def journal_quote(value):
    return "'" + value.replace("'", "'\"'\"'") + "'"


def journal_valid(option, wire):
    """The existing v1 Swift wire bounds, not a journal-specific fleet cap."""
    fields = wire.split("|")
    def positive(value):
        return bool(re.fullmatch(r"[0-9]{1,19}", value)) and 0 < int(value) <= (1 << 63) - 1
    if option == "@holy_seen_v1":
        return len(wire) <= 96 and len(fields) == 4 and fields[0] == "v1" and positive(fields[3]) and (
            (fields[1] == "unread" and not fields[2]) or
            (fields[1] == "seen" and positive(fields[2]) and int(fields[2]) <= int(fields[3])))
    if len(wire) > 512 or len(fields) != 7 or fields[0] != "v1" or not positive(fields[3]):
        return False
    for value, maximum, required in ((fields[1], 48, True), (fields[4], 96, True),
                                      (fields[5], 128, False), (fields[6], 64, False)):
        if value and not re.fullmatch(r"[A-Za-z0-9._:/-]{1," + str(maximum) + "}", value):
            return False
        if required and not value:
            return False
    return fields[2] in ("working", "needs-user", "finished", "failed", "idle", "ended") and (
        option != "@holy_agent_last_finished_v1" or fields[2] == "finished") and (
        option != "@holy_agent_last_used_v1" or fields[6] == "user-prompt") and (
        option != "@holy_harness_identity_v1" or fields[6] == "identity")


def journal_canonical(wire):
    fields = wire.split("|")
    fields[3] = str(int(fields[3]))
    if len(fields) == 4 and fields[2]:
        fields[2] = str(int(fields[2]))
    return "|".join(fields)


def journal_database(row, requested_db=""):
    """The one database a Holy-owned pane's registers are journaled to.

    The writer (journal_sync) and Host Link's change detection
    (JournalWorker.snapshot_signature) both resolve through here, so the file
    whose change triggers a sync is the file the sync writes. Precedence: the
    HOLY_HOST_STATE_DATABASE override, the caller's request, the pane's
    @holy_host_state_db_v1 register, then the release app's default.
    """
    return (os.environ.get("HOLY_HOST_STATE_DATABASE") or requested_db or row.get("@holy_host_state_db_v1")
            or os.path.expanduser("~/Library/Application Support/org.holyghostty.app/HolyGhostty/holy-ghostty.sqlite3"))


def journal_codex_rollout(row):
    """Locate only the live pane's published Codex conversation."""
    identity = row.get("@holy_harness_identity_v1", "")
    if (row.get("@holy_runtime") != "codex" or row.get("pane_dead") != "0"
            or not journal_valid("@holy_harness_identity_v1", identity)):
        return None
    fields = identity.split("|")
    thread = fields[5]
    if fields[1] != "codex" or not re.fullmatch(r"[A-Za-z0-9-]{1,128}", thread):
        return None
    home = os.environ.get("HOLY_CODEX_HOME") or os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    candidates = []
    for path in glob.glob(os.path.join(home, "sessions", "*", "*", "*", "rollout-*-" + thread + ".jsonl")):
        try:
            stat = os.stat(path)
            candidates.append((thread, path, stat.st_mtime_ns, stat.st_size))
        except OSError:
            continue
    return max(candidates, key=lambda item: (item[2], item[1])) if candidates else None


def journal_codex_failure(rollout, cache):
    """Bounded tail read; an unchanged transcript incurs no JSON decoding."""
    _, path, mtime, size = rollout
    signature = (mtime, size)
    if path in cache and cache[path][0] == signature:
        return cache[path][1]
    failure = None
    try:
        with open(path, "rb") as stream:
            offset = max(0, size - JOURNAL_CODEX_TAIL_BYTES)
            stream.seek(offset)
            tail = stream.read(JOURNAL_CODEX_TAIL_BYTES)
            stat = os.fstat(stream.fileno())
            if (stat.st_mtime_ns, stat.st_size) != signature:
                return None
            if offset:
                tail = tail.partition(b"\n")[2]  # Discard the partial first row.
        # An incomplete append is not an authoritative latest boundary.
        if tail and not tail.endswith(b"\n"):
            tail = b""
        for line in reversed(tail.splitlines()):
            if not line.strip():
                continue
            event = json.loads(line)
            if not isinstance(event, dict):
                break
            payload = event.get("payload", {})
            if not isinstance(payload, dict):
                continue
            kind = payload.get("type")
            if (payload.get("role") == "user" or event.get("type") == "UserMessage"
                    or kind in ("UserMessage", "user_message", "turn_started")):
                break
            if event.get("type") == "event_msg" and kind == "task_complete":
                error, turn = payload.get("error"), payload.get("turn_id")
                if isinstance(error, dict) and isinstance(turn, str) and turn:
                    stamp = event.get("timestamp")
                    if isinstance(stamp, str):
                        parsed = datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00"))
                        if parsed.tzinfo is None:
                            break
                        milliseconds = int(parsed.timestamp() * 1000)
                    else:
                        milliseconds = int(float(payload["completed_at"]) * 1000)
                    message = error.get("message") or ""
                    capacity = error.get("codex_error_info") == "server_overloaded" or (
                        isinstance(message, str) and "at capacity" in message.lower())
                    if milliseconds > 0:
                        failure = (turn, milliseconds, "turn-failed-capacity" if capacity else "turn-failed")
                break
    except (OSError, ValueError, TypeError, KeyError, OverflowError):
        failure = None
    cache[path] = (signature, failure)
    return failure


def journal_failure_condition(row):
    """The prompt and harness must still be the ones whose failure we read."""
    conditions = ["#{==:#{" + key + "}," + row.get(key, "") + "}" for key in (
        "@holy_agent_state_v1", "@holy_agent_last_used_v1", "@holy_harness_identity_v1", "@holy_runtime", "pane_dead")]
    condition = conditions.pop()
    for item in conditions:
        condition = "#{&&:" + item + "," + condition + "}"
    return condition


def journal_reconcile_codex(rows, compare_and_set, cache=None):
    """Monitor-only reconciliation; hooks continue to snapshot registers only."""
    cache = {} if cache is None else cache
    active_paths = set()
    for row in rows:
        rollout = journal_codex_rollout(row)
        if rollout is None:
            continue
        active_paths.add(rollout[1])
        current = row.get("@holy_agent_state_v1", "")
        used = row.get("@holy_agent_last_used_v1", "")
        if (current and not journal_valid("@holy_agent_state_v1", current)) or (
                used and not journal_valid("@holy_agent_last_used_v1", used)):
            continue
        failure = journal_codex_failure(rollout, cache)
        if failure is None:
            continue
        turn, failure_ms, reason = failure
        token = re.sub(r"[^A-Za-z0-9._:/-]", "-", "turn-error-" + turn)[:96]
        if (current and current.split("|")[4] == token) or journal_stamp(used) > failure_ms + 1000:
            continue
        session = (rollout[0] + ":" + turn)[:128]
        stamp = max(int(time.time() * 1000), journal_stamp(current) + 1, failure_ms) | 1
        wire = "|".join(("v1", "codex", "failed", str(stamp), token, session, reason))
        if journal_valid("@holy_agent_state_v1", wire):
            row["@holy_agent_state_v1"] = compare_and_set(row, wire)
    for path in set(cache) - active_paths:
        del cache[path]


def journal_sync(rows, tmux, busy_timeout, requested_db="", restore=True, canceled=lambda: False):
    """Live values win; only a still-missing register may be restored.

    All comparisons and journal writes happen under the existing writer lock.
    An equal-time disagreement is reported, never resolved by arrival order.
    Seen state retains its existing canonical-wire tie break.
    """
    groups, conflicts, invalid = {}, 0, 0
    for row in rows:
        if row.get("@holy_runtime") or row.get("@holy_agent_state_owner_v1") == "holy":
            groups.setdefault(journal_database(row, requested_db), []).append(row)
    for path, group in groups.items():
        if canceled():
            raise JournalError("canceled")
        os.makedirs(os.path.dirname(os.path.abspath(path)), mode=0o700, exist_ok=True)
        db = sqlite3.connect(path, timeout=busy_timeout)
        try:
            db.set_progress_handler(lambda: int(canceled()), 1000)
            # Existing databases need no DDL writer lock before the real
            # transaction. The first producer still creates the same table.
            if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='host_indicator_state'").fetchone():
                db.execute(JOURNAL_SCHEMA)
                db.commit()
            if canceled():
                raise JournalError("canceled")
            realpaths = {}
            for row in group:
                raw_socket = row["socket_path"]
                if raw_socket not in realpaths:
                    realpaths[raw_socket] = os.path.realpath(raw_socket)
            saved_by_key = {}
            for socket_name in set(realpaths.values()):
                for s_name, p_key, o_name, w_val in db.execute(
                    "SELECT session_name, pane_key, option_name, wire_value FROM host_indicator_state WHERE socket_name=?",
                    (socket_name,),
                ):
                    saved_by_key[(socket_name, s_name, p_key, o_name)] = w_val
            candidates = []
            for row in group:
                socket_name = realpaths[row["socket_path"]]
                for option in JOURNAL_OPTIONS:
                    if canceled():
                        raise JournalError("canceled")
                    if option in row.get("journal_conflicts", ()):
                        conflicts += 1
                        continue
                    if option in row.get("journal_invalid", ()):
                        invalid += 1
                        continue
                    pane_key = "session" if option == "@holy_seen_v1" else row["window_index"] + ":" + row["pane_index"]
                    key = (socket_name, row["session_name"], pane_key, option)
                    saved_val = saved_by_key.get(key)
                    value = row.get(option, "")
                    if (saved_val is not None and not journal_valid(option, saved_val)) or (value and not journal_valid(option, value)):
                        invalid += 1
                        continue
                    if not value and saved_val is not None and restore:
                        value = tmux(row, option, saved_val)
                        row[option] = value
                        if value and not journal_valid(option, value):
                            invalid += 1
                            continue
                    if not value or (saved_val is not None and journal_canonical(value) == journal_canonical(saved_val)):
                        continue
                    if saved_val is not None:
                        stamp, previous = journal_stamp(value), journal_stamp(saved_val)
                        if stamp < previous:
                            continue
                        if stamp == previous:
                            if option == "@holy_seen_v1":
                                if journal_canonical(value) <= journal_canonical(saved_val):
                                    continue
                            else:
                                conflicts += 1
                                continue
                    candidates.append((key, option, value))
            if candidates:
                db.execute("BEGIN IMMEDIATE")
                for key, option, value in candidates:
                    if canceled():
                        raise JournalError("canceled")
                    saved = db.execute(
                        "SELECT wire_value FROM host_indicator_state WHERE socket_name=? AND session_name=? AND pane_key=? AND option_name=?",
                        key,
                    ).fetchone()
                    if saved:
                        if not journal_valid(option, saved[0]):
                            invalid += 1
                            continue
                        if journal_canonical(value) == journal_canonical(saved[0]):
                            continue
                        stamp, previous = journal_stamp(value), journal_stamp(saved[0])
                        if stamp < previous:
                            continue
                        if stamp == previous:
                            if option == "@holy_seen_v1":
                                if journal_canonical(value) <= journal_canonical(saved[0]):
                                    continue
                            else:
                                conflicts += 1
                                continue
                    db.execute(
                        "INSERT INTO host_indicator_state VALUES (?,?,?,?,?) "
                        "ON CONFLICT(socket_name,session_name,pane_key,option_name) DO UPDATE SET wire_value=excluded.wire_value",
                        key + (value,),
                    )
                db.commit()
        finally:
            db.close()
    if invalid:
        raise JournalError("invalid_register:" + str(invalid))
    if conflicts:
        raise JournalError("equal_stamp_conflict:" + str(conflicts))


def journal_main():
    """Existing producer hook/launch/local-monitor command contract."""
    try:
        mode, requested_db, prefix_json, busy_timeout, target = sys.argv[1:]
        target = target or os.environ.get("TMUX_PANE", "")
        prefix = json.loads(prefix_json)

        def tmux(*args):
            return subprocess.check_output(prefix + list(args), text=True, stderr=subprocess.PIPE).rstrip("\n")

        fmt = "\x1f".join("#{" + field + "}" for field in JOURNAL_FIELDS)
        output = tmux("list-panes", *(["-s", "-t", target] if target else ["-a"]), "-F", fmt)
        rows = []
        for line in output.splitlines():
            values = line.split("\x1f")
            if len(values) != len(JOURNAL_FIELDS):
                raise JournalError("malformed_tmux_journal_snapshot")
            rows.append(dict(zip(JOURNAL_FIELDS, values)))

        def restore(row, option, saved):
            scope, destination = ("-q", row["session_id"]) if option == "@holy_seen_v1" else ("-pq", row["pane_id"])
            tmux("if-shell", "-F", "-t", row["pane_id"], "#{!:#{" + option + "}}",
                 "set-option " + scope + " -t " + destination + " " + option + " " + journal_quote(saved))
            return tmux("display-message", "-p", "-t", row["pane_id"], "#{" + option + "}")

        if mode == "monitor":
            def reconcile(row, wire):
                tmux("if-shell", "-F", "-t", row["pane_id"], journal_failure_condition(row),
                     "set-option -pq -t " + row["pane_id"] + " @holy_agent_state_v1 " + journal_quote(wire))
                return tmux("display-message", "-p", "-t", row["pane_id"], "#{@holy_agent_state_v1}")
            journal_reconcile_codex(rows, reconcile)
        journal_sync(rows, restore, float(busy_timeout), requested_db, mode != "snapshot")
        if mode == "monitor":
            fields = ("session_name", "pane_id", JOURNAL_OPTIONS[0], JOURNAL_OPTIONS[1], JOURNAL_OPTIONS[2],
                      JOURNAL_OPTIONS[4], "pane_dead", "pane_current_command", "window_activity",
                      "@holy_watcher_v1", JOURNAL_OPTIONS[3])
            for row in rows:
                print("\x1f".join(row[field] for field in fields))
    except subprocess.CalledProcessError as error:
        # Identify the failed executable, verb and target without logging
        # register values or the format/if-shell body. Match the link's 4 KiB
        # diagnostic budget and escape control bytes in names.
        arguments = error.cmd[len(prefix):]
        identity = prefix + arguments[:1]
        if "-t" in arguments:
            index = arguments.index("-t")
            identity += arguments[index:index + 2]
        command = json.dumps(identity, ensure_ascii=True)[:4096]
        print("Holy host state mirror failed: tmux command " + command + " exited " + str(error.returncode), file=sys.stderr)
        raise SystemExit(1)
    except Exception as error:
        print("Holy host state mirror failed: " + type(error).__name__ + ": " + str(error), file=sys.stderr)
        raise SystemExit(1)
