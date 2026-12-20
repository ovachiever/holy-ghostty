#!/usr/bin/env python3
"""Execution-host roster and explicit worker worktree lifecycle.

The default roster read has no terminal input, session creation or close API.
--worktree-action invokes guarded agent-do provisioning/removal explicitly.

One implementation serves three callers: `scripts/holy-roster.py` (the Lead
CLI, which executes this file in its own namespace), Holy on the local machine
(which runs this bundled file directly), and the Host Link helper's
`roster.reap` read, which runs it with its sibling sources embedded in
`HOLY_REAP_EMBEDDED` and passes the helper's own tmux inventory on stdin.
"""

import argparse
import hashlib
import fcntl
import stat
import uuid
import base64
from collections import defaultdict
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import threading
import time
import types

# Holy runs this file from inside its signed app bundle; never write bytecode beside it.
sys.dont_write_bytecode = True

EMBEDDED = globals().get("HOLY_REAP_EMBEDDED")
SOURCE = (
    None
    if EMBEDDED is not None
    else Path(globals().get("HOLY_REAP_SOURCE") or Path(__file__).resolve().parent)
)
# Holy's consumer is never the session that launched it (same list as the helper's COORD_CONSUMER_STRIP).
CONSUMER_STRIP = (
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
)
# Evidence whose absence leaves every row unknown. Board and Coord failures
# name one root and are scoped to the rows that root can speak for.
GLOBAL_ERRORS = ("inventory_unavailable", "estate_unavailable", "processes_unavailable")
LEAD_NOTE_PREFIXES = ("lead ", "lead:", "lead \u00b7", "lead -")


def module(name):
    if EMBEDDED is not None:
        result = types.ModuleType(name)
        exec(compile(EMBEDDED[name + ".py"], "<" + name + ">", "exec"), result.__dict__)
        return result
    spec = importlib.util.spec_from_file_location(name, SOURCE / (name + ".py"))
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


roster = module("holy_host_roster")
journal = module("holy_host_journal")
POLICY = json.loads(
    EMBEDDED["holy_worker_reap_policy.json"]
    if EMBEDDED is not None
    else (SOURCE / "holy_worker_reap_policy.json").read_text()
)
MANNAMATCH = re.compile(r"\bmn-[0-9a-f]{6,}\b")


def evaluate(facts):
    failed = [
        guard for guard in POLICY["guards"] if facts.get(guard["fact"]) is not True
    ]
    return {
        "reap_verdict": failed[0]["verdict"] if failed else POLICY["safe_verdict"],
        "reasons": [
            ("Unknown: " if facts.get(g["fact"]) is None else "") + g["reason"]
            for g in failed
        ],
    }


def command(args, cwd=None):
    # Do not refresh Git's index or inherit an enclosing worktree override.
    env = {
        k: v
        for k, v in os.environ.items()
        if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE") + CONSUMER_STRIP
    }
    env["GIT_OPTIONAL_LOCKS"] = "0"
    if args[0] == "agent-do" and os.environ.get("HOLY_REAP_AGENT_DO"):
        # The caller resolved agent-do itself; a GUI launch has no login PATH.
        args = [os.environ["HOLY_REAP_AGENT_DO"]] + list(args[1:])
    result = subprocess.run(
        args,
        cwd=cwd,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=15,
    )
    if result.returncode:
        raise RuntimeError("command_failed:" + os.path.basename(args[0]))
    return result.stdout


def is_lead_note(note):
    text = (note or "").strip().lower()
    return text == "lead" or text.startswith(LEAD_NOTE_PREFIXES)


def under(directory, root):
    return bool(directory) and (
        directory == root or directory.startswith(root.rstrip("/") + "/")
    )


def git_evidence(directory):
    if not directory:
        return None, None
    path = Path(directory)
    if not path.exists():
        # A removed worktree cannot prove its branch was merged.
        return True, None
    try:
        clean = not command(
            [
                "git",
                "-C",
                str(path),
                "status",
                "--porcelain=v1",
                "--untracked-files=all",
            ]
        )
        command(["git", "-C", str(path), "rev-parse", "--verify", "main^{commit}"])
        cherry = command(["git", "-C", str(path), "cherry", "main", "HEAD"])
        merges = command(["git", "-C", str(path), "rev-list", "--merges", "main..HEAD"])
        return clean, not merges.strip() and not any(
            line.startswith("+") for line in cherry.splitlines()
        )
    except (OSError, RuntimeError, subprocess.TimeoutExpired):
        return None, None


def read_boards():
    estate = json.loads(command(["agent-do", "manna", "estate", "--json"]))
    if not isinstance(estate.get("boards"), list):
        raise ValueError("invalid_estate")
    issues, errors = defaultdict(list), []
    for board in estate["boards"]:
        root = board.get("root")
        if not root or not board.get("exists"):
            continue
        try:
            # Canonical append/rewrite board rows, not derived UI labels such as active/ready.
            records = {}
            for line in (Path(root) / ".manna/issues.jsonl").read_text().splitlines():
                item = json.loads(line)
                if not isinstance(item.get("id"), str) or not isinstance(
                    item.get("status"), str
                ):
                    raise ValueError("invalid_board_item")
                records[item["id"]] = item
            for item in records.values():
                issues[item["id"]].append(dict(item, board=root))
        except (OSError, ValueError, TypeError) as error:
            errors.append("board_unavailable:" + root + ":" + type(error).__name__)
    return issues, errors


def read_drops(board):
    # `coord drops` registers its caller. Its read-only project contract locates
    # the ledger without renewing presence; read that JSON snapshot directly.
    project = json.loads(
        command(["agent-do", "coord", "project", "inspect", "--json"], cwd=board)
    )
    if (
        project.get("success") is not True
        or project.get("contract") != "coord-project/1"
    ):
        raise ValueError("unknown_coord_storage")
    phase = project["migration"]["phase"]
    if phase == "active":
        root = Path(project["project"]["common_dir"]) / "agent-do/coord-canonical"
    elif phase == "legacy":
        root = Path(project["checkout"]["id"]) / "agent-do/coord"
    else:
        raise ValueError("coord_migration_incomplete")
    payload = json.loads((root / "drops.json").read_text())
    if not isinstance(payload.get("drops"), list):
        raise ValueError("invalid_coord_ledger")
    for drop in payload["drops"]:
        if (
            not isinstance(drop, dict)
            or drop.get("status") not in ("open", "resolved")
            or drop.get("kind", "info") not in ("info", "action")
        ):
            raise ValueError("invalid_coord_drop")
    return payload["drops"]


def decode_note(value):
    if not value:
        return ""
    try:
        return base64.b64decode(value, validate=True).decode("utf-8")
    except (ValueError, UnicodeError):
        return None


def process_evidence():
    rows = {}
    for line in command(["/bin/ps", "-axo", "pid=,ppid=,lstart=,comm="]).splitlines():
        fields = line.strip().split(None, 7)
        if len(fields) == 8:
            token = hashlib.sha256(" ".join(fields[2:7]).encode()).hexdigest()[:24]
            rows[int(fields[0])] = (
                int(fields[1]),
                Path(fields[7]).name.lstrip("-"),
                token,
            )
    return rows


def children_clear(panes, processes):
    if processes is None:
        return None
    for pane in panes:
        try:
            root = int(pane["pane_pid"])
        except (KeyError, ValueError):
            return None
        if pane.get("pane_dead") == "1":
            continue
        if root not in processes:
            return None
        descendants, frontier = {root}, {root}
        while frontier:
            frontier = {
                pid
                for pid, value in processes.items()
                if value[0] in frontier and pid not in descendants
            }
            descendants.update(frontier)
        agents = [
            pid
            for pid in descendants
            if processes[pid][1] in ("codex", "claude", "agy", "antigravity")
        ]
        # The long-lived pane runtime may be idle; a second/nested runtime is not proved idle by its parent's hook.
        if len(agents) > 1:
            return False
        if agents:
            try:
                owner = pane["@holy_hook_owner_v1"].split("|")
                metadata = json.loads(
                    base64.b64decode(pane["@holy_harness_metadata_v1"], validate=True)
                )
                lifecycle_fields = pane["@holy_agent_state_v1"].split("|")
                if (
                    len(owner) != 8
                    or owner[0] != "v1"
                    or owner[2:5] != [pane["pid"], pane["start_time"], pane["pane_pid"]]
                    or int(owner[5]) != agents[0]
                    or len(processes[agents[0]]) < 3
                    or owner[6] != processes[agents[0]][2]
                    or metadata.get("version") != 1
                    or metadata.get("owner") != pane["@holy_hook_owner_v1"]
                    or metadata.get("ended") is True
                    or metadata.get("conversation") != owner[7]
                    or lifecycle_fields[5] != owner[7]
                    or lifecycle_fields[1] != owner[1]
                ):
                    return None
            except (KeyError, ValueError, IndexError, TypeError):
                return None
        foreground = pane.get("pane_current_command", "")
        # tmux names the resolved executable: the native Claude runtime behind `bin/claude` is `claude.exe`.
        if foreground not in (
            "zsh",
            "bash",
            "sh",
            "fish",
            "codex",
            "claude",
            "claude.exe",
            "agy",
            "antigravity",
        ):
            return None
    return True


def lifecycle(panes):
    states, harnesses = [], set()
    complete = True
    for pane in panes:
        wire = pane.get("@holy_agent_state_v1", "")
        if (
            not journal.journal_valid("@holy_agent_state_v1", wire)
            or pane.get("@holy_agent_state_owner_v1") != "holy"
        ):
            complete = False
            continue
        fields = wire.split("|")
        states.append(fields[2])
        if fields[5]:
            harnesses.add(fields[5])
    return states, harnesses, complete and len(states) == len(panes)


def linked_items(text, harnesses, issues):
    ids = set(MANNAMATCH.findall(text))
    for item_id, candidates in issues.items():
        for item in candidates:
            if (
                item.get("harness_session_id") in harnesses
                or item.get("claimed_by") in harnesses
                or harnesses.intersection(item.get("worker_harness_ids", []))
            ):
                ids.add(item_id)
    return sorted(ids), [
        item for item_id in sorted(ids) for item in issues.get(item_id, [])
    ]


def join_rows(
    panes,
    memberships,
    issues,
    drops_by_board,
    processes,
    complete=True,
    boards_unavailable=(),
    coord_unavailable=(),
):
    """`complete` is host-wide evidence. `boards_unavailable` and `coord_unavailable`
    name roots whose failure leaves only the rows that root speaks for unknown:
    rows working under the root, rows linked to its items, and (for boards)
    rows naming an item no loaded board holds."""
    groups = defaultdict(list)
    for pane in panes:
        groups[(pane["socket_id"], pane["session_name"])].append(pane)
    mounted = defaultdict(list)
    for member in memberships:
        mounted[(member["tmux_socket"], member["tmux_session_name"])].append(member)
    output = []
    git_cache = {}
    for key in sorted(groups.keys() | mounted.keys()):
        current, viewers = groups[key], mounted[key]
        manna_worker = (
            re.fullmatch(
                r"manna-worker-mn-[0-9a-f]{6}(?:-[0-9a-f]+)?", key[1], re.IGNORECASE
            )
            is not None
        )
        if (
            not viewers
            and not manna_worker
            and not any(
                p.get("@holy_runtime") or p.get("@holy_agent_state_owner_v1") == "holy"
                for p in current
            )
        ):
            continue
        first = current[0] if current else {}
        # Combine every viewer and pane. No single view can erase another view's guard.
        notes = [v["note"] for v in viewers] + [
            decode_note(p.get("@holy_note_v1", "")) for p in current
        ]
        if manna_worker:
            for pane in current:
                if not pane.get("@holy_note_v1"):
                    match = re.search(
                        r"/\.dev/worktrees/manna-(mn-[0-9a-f]{6})(?:/.*)?$",
                        pane.get("@holy_working_directory")
                        or pane.get("pane_current_path", ""),
                    )
                    if match:
                        notes.append(match.group(1))
        titles = [v["title"] for v in viewers] + [
            decode_note(p.get("@holy_title_v1", "")) or p.get("@holy_title", "")
            for p in current
        ]
        notes_valid = all(note is not None for note in notes)
        states, harnesses, hooks_known = lifecycle(current)
        ids, items = linked_items(
            "\n".join(x for x in notes + titles if x), harnesses, issues
        )
        directories = {
            p.get("@holy_working_directory") or p.get("pane_current_path")
            for p in current
        }
        resolved = {i["id"] for i in items}
        item_boards = {i["board"] for i in items}
        board_gap = any(
            under(d, root) for root in boards_unavailable for d in directories
        ) or (bool(boards_unavailable) and bool(set(ids) - resolved))
        coord_gap = any(
            root in item_boards or any(under(d, root) for d in directories)
            for root in coord_unavailable
        )
        for directory in directories:
            if directory not in git_cache:
                git_cache[directory] = git_evidence(directory)
        clean_results = [git_cache[directory] for directory in directories]
        git_clean = (
            all(x[0] is True for x in clean_results)
            if clean_results and all(x[0] is not None for x in clean_results)
            else None
        )
        merged = (
            all(x[1] is True for x in clean_results)
            if clean_results and all(x[1] is not None for x in clean_results)
            else None
        )
        drop_clear = True if items else None
        for item in items:
            drops = drops_by_board.get(item["board"])
            if drops is None:
                drop_clear = None
                continue
            addressed = (
                {item.get("claimed_by"), item.get("harness_session_id")}
                | harnesses
                | set(item.get("worker_coord_ids", []))
            )
            addressed.discard(None)
            for drop in drops:
                assignment = drop.get("for_item") or {}
                if not isinstance(assignment, dict):
                    assignment = {}
                # Conservative: preserve unresolved stale action evidence as well.
                if (
                    drop.get("status") == "open"
                    and drop.get("kind") == "action"
                    and (
                        assignment.get("id") in ids
                        or assignment.get("claimant") in addressed
                        or assignment.get("issue_id") in ids
                        or drop.get("for_agent_id") in addressed
                        or drop.get("for") in addressed
                    )
                ):
                    drop_clear = False
        # Repo-wide broadcasts (`for: any`, `for: overseer`) address no single worker and are not guards here.
        lead = (
            any(v["is_lead"] for v in viewers)
            or any(p.get("@holy_lead_v1") == "1" for p in current)
            or key[1].startswith("holy-lead-")
            or any(is_lead_note(note) for note in notes if note)
        )
        pinned = any(v["today_pinned"] for v in viewers) or any(
            p.get("@holy_today_pin_v1") == "1" for p in current
        )
        child_clear = children_clear(current, processes) if current else None
        # A pane created before explicit flag writes carries "" (unset), read as off; malformed values stay unknown.
        flags_known = bool(viewers) or all(
            p.get("@holy_lead_v1") in ("", "0", "1")
            and p.get("@holy_today_pin_v1") in ("", "0", "1")
            for p in current
        )
        facts = dict(
            not_lead=not lead,
            not_today_pinned=not pinned,
            linked=bool(ids),
            tickets_done=bool(ids)
            and resolved == set(ids)
            and all(i["status"] == "done" for i in items),
            not_working="working" not in states and child_clear is not False,
            not_needs_user="needs-user" not in states,
            git_clean=git_clean,
            commits_merged=merged,
            drops_clear=drop_clear,
            evidence_complete=complete
            and not board_gap
            and not coord_gap
            and bool(current)
            and hooks_known
            and notes_valid
            and flags_known
            and child_clear is True
            and all(v["fresh"] for v in viewers),
        )
        indicator = (
            "working"
            if "working" in states or child_clear is False
            else "needs-user"
            if "needs-user" in states
            else "inactive"
        )
        if not hooks_known:
            indicator = (
                "sleeping"
                if not current or all(p.get("pane_dead") == "1" for p in current)
                else "unknown"
            )
        elif indicator == "inactive":
            finished = max(
                (
                    journal.journal_stamp(p.get("@holy_agent_last_finished_v1", ""))
                    for p in current
                ),
                default=0,
            )
            seen_values = [p.get("@holy_seen_v1", "") for p in current]
            seen = min(
                (
                    int(w.split("|")[2])
                    if journal.journal_valid("@holy_seen_v1", w)
                    and w.split("|")[1] == "seen"
                    else 0
                    for w in seen_values
                ),
                default=0,
            )
            used = max(
                (
                    journal.journal_stamp(p.get("@holy_agent_last_used_v1", ""))
                    for p in current
                ),
                default=0,
            )
            if finished > seen:
                indicator = "unread"
            elif used and time.localtime(used / 1000)[:3] == time.localtime()[:3]:
                indicator = "used-today"
        row = dict(
            session_uuid=viewers[0]["session_uuid"] if viewers else None,
            tmux_socket=key[0],
            tmux_session_name=key[1],
            tmux_session_id=first.get("session_id"),
            runtime=first.get("@holy_runtime")
            or (viewers[0]["runtime"] if viewers else "unknown"),
            title=next((x for x in titles if x), key[1]),
            note="\n".join(dict.fromkeys(x for x in notes if x)),
            is_lead=lead,
            today_pinned=pinned,
            roster_state="in_left_menu"
            if any(v["fresh"] for v in viewers)
            else "unknown"
            if viewers
            else "detached_tmux_only",
            viewers=viewers,
            indicator_state=indicator,
            manna_item=[{k: i[k] for k in ("id", "board", "status")} for i in items],
            git_clean=git_clean,
            facts=facts,
        )
        row.update(evaluate(facts))
        output.append(row)
    return output


def read_inventory(stream):
    """The Host Link helper's own complete census rows, passed on stdin."""
    rows = json.load(stream)
    if not isinstance(rows, list) or any(
        not isinstance(row, dict)
        or any(not isinstance(k, str) or not isinstance(v, str) for k, v in row.items())
        for row in rows
    ):
        raise ValueError("invalid_inventory")
    return rows


def collect(socket, collector=None):
    if collector is None:
        agent = module("holy_host_agent")
        identity = module("holy_host_identity")
        agent.host_server_epoch = identity.host_server_epoch
        agent.host_socket_is_valid = identity.host_socket_is_valid
        agent.host_socket_arguments = identity.host_socket_arguments
        children = agent.Children()
        collector = agent.Collector(
            shutil.which("tmux") or "tmux", agent.boot_identity(children), children
        )
    rows = []
    collector.collect(socket, threading.Event(), 10, rows.append)
    return rows


def worktree_coordinates(root, item):
    if (
        not isinstance(root, str)
        or not os.path.isabs(root)
        or any(ord(c) < 32 for c in root)
        or not re.fullmatch(r"mn-[0-9a-f]{6}", item)
    ):
        raise ValueError("invalid_worktree_request")
    primary = Path(root)
    if (
        str(primary.resolve()) != root
        or not (primary / ".git").is_dir()
        or not (primary / ".manna").is_dir()
    ):
        raise ValueError("worktree_requires_canonical_board_root")
    top = command(["git", "-C", root, "rev-parse", "--show-toplevel"]).strip()
    common = command(
        ["git", "-C", root, "rev-parse", "--path-format=absolute", "--git-common-dir"]
    ).strip()
    if top != root or Path(common).resolve() != primary / ".git":
        raise ValueError("worktree_requires_primary_checkout")
    path = primary / ".dev/worktrees" / ("manna-" + item)
    if str(path.resolve()) != str(path):
        raise ValueError("symlinked_worktree_path")
    return primary, path


def worktree_inventory():
    """Inspect every named socket in tmux's user directory, including detached sessions.

    Dead socket files (ECONNREFUSED/ENOENT) are skipped before spawning tmux so
    leftover test sockets cannot exhaust Host Link budgets. A socket that exists
    and cannot be proved absent or read still blocks provisioning/removal. Both
    pane cwd and Holy's recorded cwd count, since a worker can cd away while
    still owning its assigned checkout.
    """
    directories = {
        Path(os.environ.get("TMUX_TMPDIR", "/tmp")) / ("tmux-" + str(os.getuid()))
    }
    agent = module("holy_host_agent")
    identity = module("holy_host_identity")
    agent.host_server_epoch = identity.host_server_epoch
    agent.host_socket_is_valid = identity.host_socket_is_valid
    agent.host_socket_arguments = identity.host_socket_arguments
    collector = None
    rows = []
    for directory in directories:
        if not directory.exists():
            continue
        for entry in directory.iterdir():
            try:
                mode = entry.lstat().st_mode
            except FileNotFoundError:
                continue
            if not stat.S_ISSOCK(mode) or agent.worktree_socket_absent(str(entry)):
                continue
            try:
                if collector is None:
                    children = agent.Children()
                    collector = agent.Collector(
                        shutil.which("tmux") or "tmux",
                        agent.boot_identity(children),
                        children,
                    )
                rows.extend(collect(entry.name, collector))
            except Exception:
                if not agent.worktree_socket_absent(str(entry)):
                    raise
    return rows


def worktree_unoccupied(path, inventory):
    for row in inventory():
        for key in ("@holy_working_directory", "pane_current_path"):
            value = row.get(key)
            if value and under(str(Path(value).resolve()), str(path)):
                raise ValueError("worktree_in_use_by_live_session")


def worktree_binding(primary, path):
    # Reuse agent-do's owner-checked, locked writer, also used by worktree add.
    # It is part of the installed tool, never loaded from the target repository.
    binary = os.environ.get("HOLY_REAP_AGENT_DO") or shutil.which("agent-do")
    if not binary:
        raise ValueError("agent_do_missing")
    helper = Path(binary).resolve().parent / "lib/worktree_bindings.py"
    if not helper.is_file() or helper.stat().st_uid != os.getuid():
        raise ValueError("worktree_binding_tool_unavailable")
    store = command(
        [sys.executable, str(helper), "bind", str(primary), str(path)]
    ).strip()
    if store != str(primary / ".zpc"):
        raise ValueError("worktree_binding_not_canonical")
    return store


def worker_worktree(root, item, action, token, inventory=worktree_inventory):
    """One production path for local/SSH provision, rollback and completed-worker prune."""
    primary, path = worktree_coordinates(root, item)
    if action not in ("prepare", "rollback", "prune") or str(uuid.UUID(token)) != token:
        raise ValueError("invalid_worktree_action")
    # Serialize this checkout's lifecycle across app instances and Host Link helpers.
    lock = primary / ".git/holy-worker-worktrees.lock"
    descriptor = os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "a+") as handle:
        if os.fstat(handle.fileno()).st_uid != os.getuid():
            raise ValueError("unsafe_worktree_lock")
        fcntl.flock(handle, fcntl.LOCK_EX)
        worktree_unoccupied(path, inventory)
        existed = path.exists()
        branch = "manna/" + item
        if existed:
            if not (path / ".git").is_file():
                raise ValueError("not_a_linked_worktree")
            common = command(
                [
                    "git",
                    "-C",
                    str(path),
                    "rev-parse",
                    "--path-format=absolute",
                    "--git-common-dir",
                ]
            ).strip()
            actual = command(
                ["git", "-C", str(path), "symbolic-ref", "--short", "HEAD"]
            ).strip()
            registered = command(
                ["git", "-C", root, "worktree", "list", "--porcelain", "-z"]
            )
            records = [
                dict(
                    field.split(" ", 1) for field in record.split("\0") if " " in field
                )
                for record in registered.split("\0\0")
            ]
            if (
                Path(common).resolve() != primary / ".git"
                or actual != branch
                or not any(
                    record.get("worktree") == str(path)
                    and record.get("branch") == "refs/heads/" + branch
                    for record in records
                )
            ):
                raise ValueError("worktree_identity_mismatch")
            if command(
                [
                    "git",
                    "-C",
                    str(path),
                    "status",
                    "--porcelain=v1",
                    "--untracked-files=all",
                ]
            ):
                raise ValueError("worktree_has_uncommitted_changes")
        elif action != "prepare":
            return dict(path=str(path), created="false", removed="false")
        marker = primary / ".git" / ("holy-worker-created-" + item + ".json")
        if action == "prepare":
            if not existed:
                if os.path.lexists(marker):
                    raise ValueError("stale_worktree_creation_receipt")
                command(["agent-do", "git", "worktree", "add", branch], cwd=root)
                head = command(["git", "-C", str(path), "rev-parse", "HEAD"]).strip()
                fd = os.open(
                    marker, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600
                )
                with os.fdopen(fd, "w") as receipt:
                    json.dump(
                        dict(token=token, head=head, inode=path.stat().st_ino), receipt
                    )
            try:
                store = worktree_binding(primary, path)
            except Exception:
                if not existed:
                    worktree_unoccupied(path, inventory)
                    command(
                        ["agent-do", "git", "worktree", "remove", str(path)], cwd=root
                    )
                    marker.unlink()
                raise
            worktree_unoccupied(path, inventory)
            return dict(
                path=str(path),
                branch=branch,
                created=str(not existed).lower(),
                zpc_store=store,
            )
        if action == "rollback":
            if marker.is_symlink():
                raise ValueError("unsafe_creation_receipt")
            receipt = json.loads(marker.read_text())
            head = command(["git", "-C", str(path), "rev-parse", "HEAD"]).strip()
            if receipt != dict(token=token, head=head, inode=path.stat().st_ino):
                raise ValueError("worktree_changed_since_creation")
        else:
            # Re-read the canonical ticket after the session has actually closed.
            records = [
                json.loads(line)
                for line in (primary / ".manna/issues.jsonl").read_text().splitlines()
                if line.strip()
            ]
            matches = [record for record in records if record.get("id") == item]
            if not matches or matches[-1].get("status") != "done":
                raise ValueError("worktree_ticket_not_done")
            if git_evidence(str(path)) != (True, True):
                raise ValueError("worktree_not_clean_and_merged")
        worktree_unoccupied(path, inventory)
        command(["agent-do", "git", "worktree", "remove", str(path)], cwd=root)
        if marker.exists() and not marker.is_symlink():
            marker.unlink()
        return dict(path=str(path), created="false", removed="true")


def worktree_zpc_bound(primary, path):
    binary = os.environ.get("HOLY_REAP_AGENT_DO") or shutil.which("agent-do")
    if not binary:
        return False
    helper = Path(binary).resolve().parent / "lib/worktree_bindings.py"
    if not helper.is_file() or helper.stat().st_uid != os.getuid():
        return False
    spec = importlib.util.spec_from_file_location("_holy_worktree_bindings", helper)
    wb = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = wb
    spec.loader.exec_module(wb)
    return wb.target(wb.read_registry(), str(path)) == str(primary / ".zpc")


def reconcile_worktree(root, item, action, token):
    """Read-only reconciliation for an interrupted Host Link worker.worktree mutation."""
    try:
        primary, path = worktree_coordinates(root, item)
        if (
            action not in ("prepare", "rollback", "prune")
            or str(uuid.UUID(token)) != token
        ):
            return dict(status="unknown")
    except Exception:
        return dict(status="unknown")
    lock = primary / ".git/holy-worker-worktrees.lock"
    handle = None
    try:
        if os.path.lexists(lock):
            if lock.is_symlink():
                return dict(status="unknown")
            fd = os.open(lock, os.O_RDONLY | os.O_NOFOLLOW)
            handle = os.fdopen(fd, "r")
            if os.fstat(handle.fileno()).st_uid != os.getuid():
                return dict(status="unknown")
            fcntl.flock(handle, fcntl.LOCK_SH)
        marker = primary / ".git" / ("holy-worker-created-" + item + ".json")
        existed = os.path.lexists(path)
        marker_exists = os.path.lexists(marker)
        if marker_exists and marker.is_symlink():
            return dict(status="unknown")
        branch = "manna/" + item
        if action == "prepare":
            if not existed and not marker_exists:
                return dict(status="not_applied")
            if (
                not existed
                or path.is_symlink()
                or not path.is_dir()
                or not (path / ".git").is_file()
            ):
                return dict(status="unknown")
            common = command(
                [
                    "git",
                    "-C",
                    str(path),
                    "rev-parse",
                    "--path-format=absolute",
                    "--git-common-dir",
                ]
            ).strip()
            actual = command(
                ["git", "-C", str(path), "symbolic-ref", "--short", "HEAD"]
            ).strip()
            registered = command(
                ["git", "-C", root, "worktree", "list", "--porcelain", "-z"]
            )
            records = [
                dict(
                    field.split(" ", 1) for field in record.split("\0") if " " in field
                )
                for record in registered.split("\0\0")
            ]
            if (
                Path(common).resolve() != primary / ".git"
                or actual != branch
                or not any(
                    record.get("worktree") == str(path)
                    and record.get("branch") == "refs/heads/" + branch
                    for record in records
                )
            ):
                return dict(status="unknown")
            if not worktree_zpc_bound(primary, path):
                return dict(status="unknown")
            if marker_exists:
                receipt = json.loads(marker.read_text())
                if receipt.get("token") == token:
                    payload = json.dumps(
                        dict(
                            path=str(path),
                            branch=branch,
                            created="true",
                            zpc_store=str(primary / ".zpc"),
                        )
                    )
                    return dict(
                        status="applied", stdout=payload, stderr="", exit_code="0"
                    )
                if not command(
                    [
                        "git",
                        "-C",
                        str(path),
                        "status",
                        "--porcelain=v1",
                        "--untracked-files=all",
                    ]
                ):
                    return dict(status="not_applied")
                return dict(status="unknown")
            if not command(
                [
                    "git",
                    "-C",
                    str(path),
                    "status",
                    "--porcelain=v1",
                    "--untracked-files=all",
                ]
            ):
                payload = json.dumps(
                    dict(
                        path=str(path),
                        branch=branch,
                        created="false",
                        zpc_store=str(primary / ".zpc"),
                    )
                )
                return dict(status="applied", stdout=payload, stderr="", exit_code="0")
            return dict(status="unknown")
        if not existed and not marker_exists:
            payload = json.dumps(dict(path=str(path), created="false", removed="true"))
            return dict(status="applied", stdout=payload, stderr="", exit_code="0")
        if (
            action == "rollback"
            and existed
            and marker_exists
            and not path.is_symlink()
            and path.is_dir()
            and (path / ".git").is_file()
        ):
            receipt = json.loads(marker.read_text())
            head = command(["git", "-C", str(path), "rev-parse", "HEAD"]).strip()
            if receipt == dict(token=token, head=head, inode=path.stat().st_ino):
                return dict(status="not_applied")
        if (
            action == "prune"
            and existed
            and not path.is_symlink()
            and path.is_dir()
            and (path / ".git").is_file()
        ):
            return dict(status="not_applied")
        return dict(status="unknown")
    except Exception:
        return dict(status="unknown")
    finally:
        if handle is not None:
            handle.close()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worktree-action", choices=("prepare", "rollback", "prune"))
    parser.add_argument("--reconcile", action="store_true")
    parser.add_argument("--board-root")
    parser.add_argument("--item")
    parser.add_argument("--token")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--reapable-only", action="store_true")
    parser.add_argument("--socket", default="holy")
    parser.add_argument(
        "--inventory-stdin", action="store_true", help=argparse.SUPPRESS
    )
    args = parser.parse_args(argv)
    if args.worktree_action:
        if args.inventory_stdin:
            raise ValueError("worktree_requires_fresh_inventory")
        outcome = reconcile_worktree if args.reconcile else worker_worktree
        print(
            json.dumps(
                outcome(args.board_root, args.item, args.worktree_action, args.token)
            )
        )
        return 0
    errors = []
    try:
        panes = (
            read_inventory(sys.stdin) if args.inventory_stdin else collect(args.socket)
        )
    except Exception as error:
        panes = []
        errors.append("inventory_unavailable:" + type(error).__name__)
    memberships, failures = roster.roster_read()
    # An unreadable viewer document may hide a Lead or Today pin on any row: host-wide.
    errors.extend("roster_unavailable:" + failure for failure in failures)
    boards_unavailable, coord_unavailable = [], []
    try:
        issues, failures = read_boards()
        errors.extend(failures)
        boards_unavailable.extend(
            failure.split(":", 1)[1].rsplit(":", 1)[0] for failure in failures
        )
    except Exception as error:
        issues = {}
        errors.append("estate_unavailable:" + type(error).__name__)
    try:
        processes = process_evidence()
    except Exception as error:
        processes = None
        errors.append("processes_unavailable:" + type(error).__name__)
    # Query only boards actually linked to this inventory, once per board.
    texts = "\n".join(str(p.get(k, "")) for p in memberships for k in ("note", "title"))
    texts += "\n" + "\n".join(
        (decode_note(p.get("@holy_note_v1", "")) or "")
        + " "
        + (decode_note(p.get("@holy_title_v1", "")) or p.get("@holy_title", ""))
        for p in panes
    )
    _, harnesses, _ = lifecycle(panes)
    _, linked = linked_items(texts, harnesses, issues)
    roots = {i["board"] for i in linked}
    for candidates in issues.values():
        for item in candidates:
            if any(
                (
                    p.get("@holy_working_directory") or p.get("pane_current_path") or ""
                ).startswith(item["board"] + "/")
                or (p.get("@holy_working_directory") or p.get("pane_current_path"))
                == item["board"]
                for p in panes
            ):
                roots.add(item["board"])
    for board in sorted(roots):
        try:
            payload = json.loads(
                command(
                    ["agent-do", "coord", "peers", "--observe", "--json"], cwd=board
                )
            )
            if payload.get("success") is not True or not isinstance(
                payload.get("peers"), list
            ):
                raise ValueError("invalid_coord_peers")
            for candidates in issues.values():
                for item in candidates:
                    if item["board"] != board:
                        continue
                    matches = [
                        p
                        for p in payload["peers"]
                        if item.get("claim_token_hash")
                        and (p.get("manna") or {}).get("proof")
                        == item["claim_token_hash"]
                    ]
                    item["worker_coord_ids"] = [p["agent_id"] for p in matches]
                    item["worker_harness_ids"] = [
                        p["session"] for p in matches if p.get("session")
                    ]
        except Exception as error:
            errors.append(
                "coord_identity_unavailable:" + board + ":" + type(error).__name__
            )
            coord_unavailable.append(board)
    _, linked = linked_items(texts, harnesses, issues)
    drops = {}
    for board in sorted({i["board"] for i in linked}):
        try:
            drops[board] = read_drops(board)
        except Exception as error:
            errors.append("coord_unavailable:" + board + ":" + type(error).__name__)
            coord_unavailable.append(board)
    complete = not any(
        error.split(":", 1)[0] in GLOBAL_ERRORS + ("roster_unavailable",)
        for error in errors
    )
    rows = join_rows(
        panes,
        [v for v in memberships if v["tmux_socket"] == args.socket],
        issues,
        drops,
        processes,
        complete,
        boards_unavailable=sorted(set(boards_unavailable)),
        coord_unavailable=sorted(set(coord_unavailable)),
    )
    if args.reapable_only:
        rows = [r for r in rows if r["reap_verdict"] == POLICY["safe_verdict"]]
    if args.json:
        print(
            json.dumps(
                dict(
                    schema="holy-roster/1",
                    observed_at_ms=time.time_ns() // 1000000,
                    sessions=rows,
                    errors=errors,
                ),
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        print(
            "VERDICT                       RUNTIME      ROSTER                 VIEWERS          SESSION / MANNA"
        )
        for row in sorted(
            rows, key=lambda r: (r["reap_verdict"], r["runtime"], r["title"])
        ):
            viewers = (
                ",".join(sorted({v["viewer_host_label"] for v in row["viewers"]}))
                or "-"
            )
            title = re.sub(r"[\x00-\x1f\x7f-\x9f]", " ", row["title"])
            line = (
                f"{row['reap_verdict']:29} {row['runtime']:12} {row['roster_state']:22} {viewers:16} {title} / "
                + ",".join(i["id"] + ":" + i["status"] for i in row["manna_item"])
            )
            print(re.sub(r"[\x00-\x1f\x7f-\x9f]", " ", line))
        for error in errors:
            print("Evidence unavailable: " + error, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
