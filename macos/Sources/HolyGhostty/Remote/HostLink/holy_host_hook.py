"""Admission for Holy's existing lifecycle producer, on the execution host.

The pane variable is a destination, never ownership evidence. Only a native
runtime on that pane's terminal, beneath its pane process and outside another
runtime, may bind a conversation. Codex app-server callbacks additionally prove
the daemon executable/subcommand and resolve one foreground client. No command
arguments or payload text are retained or published; transcripts are never read.
The returned tmux condition guards later writes too.
"""
import glob
import fcntl
import stat
import hashlib
import base64
import json
import os
import re
import socket
import subprocess
import sys
import time

HOOK_RUNTIMES = {"claude": "claude", "codex": "codex", "gemini": "agy", "opencode": "opencode",
                 "shoggoth": "holy-shoggoth", "droid": "droid", "cursor": "cursor-agent", "amp": "amp"}
HOOK_OWNER = "@holy_hook_owner_v1"
HOOK_METADATA = "@holy_harness_metadata_v1"
HOOK_FACTS = ("pid", "start_time", "pane_pid", "pane_tty", "@holy_runtime",
              "@holy_agent_state_owner_v1", HOOK_OWNER, HOOK_METADATA,
              "@holy_harness_identity_v1", "@holy_model_label", "@holy_model_source",
              "@holy_claude_model_enabled", "session_name", "pane_current_path", "pane_current_command")
HOOK_CODEX_PANE_FACTS = ("pane_id", "pane_pid", "pane_tty", "pane_dead", "@holy_runtime",
                       "@holy_agent_state_owner_v1", "@holy_harness_identity_v1", "pane_current_path",
                       "pane_current_command", "session_name")


def hook_manna_pane(facts):
    return (re.fullmatch(r"manna-worker-mn-[0-9a-f]{6}(?:-[0-9a-f]+)?",
                         facts.get("session_name", "").strip(), re.IGNORECASE) is not None
            or re.search(r"/\.dev/worktrees/manna-mn-[0-9a-f]{6}(?:/.*)?$",
                         facts.get("pane_current_path", "")) is not None)


class HookRefused(Exception):
    pass


class HookAmbiguous(HookRefused):
    pass


def hook_log_ambiguity(error, conversation, environment):
    """One bounded execution-host diagnostic, never a guessed pane register.
    Repeated callbacks for the same ambiguity print once; only a hash persists.
    """
    socket_path = environment.get("TMUX", "").rsplit(",", 2)[0]
    key = "@holy_codex_route_refusal_v1"
    token = hashlib.sha256((conversation + ":" + str(error)).encode()).hexdigest()
    try:
        result = subprocess.run(["tmux", "-S", socket_path, "if-shell", "-F",
            "#{!=:#{" + key + "}," + token + "}",
            "set-option -s " + key + " " + token + " ; display-message -p HOLY_WARN",
            "display-message -p HOLY_QUIET"], capture_output=True, text=True, timeout=2, check=True)
        return result.stdout.strip() != "HOLY_QUIET"
    except (OSError, subprocess.SubprocessError):
        return True


def hook_identifier(value, maximum=128):
    return isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9._:/-]{1," + str(maximum) + "}", value) is not None


def hook_processes(command=None, pid=None, previous_owner=""):
    # Only ancestry and the prior producer participate in ownership admission.
    # Reading every process can stall on an unrelated process and exhaust the
    # same two-second budget before a model/status-line update reaches tmux.
    current = pid or os.getpid()
    fields = previous_owner.split("|")
    prior = int(fields[5]) if len(fields) == 8 and fields[5].isdigit() else None
    rows = {}
    visited = set()
    deadline = time.monotonic() + 2
    for _ in range(128):
        if current <= 1 or current in visited:
            break
        visited.add(current)
        if current in rows:
            current = rows[current]["parent"]
            continue
        targets = [current]
        if prior is not None and 1 < prior <= 2147483647 and prior not in rows:
            targets.append(prior)
        # On macOS a multi-PID request can exhaust this entire budget.
        # Query each PID separately, sharing the original total deadline.
        for target in dict.fromkeys(targets):
            argv = ["ps", "-p", str(target), "-o", "pid=,ppid=,tty=,lstart=,comm="]
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise subprocess.TimeoutExpired(["ps"], 2)
            if command:
                output = command(argv)
            else:
                result = subprocess.run(argv, capture_output=True, text=True, timeout=remaining)
                if result.returncode not in (0, 1):
                    result.check_returncode()
                output = result.stdout
            for line in output.splitlines():
                values = line.split(None, 8)
                if len(values) != 9 or not values[0].isdigit() or not values[1].isdigit():
                    continue
                process_id = int(values[0])
                if process_id != target:
                    continue
                rows[process_id] = {"pid": process_id, "parent": int(values[1]),
                                   "tty": values[2], "start": " ".join(values[3:8]),
                                   "command": values[8],
                                   "name": os.path.basename(values[8]).lstrip("-").removesuffix(".exe")}
        if current not in rows:
            break
        current = rows[current]["parent"]
        prior = None
    return rows


def hook_ancestry(rows, pid):
    chain, seen = [], set()
    while pid > 1 and pid not in seen and len(chain) < 128:
        seen.add(pid)
        row = rows.get(pid)
        if row is None:
            break
        chain.append(row)
        pid = row["parent"]
    return chain


def hook_start_token(row):
    return hashlib.sha256(row["start"].encode()).hexdigest()[:24]


def hook_codex_panes(tmux):
    # Paths with control characters are outside native metadata's grammar.
    # Refuse a census with broken boundaries instead of guessing its rows.
    result = subprocess.run(tmux + ["list-panes", "-a", "-F",
        "\t".join("#{" + field + "}" for field in HOOK_CODEX_PANE_FACTS)],
        capture_output=True, text=True, timeout=2, check=True)
    panes = []
    for line in result.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) != len(HOOK_CODEX_PANE_FACTS) or not re.fullmatch(r"%[0-9]+", fields[0]):
            raise HookRefused("Codex pane census is malformed")
        panes.append(dict(zip(HOOK_CODEX_PANE_FACTS, fields)))
    if len({pane["pane_id"] for pane in panes}) != len(panes):
        raise HookRefused("Codex pane census has duplicate panes")
    return panes


def hook_codex_clients(pane):
    """Only foreground native clients, never shells, background jobs or daemons."""
    tty = pane["pane_tty"]
    if not re.fullmatch(r"/dev/[A-Za-z0-9/]+", tty):
        raise HookRefused("Codex client terminal is unavailable")
    result = subprocess.run(["ps", "-t", tty[5:], "-o", "pid=,pgid=,tpgid=,comm="],
                            capture_output=True, text=True, timeout=2)
    if result.returncode not in (0, 1):
        result.check_returncode()
    clients = []
    for line in result.stdout.splitlines():
        fields = line.split(None, 3)
        if len(fields) != 4 or not all(value.isdigit() for value in fields[:3]):
            continue
        if fields[1] == fields[2] and int(fields[2]) > 0 and os.path.basename(fields[3]) == "codex":
            clients.append(int(fields[0]))
    return clients


def hook_codex_route(conversation, environment, tmux, pid, metadata, reason):
    """A daemon's inherited pane is never a hint. The selected client remains
    the owner, so restore and metadata consumers retain their existing contract.
    """
    rows = hook_processes(pid=pid)
    chain = hook_ancestry(rows, pid)
    provider = next((row for row in chain if row["name"] in HOOK_RUNTIMES.values()), None)
    if provider is None or provider["name"] != "codex":
        raise HookRefused("native runtime ancestry does not match the event source")
    # A daemon may retain its birth terminal, so tty presence cannot decide
    # whether it owns the pane. Inspect only this already-proven ancestor's
    # executable/subcommand in memory; never retain or report its arguments.
    command = subprocess.run(["ps", "-p", str(provider["pid"]), "-o", "command="],
                             capture_output=True, text=True, timeout=2, check=True)
    # ps does not shell-quote argv. Do not parse prompt arguments as shell
    # syntax (an ordinary inline prompt may contain unmatched quotes).
    arguments = command.stdout.split(None, 2)
    daemon = len(arguments) >= 2 and os.path.basename(arguments[0]) == "codex" and arguments[1] == "app-server"
    if not daemon and provider["tty"] not in ("??", "?", "-"):
        return environment, pid, None
    if not daemon:
        raise HookRefused("headless Codex is not an app-server producer")
    before = hook_codex_panes(tmux)
    eligible = [pane for pane in before if pane["pane_dead"] == "0" and pane["pane_current_command"] == "codex"
                and pane["@holy_runtime"] in ("", "shell", "codex")
                and (pane["@holy_agent_state_owner_v1"] == "holy" or pane["@holy_runtime"])]
    def same_conversation(pane):
        fields = pane["@holy_harness_identity_v1"].split("|")
        return len(fields) == 7 and fields[:2] == ["v1", "codex"] and fields[5] == conversation
    matches = [pane for pane in eligible if same_conversation(pane)]
    if len(matches) > 1:
        raise HookAmbiguous("Codex conversation matches multiple panes")
    if not matches:
        cwd = (metadata or {}).get("cwd")
        if not cwd:
            raise HookRefused("Codex daemon callback has no pane identity or working directory")
        matches = [pane for pane in eligible if pane["pane_current_path"] == cwd]
        if len(matches) > 1:
            # A foreign conversation is not evidence that this event belongs
            # to the remaining client. Cwd selection must itself be unique.
            raise HookAmbiguous("Codex daemon callback matches more than one foreground client")
    candidates = []
    for pane in matches:
        for client in hook_codex_clients(pane):
            candidate_environment = dict(environment, TMUX_PANE=pane["pane_id"])
            facts = hook_read_facts(tmux, pane["pane_id"])
            client_rows = hook_processes(pid=client, previous_owner=facts[HOOK_OWNER])
            try:
                hook_binding("codex", conversation, candidate_environment, facts, client_rows, client,
                             reason=reason, metadata=metadata, native=True)
            except HookRefused:
                continue
            candidates.append((candidate_environment, client, pane))
    if len(candidates) > 1:
        raise HookAmbiguous("Codex daemon callback matches more than one foreground client")
    if not candidates:
        raise HookRefused("Codex daemon callback does not resolve to one foreground client")
    if hook_codex_panes(tmux) != before:
        raise HookRefused("Codex pane routing changed during admission")
    if candidates[0][1] not in hook_codex_clients(candidates[0][2]):
        raise HookRefused("Codex client left the foreground during admission")
    return candidates[0]


def hook_opencode_client(pid):
    """`opencode --standalone` runs plugins in a private child server without a
    terminal; its parent is the client on the pane, and that client owns the
    conversation. The shared background service outlives its birth client and
    serves every pane, so it can speak for none of them.
    """
    server = next((row for row in hook_ancestry(hook_processes(pid=pid), pid)
                   if row["name"] in HOOK_RUNTIMES.values()), None)
    if server is None or server["name"] != HOOK_RUNTIMES["opencode"]:
        raise HookRefused("native runtime ancestry does not match the event source")
    # Compared in memory only; the arguments are never retained or reported.
    command = subprocess.run(["ps", "-ww", "-p", str(server["pid"]), "-o", "command="],
                             capture_output=True, text=True, timeout=2, check=True)
    if not command.stdout.rstrip().endswith(" serve --stdio --port 0"):
        raise HookRefused("OpenCode is not running with a private server")
    return server["parent"]


def hook_opencode_sockets(environment):
    """A service can outlive its birth server. Only existing host sockets count."""
    nominated = environment.get("TMUX", "").rsplit(",", 2)[0]
    paths = [nominated] if os.path.isabs(nominated) else []
    for directory in ("/private/tmp", "/tmp"):
        paths += sorted(glob.glob(f"{directory}/tmux-{os.getuid()}/*"))
    sockets = []
    explicit = os.path.realpath(nominated) if os.path.isabs(nominated) else None
    for path in paths:
        canonical = os.path.realpath(path)
        if canonical in sockets:
            continue
        basename = os.path.basename(path)
        if canonical != explicit and (basename.startswith(("holy-p1-test-", "verify-", "diff-"))
                                      or re.match(r"mn-[0-9a-f]{6}-", basename)):
            continue
        try:
            if not stat.S_ISSOCK(os.stat(path).st_mode):
                continue
            # A socket inode can survive its server. It is not a live census
            # member until a bounded connection proves a listener exists.
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
                probe.settimeout(0.1)
                probe.connect(canonical)
        except OSError:
            continue
        sockets.append(canonical)
        if len(sockets) > 16:
            raise HookRefused("OpenCode live socket census exceeds its bound")
    return sockets


def hook_opencode_clients(pane):
    """Foreground service clients only; private child servers own their reports."""
    tty = pane["pane_tty"]
    if not re.fullmatch(r"/dev/[A-Za-z0-9/]+", tty):
        raise HookRefused("OpenCode client terminal is unavailable")
    result = subprocess.run(["ps", "-t", tty[5:], "-o", "pid=,pgid=,tpgid=,comm="],
                            capture_output=True, text=True, timeout=2)
    if result.returncode not in (0, 1):
        result.check_returncode()
    clients = []
    for line in result.stdout.splitlines():
        fields = line.split(None, 3)
        if (len(fields) == 4 and all(value.isdigit() for value in fields[:3])
                and fields[1] == fields[2] and int(fields[2]) > 0 and os.path.basename(fields[3]) == "opencode"):
            clients.append(int(fields[0]))
    if not clients:
        return []
    children = subprocess.run(["ps", "-axww", "-o", "ppid=,command="],
                              capture_output=True, text=True, timeout=2, check=True)
    for line in children.stdout.splitlines():
        fields = line.split(None, 2)
        if (len(fields) == 3 and fields[0].isdigit() and os.path.basename(fields[1]) == "opencode"
                and fields[2] == "serve --stdio --port 0"):
            clients = [pid for pid in clients if pid != int(fields[0])]
    return clients


def hook_opencode_route(conversation, environment, pid, metadata, reason):
    server = next((row for row in hook_ancestry(hook_processes(pid=pid), pid)
                   if row["name"] in HOOK_RUNTIMES.values()), None)
    if server is None or server["name"] != "opencode":
        raise HookRefused("native runtime ancestry does not match the event source")
    command = subprocess.run(["ps", "-ww", "-p", str(server["pid"]), "-o", "command="],
                             capture_output=True, text=True, timeout=2, check=True)
    if command.stdout.rstrip().endswith(" serve --stdio --port 0"):
        pieces = environment.get("TMUX", "").rsplit(",", 2)
        if (len(pieces) != 3 or not os.path.isabs(pieces[0]) or not pieces[1].isdigit()
                or not re.fullmatch(r"%[0-9]+", environment.get("TMUX_PANE", ""))):
            raise HookRefused("an explicit execution-host socket and pane are required")
        return environment, ["tmux", "-S", pieces[0]], server["parent"], None
    tokens = command.stdout.split()
    if len(tokens) != 3 or os.path.basename(tokens[0]) != "opencode" or tokens[1:] != ["serve", "--service"]:
        raise HookRefused("OpenCode is not running with a private or shared service")
    sockets = hook_opencode_sockets(environment)
    census, eligible = {}, []
    for socket_path in sockets:
        tmux = ["tmux", "-S", socket_path]
        try:
            census[socket_path] = hook_codex_panes(tmux)
        except subprocess.CalledProcessError:
            # A listener can exit between discovery and list-panes. Only an
            # unreachable socket may disappear; live server failures propagate.
            if socket_path not in hook_opencode_sockets(environment):
                continue
            raise
        for pane in census[socket_path]:
            if (pane["pane_dead"] != "0" or pane["pane_current_command"] not in ("opencode", "sh", "bash", "zsh")
                    or pane["@holy_runtime"] not in ("", "shell", "opencode")
                    or not (pane["@holy_agent_state_owner_v1"] == "holy" or pane["@holy_runtime"] or hook_manna_pane(pane))):
                continue
            clients = hook_opencode_clients(pane)
            if clients:
                eligible.append((socket_path, pane, clients))
    def same_conversation(pane):
        fields = pane["@holy_harness_identity_v1"].split("|")
        return len(fields) == 7 and fields[:2] == ["v1", "opencode"] and fields[5] == conversation
    matches = [entry for entry in eligible if same_conversation(entry[1])]
    if len(matches) > 1:
        raise HookAmbiguous("OpenCode conversation matches multiple panes")
    if not matches:
        cwd = (metadata or {}).get("cwd")
        if not cwd:
            raise HookRefused("OpenCode shared-service callback has no pane identity or working directory")
        matches = [entry for entry in eligible if os.path.realpath(entry[1]["pane_current_path"]) == os.path.realpath(cwd)]
        if len(matches) > 1:
            raise HookAmbiguous("OpenCode shared-service callback matches more than one foreground client")
    candidates = []
    for socket_path, pane, clients in matches:
        tmux = ["tmux", "-S", socket_path]
        facts = hook_read_facts(tmux, pane["pane_id"])
        # Check foreign identity only after cwd uniqueness. An explicitly ended
        # owner may hand over; a different live root is never a cwd hint.
        fields = pane["@holy_harness_identity_v1"].split("|")
        if (len(fields) == 7 and fields[:2] == ["v1", "opencode"]
                and fields[5].startswith("ses_") and fields[5] != conversation):
            ended = hook_decode_metadata(facts[HOOK_METADATA])
            if not (facts[HOOK_OWNER] and ended.get("owner") == facts[HOOK_OWNER] and ended.get("ended") is True):
                raise HookRefused("OpenCode foreground client already binds a different conversation")
        candidate_env = dict(environment, TMUX=f"{socket_path},{facts['pid']},0", TMUX_PANE=pane["pane_id"])
        for client in clients:
            client_rows = hook_processes(pid=client, previous_owner=facts[HOOK_OWNER])
            try:
                hook_binding("opencode", conversation, candidate_env, facts, client_rows, client,
                             reason=reason, metadata=metadata, native=True)
            except HookRefused:
                continue
            candidates.append((candidate_env, tmux, client, pane))
    if len(candidates) > 1:
        raise HookAmbiguous("OpenCode shared-service callback matches more than one foreground client")
    if not candidates:
        raise HookRefused("OpenCode shared-service callback does not resolve to one foreground client")
    if list(census) != hook_opencode_sockets(environment) or any(
            hook_codex_panes(["tmux", "-S", path]) != before for path, before in census.items()):
        raise HookRefused("OpenCode pane routing changed during admission")
    if candidates[0][2] not in hook_opencode_clients(candidates[0][3]):
        raise HookRefused("OpenCode client left the foreground during admission")
    return candidates[0]


def hook_shoggoth_process(name):
    return name in ("holy-shoggoth", "Python", "python", "python3") or re.fullmatch(r"python3\.[0-9]+", name) is not None


def hook_binding(source, conversation, environment, facts, rows, pid, reason="", metadata=None, native=False):
    """Pure admission shared by the real producer and recorded-process fixtures."""
    if metadata is not None and (metadata.get("hook_event_name") == "SubagentStop"
            or any(metadata.get(key) for key in ("agent_id", "parent_session_id", "subagent"))):
        raise HookRefused("subagent metadata cannot bind the root pane")
    if not hook_identifier(conversation):
        raise HookRefused("native conversation identity is missing or malformed")
    target = environment.get("TMUX_PANE", "")
    pieces = environment.get("TMUX", "").rsplit(",", 2)
    if not re.fullmatch(r"%[0-9]+", target) or len(pieces) != 3 or not os.path.isabs(pieces[0]):
        raise HookRefused("an explicit execution-host socket and pane are required")
    if not pieces[1].isdigit() or facts.get("pid") != pieces[1]:
        raise HookRefused("tmux server incarnation changed")
    if not all(str(facts.get(key, "")).isdigit() for key in ("pid", "start_time", "pane_pid")):
        raise HookRefused("tmux process incarnation is unavailable")
    tty = facts.get("pane_tty", "")
    if not re.fullmatch(r"/dev/[A-Za-z0-9/]+", tty):
        raise HookRefused("pane terminal is unavailable")
    runtime = HOOK_RUNTIMES[source]
    claimed_runtime = facts.get("@holy_runtime", "")
    allowed_runtime = {source, runtime, "antigravity"} if source == "gemini" else {source}
    if claimed_runtime and claimed_runtime not in allowed_runtime | {"shell"}:
        raise HookRefused("native event belongs to a different pane runtime")
    if facts.get("@holy_agent_state_owner_v1") != "holy" and not claimed_runtime and not hook_manna_pane(facts):
        raise HookRefused("pane is not managed by Holy")
    chain = hook_ancestry(rows, pid)
    # The admission interpreter is not the producer. Restore starts at the
    # already-recorded native PID, while hook admission starts at this helper.
    def matches(row):
        return row["name"] in (*HOOK_RUNTIMES.values(), "agent") or (source == "shoggoth" and hook_shoggoth_process(row["name"]))
    position = next((i for i, row in enumerate(chain) if (native or source != "shoggoth" or i > 0) and matches(row)), None)
    if position is None or not (hook_shoggoth_process(chain[position]["name"]) if source == "shoggoth"
                               else chain[position]["name"] == runtime or (source == "cursor"
                                   and chain[position]["name"] == "agent"
                                   and "/.local/share/cursor-agent/" in chain[position].get("command", ""))):
        raise HookRefused("native runtime ancestry does not match the event source")
    provider = chain[position]
    if "/dev/" + provider["tty"] != tty:
        raise HookRefused("native runtime is not on the nominated pane terminal")
    above = chain[position:]
    pane_position = next((i for i, row in enumerate(above) if str(row["pid"]) == facts["pane_pid"]), None)
    if pane_position is None:
        raise HookRefused("pane process is not an ancestor of the native runtime")
    if any(matches(row) for row in above[1:pane_position + 1]):
        raise HookRefused("nested runtime cannot publish its parent's pane state")
    incarnation = [source, facts["pid"], facts["start_time"], facts["pane_pid"],
                   str(provider["pid"]), hook_start_token(provider)]
    owner = "|".join(["v1", *incarnation, conversation])
    previous = facts.get(HOOK_OWNER, "")
    if previous and previous != owner:
        fields = previous.split("|")
        if len(fields) != 8 or fields[0] != "v1" or not all(hook_identifier(v) for v in fields[1:]):
            raise HookRefused("producer binding is malformed")
        # Only authoritative root events can rebind the exact live process.
        # Tool callbacks and nested runtimes never rename the root owner.
        old = rows.get(int(fields[5])) if fields[5].isdigit() else None
        if old is not None and hook_start_token(old) == fields[6]:
            root_event = reason in ("session-start", "user-prompt", "stop", "turn-complete", "turn-finished") and (
                metadata is None or metadata.get("hook_event_name") in ("SessionStart", "UserPromptSubmit", "Stop"))
            if source == "shoggoth" and reason == "turn-complete" and metadata is None:
                ended = hook_decode_metadata(facts.get(HOOK_METADATA, ""))
                root_event = ended.get("owner") == previous and ended.get("ended") is True
            if not (fields[1:7] == incarnation and root_event):
                raise HookRefused("a different conversation already owns this live incarnation")
    return owner


def hook_equal(field, value):
    if not re.fullmatch(r"[A-Za-z0-9 ._:/|%+=-]*", value):
        raise HookRefused("unsafe comparison metadata")
    return "#{==:#{" + field + "}," + value + "}"


def hook_all(conditions):
    result = conditions[0]
    for condition in conditions[1:]:
        result = "#{&&:" + result + "," + condition + "}"
    return result


def hook_quote(value):
    return "'" + value.replace("'", "'\"'\"'") + "'"


def hook_model(value):
    return isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9 ._+/@:()~\[\]=,-]{1,128}", value) is not None


def hook_decode_metadata(wire):
    if not wire:
        return {}
    if len(wire) > 12288:
        raise HookRefused("current metadata exceeds its bound")
    try:
        decoded = json.loads(base64.b64decode(wire, validate=True))
        if not isinstance(decoded, dict):
            raise ValueError()
        return decoded
    except (ValueError, TypeError):
        raise HookRefused("current metadata register is malformed")


def hook_native_metadata(payload, source=None):
    """A deliberately small allowlist. Text, tool arguments and paths to
    transcripts never leave the input parser, and no transcript is opened.
    """
    if not isinstance(payload, dict):
        raise HookRefused("native conversation identity is missing or malformed")
    conversation = payload.get("session_id")
    if source == "cursor":
        conversation = payload.get("conversation_id") or conversation or os.environ.get("CURSOR_SESSION_ID")
    if not hook_identifier(conversation):
        raise HookRefused("native conversation identity is missing or malformed")
    if payload.get("hook_event_name") == "SubagentStop" or any(payload.get(key) for key in ("agent_id", "parent_session_id", "subagent")):
        raise HookRefused("subagent metadata cannot bind the root pane")
    metadata = {"conversation": conversation}
    for field in ("hook_event_name", "turn_id", "tool_use_id", "status"):
        if field in payload:
            if not hook_identifier(payload[field], 128):
                raise HookRefused("native event metadata is malformed")
            metadata[field] = payload[field]
    if source == "cursor" and "hook_event_name" in metadata:
        metadata["hook_event_name"] = {"sessionStart": "SessionStart", "beforeSubmitPrompt": "UserPromptSubmit"}.get(
            metadata["hook_event_name"], metadata["hook_event_name"])
    workspace = payload.get("workspace")
    cwd = payload.get("cwd", workspace.get("current_dir") if isinstance(workspace, dict) else None)
    if cwd is not None:
        if not isinstance(cwd, str) or not cwd.startswith("/") or len(cwd.encode()) > 4096 or any(ord(c) < 32 for c in cwd):
            raise HookRefused("native working directory is malformed")
        metadata["cwd"] = cwd
    # Tool callbacks carry the model used by that tool's turn. A slow old
    # tool is not authority to replace a newer CLI selection. Session/prompt
    # metadata and Claude's status-line callback are the selection evidence.
    if "model" in payload and payload.get("hook_event_name") in (None, "SessionStart", "UserPromptSubmit", "sessionStart", "beforeSubmitPrompt"):
        value = payload["model"]
        if isinstance(value, dict):
            value = value.get("id") or value.get("display_name")
        if not hook_model(value):
            raise HookRefused("native current model is malformed")
        metadata["model"] = value
        effort = payload.get("effort")
        if isinstance(effort, dict) and isinstance(effort.get("level"), str) and hook_identifier(effort["level"], 24):
            metadata["effort"] = effort["level"]
    if "is_interrupt" in payload:
        if not isinstance(payload["is_interrupt"], bool):
            raise HookRefused("native interruption metadata is malformed")
        metadata["is_interrupt"] = payload["is_interrupt"]
    if source == "gemini" and payload.get("hook_event_name") == "PostToolUse":
        watcher = payload.get("watcher")
        if isinstance(watcher, dict):
            delay = watcher.get("delaySeconds")
            if watcher.get("stop") is True:
                metadata["watcher"] = {"stop": True}
            elif type(delay) in (int, float) and 0 < delay <= 86400:
                metadata["watcher"] = {"delaySeconds": delay}
    return metadata


def hook_metadata_wire(owner, source, observed_ms, metadata, previous=""):
    value = {"version": 1, "owner": owner, "source": source, "observed_ms": observed_ms, **metadata}
    old = None
    if previous:
        try:
            decoded = hook_decode_metadata(previous)
            if decoded.get("owner") == owner:
                old = decoded
                if type(old.get("observed_ms")) is not int:
                    raise HookRefused("current metadata timestamp is malformed")
                if old.get("ended") is True:
                    raise HookRefused("this native incarnation already ended")
                if metadata.get("hook_event_name") == "SessionStart":
                    return None
                if old["observed_ms"] >= observed_ms:
                    value = dict(old)
        except (ValueError, KeyError, TypeError, AttributeError):
            raise HookRefused("current metadata register is malformed")
    # Independent fields have independent evidence clocks. A newer tool
    # report with no model cannot make a delayed model change disappear.
    for field, related in (("model", ("effort",)), ("cwd", ())):
        clock = field + "_observed_ms"
        previous_clock = old.get(clock, old["observed_ms"]) if old and field in old else 0
        if type(previous_clock) is not int:
            raise HookRefused("current field timestamp is malformed")
        if field in metadata and observed_ms > previous_clock:
            value[field] = metadata[field]
            value[clock] = observed_ms
            for key in related:
                value.pop(key, None)
                if key in metadata:
                    value[key] = metadata[key]
        elif old and field in old:
            for key in (field, clock, *related):
                value.pop(key, None)
                if key in old:
                    value[key] = old[key]
    if metadata.get("hook_event_name") == "SessionEnd":
        value["ended"] = True
        for key in ("model", "model_observed_ms", "effort"):
            value.pop(key, None)
    if old == value:
        return None
    encoded = base64.b64encode(json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()).decode()
    if len(encoded) > 12288:
        raise HookRefused("native metadata exceeds its bound")
    return encoded


def hook_read_facts(tmux, pane):
    # Separate display commands retain field boundaries even when an option
    # contains pipes. Embedded newlines fail the exact field count closed.
    query = []
    for field in HOOK_FACTS:
        if query:
            query.append(";")
        query += ["display-message", "-p", "-t", pane, "#{" + field + "}"]
    result = subprocess.run(tmux + query, capture_output=True, text=True, timeout=2, check=True)
    values = result.stdout.splitlines()
    if len(values) != len(HOOK_FACTS):
        raise HookRefused("pane incarnation could not be read")
    return dict(zip(HOOK_FACTS, values))


def hook_admit(source, conversation, environment, pid=None, metadata=None, observed_ms=None, reason="", lifecycle=""):
    observed_ms = observed_ms or time.time_ns() // 1000000
    pid = pid or os.getpid()
    routing = None
    if source == "opencode":
        environment, tmux, pid, routing = hook_opencode_route(conversation, environment, pid, metadata, reason)
    else:
        pieces = environment.get("TMUX", "").rsplit(",", 2)
        if len(pieces) != 3 or not os.path.isabs(pieces[0]):
            raise HookRefused("an explicit execution-host socket and pane are required")
        tmux = ["tmux", "-S", pieces[0]]
        if source == "codex":
            environment, pid, routing = hook_codex_route(conversation, environment, tmux, pid, metadata, reason)
    pane = environment.get("TMUX_PANE", "")
    if not re.fullmatch(r"%[0-9]+", pane):
        raise HookRefused("an explicit execution-host socket and pane are required")
    facts = hook_read_facts(tmux, pane)
    if routing and any(facts[field] != routing[field] for field in HOOK_CODEX_PANE_FACTS if field in facts):
        raise HookRefused("native client changed before admission")
    owner = hook_binding(source, conversation, environment, facts, hook_processes(pid=pid, previous_owner=facts[HOOK_OWNER]), pid or os.getpid(),
                         reason=reason, metadata=metadata, native=routing is not None)
    rebound = facts[HOOK_OWNER] != owner
    previous = facts[HOOK_METADATA]
    conditions = [hook_equal(field, facts[field]) for field in ("pid", "start_time", "pane_pid", "pane_tty")]
    if routing:
        # Identity and client selection remain guarded through the lifecycle
        # writes, not merely through initial metadata publication.
        expected_command = facts["pane_current_command"] if source == "opencode" else source
        conditions += [hook_equal("pane_dead", "0"), hook_equal("pane_current_command", expected_command)]
    admission_conditions = conditions + [hook_equal(HOOK_OWNER, facts[HOOK_OWNER]),
                                         hook_equal(HOOK_METADATA, previous)]
    previous_identity = None
    if facts[HOOK_OWNER]:
        parts = facts[HOOK_OWNER].split("|")
        previous_identity = (parts[1], parts[7])
    else:
        legacy = facts["@holy_harness_identity_v1"]
        admission_conditions.append(hook_equal("@holy_harness_identity_v1", legacy))
        if legacy:
            fields = legacy.split("|")
            if len(fields) != 7 or len(legacy) > 512 or fields[0] != "v1":
                raise HookRefused("legacy identity is malformed")
            previous_identity = (fields[1], fields[5])
            if previous_identity != (source, conversation) and reason not in ("session-start", "user-prompt", "stop", "turn-complete", "turn-finished"):
                raise HookRefused("legacy conversation cannot be replaced by a late event")
    preserve_model = facts["@holy_model_source"] == source and previous_identity in (None, (source, conversation))
    model_conditions = []
    if metadata is None:
        # The existing Antigravity adapter writes model before prompt state,
        # but after startup state. Import only its validated current-pane label;
        # the snapshot consumer also handles that latter, state-first ordering.
        metadata = {"conversation": conversation}
        if source == "gemini" and preserve_model and hook_model(facts["@holy_model_label"]):
            metadata["model"] = facts["@holy_model_label"]
            model_conditions = [hook_equal(field, facts[field]) for field in ("@holy_model_label", "@holy_model_source")]
        if reason == "session-ended" or (source == "shoggoth" and lifecycle == "ended" and reason == "exit"):
            metadata["hook_event_name"] = "SessionEnd"
    else:
        metadata = dict(metadata)
    if rebound and source == "claude":
        # Binding must still carry identity/lifecycle when model reporting is
        # disabled. Compare the switch in the same admission transaction.
        admission_conditions.append(hook_equal("@holy_claude_model_enabled", facts["@holy_claude_model_enabled"]))
        if facts["@holy_claude_model_enabled"] == "off":
            for field in ("model", "effort"):
                metadata.pop(field, None)
    wire = hook_metadata_wire(owner, source, observed_ms, metadata, previous)
    condition = hook_all(conditions + [hook_equal(HOOK_OWNER, owner)])
    commands = []
    if facts["@holy_agent_state_owner_v1"] != "holy" and not facts["@holy_runtime"]:
        # Stamp only after native ancestry admission, in the same guarded write.
        admission_conditions += [hook_equal(field, facts[field]) for field in
                                 ("session_name", "pane_current_path", "@holy_agent_state_owner_v1", "@holy_runtime")]
        runtime = "antigravity" if source == "gemini" else source
        commands += ["set-option -p -t " + hook_quote(pane) + " @holy_agent_state_owner_v1 holy",
                     "set-option -p -t " + hook_quote(pane) + " @holy_runtime " + hook_quote(runtime)]
    if rebound:
        identity = f"v1|{source}|idle|{observed_ms}|{observed_ms}-identity|{conversation}|identity"
        commands += ["set-option -p -t " + hook_quote(pane) + " " + HOOK_OWNER + " " + hook_quote(owner),
                     "set-option -p -t " + hook_quote(pane) + " @holy_harness_identity_v1 " + hook_quote(identity)]
        if not preserve_model:
            commands += ["set-option -pu -t " + hook_quote(pane) + " @holy_model_label",
                         "set-option -pu -t " + hook_quote(pane) + " @holy_model_source"]
    if wire is not None:
        commands.append("set-option -p -t " + hook_quote(pane) + " " + HOOK_METADATA + " " + hook_quote(wire))
        # Owner and metadata change in one guarded command queue. No observer
        # or competing old hook can see a new owner with the ended old wire.
        published = json.loads(base64.b64decode(wire))
        if "model" in published:
            label = published["model"]
            if published.get("effort"):
                label += " · " + published["effort"]
            commands += ["set-option -p -t " + hook_quote(pane) + " @holy_model_label " + hook_quote(label),
                         "set-option -p -t " + hook_quote(pane) + " @holy_model_source " + hook_quote(source)]
        if published.get("ended") is True:
            commands += ["set-option -pu -t " + hook_quote(pane) + " @holy_model_label",
                         "set-option -pu -t " + hook_quote(pane) + " @holy_model_source"]
        # Schedule metadata is applied only inside this same native-owner CAS.
        # Foreign or nested callbacks cannot arm or clear another pane's eye.
        watcher = metadata.get("watcher") if source == "gemini" else None
        if isinstance(watcher, dict):
            if watcher.get("stop") is True:
                commands.append("set-option -pu -t " + hook_quote(pane) + " @holy_watcher_v1")
            elif type(watcher.get("delaySeconds")) in (int, float) and 0 < watcher["delaySeconds"] <= 86400:
                fire = observed_ms + int(watcher["delaySeconds"] * 1000)
                commands.append("set-option -p -t " + hook_quote(pane) + " @holy_watcher_v1 " +
                                hook_quote("v1|gemini|watching|%d|loop-wakeup" % fire))
        guard = hook_all(admission_conditions + model_conditions) if rebound else hook_all(
            [condition, hook_equal(HOOK_METADATA, previous)] + model_conditions)
        if source == "claude" and "model" in published:
            guard = hook_all([guard, "#{!=:#{@holy_claude_model_enabled},off}"])
        marker = "HOLY_BOUND" if rebound else "HOLY_METADATA"
        refused = "HOLY_REFUSED" if rebound else "HOLY_METADATA_SUPERSEDED"
        commands.append("display-message -p " + marker)
        result = subprocess.run(tmux + ["if-shell", "-F", "-t", pane, guard, " ; ".join(commands),
                                       "display-message -p " + refused],
                                capture_output=True, text=True, timeout=2, check=True)
        if rebound and result.stdout.strip() != marker:
            raise HookRefused("producer ownership changed before admission")
        if result.stdout.strip() not in (marker, refused):
            raise HookRefused("metadata publication was not confirmed")
    return condition, rebound, pane, environment["TMUX"]


def hook_observer_diagnostic(reason):
    """Best-effort bounded diagnostics contain only the fixed refusal reason."""
    home = os.path.expanduser("~")
    mac = os.path.join(home, "Library", "Application Support", "Holy Ghostty")
    directory = mac if sys.platform == "darwin" and os.path.isdir(mac) else os.path.join(home, ".local", "share", "holy-ghostty")
    try:
        os.makedirs(directory, mode=0o700, exist_ok=True)
        path = os.path.join(directory, "hook-diagnostics.log")
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "ab") as log:
            fcntl.flock(log, fcntl.LOCK_EX | fcntl.LOCK_NB)
            entry = (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()) + " REFUSED|" + reason + "\n").encode()
            if os.fstat(log.fileno()).st_size + len(entry) > 65536:
                os.ftruncate(log.fileno(), 0)
            log.write(entry)
    except (OSError, ValueError):
        pass


def hook_main():
    argv = sys.argv[1:]
    observer = bool(argv and argv[-1] == "--observer")
    if observer:
        argv = argv[:-1]
    identity = ""
    try:
        observed_ms = time.time_ns() // 1000000
        identity, metadata = argv[1], None
        if identity == "--native":
            raw = sys.stdin.buffer.read(1024 * 1024 + 1)
            if len(raw) > 1024 * 1024:
                raise HookRefused("native hook payload exceeds its bound")
            metadata = hook_native_metadata(json.loads(raw), argv[0])
            identity = metadata["conversation"]
        condition, rebound, pane, resolved_tmux = hook_admit(argv[0], identity, os.environ,
                                       metadata=metadata, observed_ms=observed_ms,
                                       reason=argv[2] if len(argv) > 2 else "metadata",
                                       lifecycle=argv[3] if len(argv) > 3 else "")
        print(condition)
        print("1" if rebound else "0")
        print(identity)
        print(observed_ms)
        print(pane)
        print(resolved_tmux)
    except (HookRefused, OSError, subprocess.SubprocessError, KeyError, ValueError, IndexError) as error:
        # Never echo input values, process details, model payloads or stdin.
        reason = str(error) if isinstance(error, HookRefused) else "ownership evidence unavailable"
        reason = " ".join(reason.split())[:512]
        if observer:
            print("REFUSED|" + reason)
            hook_observer_diagnostic(reason)
            return 0
        if not isinstance(error, HookAmbiguous) or hook_log_ambiguity(error, identity, os.environ):
            print("Holy agent state: " + reason + "; no pane state was published.", file=sys.stderr)
        return 1
    return 0
