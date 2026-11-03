"""Host-owned register journal shared by producer hooks and the viewer helper.

No viewer database, schema migration, or background service. This source is
bundled into both entry points; old producer command arguments remain valid.
"""
import json
import os
import re
import sqlite3
import subprocess
import sys

JOURNAL_OPTIONS = ("@holy_agent_state_v1", "@holy_agent_last_finished_v1",
                   "@holy_agent_last_used_v1", "@holy_harness_identity_v1", "@holy_seen_v1")
JOURNAL_FIELDS = ("socket_path", "session_name", "session_id", "pane_id", "window_index", "pane_index",
                  "@holy_runtime", "@holy_agent_state_owner_v1", "@holy_host_state_db_v1") + JOURNAL_OPTIONS + (
                  "pane_dead", "pane_current_command", "window_activity", "@holy_watcher_v1")
JOURNAL_SCHEMA = """CREATE TABLE IF NOT EXISTS host_indicator_state (
socket_name TEXT NOT NULL, session_name TEXT NOT NULL, pane_key TEXT NOT NULL,
option_name TEXT NOT NULL, wire_value TEXT NOT NULL,
PRIMARY KEY (socket_name, session_name, pane_key, option_name));"""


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


def journal_sync(rows, tmux, busy_timeout, requested_db="", restore=True, canceled=lambda: False):
    """Live values win; only a still-missing register may be restored.

    All comparisons and journal writes happen under the existing writer lock.
    An equal-time disagreement is reported, never resolved by arrival order.
    Seen state retains its existing canonical-wire tie break.
    """
    requested_db = os.environ.get("HOLY_HOST_STATE_DATABASE") or requested_db
    default_db = os.path.expanduser("~/Library/Application Support/org.holyghostty.app/HolyGhostty/holy-ghostty.sqlite3")
    groups, conflicts, invalid = {}, 0, 0
    for row in rows:
        if row.get("@holy_runtime") or row.get("@holy_agent_state_owner_v1") == "holy":
            path = requested_db or row.get("@holy_host_state_db_v1") or default_db
            groups.setdefault(path, []).append(row)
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
            if canceled():
                raise JournalError("canceled")
            db.execute("BEGIN IMMEDIATE")
            for row in group:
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
                    key = (os.path.realpath(row["socket_path"]), row["session_name"], pane_key, option)
                    saved = db.execute("SELECT wire_value FROM host_indicator_state WHERE socket_name=? AND session_name=? AND pane_key=? AND option_name=?", key).fetchone()
                    value = row.get(option, "")
                    if (saved and not journal_valid(option, saved[0])) or (value and not journal_valid(option, value)):
                        invalid += 1
                        continue
                    if not value and saved and restore:
                        value = tmux(row, option, saved[0])
                        row[option] = value
                        if value and not journal_valid(option, value):
                            invalid += 1
                            continue
                    if not value or (saved and journal_canonical(value) == journal_canonical(saved[0])):
                        continue
                    if saved:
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
                    db.execute("INSERT INTO host_indicator_state VALUES (?,?,?,?,?) ON CONFLICT(socket_name,session_name,pane_key,option_name) DO UPDATE SET wire_value=excluded.wire_value", key + (value,))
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
