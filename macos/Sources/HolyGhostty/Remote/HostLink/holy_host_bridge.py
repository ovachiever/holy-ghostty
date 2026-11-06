import json
import os
import stat
import sys
import tempfile
import base64
import fcntl
import hashlib
import time
import uuid

MAX_INPUT = 1024 * 1024 + 4096  # Existing manifest bound plus the fixed Host Link envelope.
MAX_CONFIG = 4 * 1024 * 1024
MAX_OWNED = 1024 * 1024
PROTOCOL = 1
active_record = None
transaction_path = None
transaction_lock = None

class Blocked(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message

def emit(ok, state, message=None, manual_trust=None):
    value = {
        "protocolVersion": PROTOCOL,
        "ok": bool(ok),
        "state": state,
        "manualTrust": sorted(set(manual_trust or [])),
        "outcome": "applied" if ok else ("unknown" if active_record and active_record.get("state") == "prepared" else "not_applied"),
    }
    if message:
        value["message"] = message
    sys.stdout.write(json.dumps(value, separators=(",", ":"), sort_keys=True) + "\n")

def fail(code, message):
    raise Blocked(code, message)

def strict_loads(raw, label):
    try:
        return json.loads(raw.decode("utf-8"), parse_constant=lambda _: fail("invalid-json", label + " is not valid JSON"))
    except Blocked:
        raise
    except Exception:
        fail("invalid-json", label + " is not a valid JSON object")

def validate_relative(value):
    if not isinstance(value, str) or not value or len(value.encode("utf-8")) > 512:
        fail("invalid-manifest", "The adapter manifest contains an invalid relative path")
    if value.startswith("/") or "\x00" in value or "\n" in value:
        fail("invalid-manifest", "The adapter manifest contains an invalid relative path")
    normalized = os.path.normpath(value)
    if normalized in (".", "..") or normalized.startswith("../"):
        fail("invalid-manifest", "The adapter manifest path escapes the remote home")
    return normalized

def within_home(path, home):
    try:
        return os.path.commonpath([home, path]) == home
    except ValueError:
        return False

def resolve_target(home, relative):
    logical = os.path.join(home, validate_relative(relative))
    resolved = os.path.realpath(logical)
    if not within_home(resolved, home):
        fail("unsafe-symlink", "A target resolves outside the remote home directory")
    if os.path.lexists(logical) and not os.path.islink(logical):
        info = os.lstat(logical)
        if not stat.S_ISREG(info.st_mode):
            fail("special-file", "A target is not a regular file")
    if os.path.exists(resolved):
        info = os.stat(resolved)
        if not stat.S_ISREG(info.st_mode):
            fail("special-file", "A target is not a regular file")
    return logical, resolved

def read_snapshot(target, maximum, label):
    if not os.path.exists(target):
        return {"exists": False, "data": None, "mode": None}
    info = os.stat(target)
    if not stat.S_ISREG(info.st_mode):
        fail("special-file", label + " is not a regular file")
    if info.st_size > maximum:
        fail("file-too-large", label + " is too large to update safely")
    with open(target, "rb") as handle:
        data = handle.read(maximum + 1)
    if len(data) > maximum:
        fail("file-too-large", label + " is too large to update safely")
    return {"exists": True, "data": data, "mode": stat.S_IMODE(info.st_mode)}

def parse_object(snapshot, label):
    if not snapshot["exists"] or not snapshot["data"]:
        return {}
    value = strict_loads(snapshot["data"], label)
    if not isinstance(value, dict):
        fail("invalid-json", label + " is not a valid JSON object")
    return value

def metadata(value, maximum):
    if not isinstance(value, str) or not value or len(value.encode("utf-8")) > maximum:
        return False
    allowed = set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/-")
    return all(character in allowed for character in value)

def shell_quote(value):
    return "'" + value.replace("'", "'\"'\"'") + "'"

def owned_hook(command, helper_path, source, lifecycle_values):
    if not isinstance(command, str):
        return False
    prefix = shell_quote(helper_path) + " " + source + " "
    if not command.startswith(prefix):
        return False
    remainder = command[len(prefix):]
    # Byte-exact mirror of HolyAgentStateBridge.hookSessionIDCaptureArgument.
    # The current generation appends it to stdin-backed commands; a bare
    # remainder is the prior shape, still owned so upgrades replace it.
    capture = " \"$(/usr/bin/python3 -c 'import json,sys;print(json.load(sys.stdin).get(\"session_id\") or \"\")' 2>/dev/null)\""
    if remainder.endswith(capture):
        remainder = remainder[:-len(capture)]
    fields = remainder.split(" ")
    return len(fields) == 2 and fields[0] in lifecycle_values and metadata(fields[1], 64)

def owned_watcher_hook(command):
    # Mirror of HolyAgentStateBridge.isOwnedWatcherHookCommand: the
    # inline watcher producer (mn-f4d77b) keys ownership on its embedded
    # marker. Without this, remote merges stack a second watcher handler
    # per pass and removal leaves the old one behind.
    return (
        isinstance(command, str)
        and command.startswith("/usr/bin/python3 -c ")
        and "holy-watcher-v1" in command
    )

def checked_hook_root(value, label):
    if not isinstance(value, dict):
        fail("invalid-hooks", label + " is not a JSON object")
    hooks = value.get("hooks")
    if hooks is not None and not isinstance(hooks, dict):
        fail("invalid-hooks", label + " has a malformed hooks object")
    for event, groups in (hooks or {}).items():
        if not isinstance(event, str) or not isinstance(groups, list):
            fail("invalid-hooks", label + " has malformed hook groups")
        for group in groups:
            if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
                fail("invalid-hooks", label + " has malformed hook handlers")
            if not all(isinstance(handler, dict) for handler in group["hooks"]):
                fail("invalid-hooks", label + " has malformed hook handlers")
    return value

def merge_hook_document(existing, desired, helper_path, source, lifecycle_values, remove):
    result = dict(checked_hook_root(existing, "Remote harness configuration"))
    desired = checked_hook_root(desired, "Holy adapter manifest")
    hooks = dict(result.get("hooks") or {})
    desired_hooks = desired.get("hooks") or {}
    events = sorted(set(hooks.keys()) | set(desired_hooks.keys()))
    for event in events:
        retained = []
        insertion = None
        for group in hooks.get(event, []):
            handlers = group["hooks"]
            keep = [handler for handler in handlers if not owned_hook(handler.get("command"), helper_path, source, lifecycle_values) and not owned_watcher_hook(handler.get("command"))]
            if len(keep) != len(handlers) and insertion is None:
                insertion = len(retained)
            if keep:
                copy = dict(group)
                copy["hooks"] = keep
                retained.append(copy)
        wanted = [] if remove else desired_hooks.get(event, [])
        index = min(insertion if insertion is not None else len(retained), len(retained))
        retained[index:index] = wanted
        if retained:
            hooks[event] = retained
        else:
            hooks.pop(event, None)
    if hooks:
        result["hooks"] = hooks
    else:
        result.pop("hooks", None)
    return result

def guarded_assignment_prefix(line, key):
    for candidate in (key, '"' + key + '"', "'" + key + "'"):
        if not line.startswith(candidate):
            continue
        remainder = line[len(candidate):]
        if not remainder or remainder[0] not in "= \t":
            if remainder.startswith("."):
                return True
            continue
        if remainder.lstrip(" \t").startswith("="):
            return True
    return False

def guarded_table_header(line, key):
    body = line[2:] if line.startswith("[[") else line[1:]
    body = body.lstrip(" \t")
    for candidate in (key, '"' + key + '"', "'" + key + "'"):
        if not body.startswith(candidate):
            continue
        remainder = body[len(candidate):]
        if remainder.startswith((".", "]", " ", "\t")):
            return True
    return False

def guarded_assignment_single_line(line):
    if "=" not in line:
        return False
    rhs = line.split("=", 1)[1].strip()
    if not rhs.startswith("["):
        return True
    quote = None
    escaped = False
    depth = 0
    for character in rhs:
        if quote is not None:
            if quote == '"' and character == "\\" and not escaped:
                escaped = True
            elif character == quote and not escaped:
                quote = None
            else:
                escaped = False
            continue
        if character == "#":
            break
        if character in ("'", '"'):
            quote = character
        elif character == "[":
            depth += 1
        elif character == "]":
            depth -= 1
    return quote is None and depth == 0

def scan_toml_line(line, multiline, square_depth, brace_depth):
    index = 0
    quote = None
    escaped = False
    while index < len(line):
        if multiline is not None:
            if line.startswith(multiline * 3, index):
                multiline = None
                index += 3
            else:
                index += 1
            continue
        if quote is not None:
            character = line[index]
            if quote == '"' and character == "\\" and not escaped:
                escaped = True
            elif character == quote and not escaped:
                quote = None
            else:
                escaped = False
            index += 1
            continue
        character = line[index]
        if character == "#":
            break
        if character in ("'", '"') and line.startswith(character * 3, index):
            multiline = character
            index += 3
        elif character in ("'", '"'):
            quote = character
            index += 1
        else:
            if character == "[":
                square_depth += 1
            elif character == "]":
                square_depth = max(0, square_depth - 1)
            elif character == "{":
                brace_depth += 1
            elif character == "}":
                brace_depth = max(0, brace_depth - 1)
            index += 1
    return multiline, square_depth, brace_depth

def guarded_top_level_state(contents, key):
    multiline = None
    square_depth = 0
    brace_depth = 0
    entered_table = False
    result = "absent"
    for line in contents.split("\n"):
        starts_top = multiline is None and square_depth == 0 and brace_depth == 0
        if starts_top and not entered_table:
            stripped = line.strip(" \t")
            if stripped and not stripped.startswith("#"):
                if stripped.startswith("["):
                    if guarded_table_header(stripped, key):
                        return "single"
                    entered_table = True
                elif guarded_assignment_prefix(stripped, key):
                    if result != "absent":
                        return "multiline"
                    result = "single" if guarded_assignment_single_line(stripped) else "multiline"
        multiline, square_depth, brace_depth = scan_toml_line(
            line, multiline, square_depth, brace_depth
        )
    return result

def owned_guarded_remainder(existing, block):
    if existing in (block, block + "\n"):
        return ""
    if existing.startswith(block + "\n\n"):
        return existing[len(block + "\n\n"):]
    if existing.startswith(block + "\n"):
        return existing[len(block + "\n"):]
    return None

def merge_guarded_text(existing, declaration, remove, generation):
    key = declaration.get("guardedTopLevelKey")
    marker = declaration.get("ownershipMarker")
    marker_prefix = declaration.get("ownershipMarkerPrefix")
    desired_line = declaration.get("desiredLine")
    if not metadata(key, 64) or not isinstance(marker, str) or not isinstance(desired_line, str):
        fail("invalid-manifest", "A guarded text declaration is invalid")
    if "\n" in marker or "\r" in marker or "\n" in desired_line or "\r" in desired_line:
        fail("invalid-manifest", "A guarded text declaration is invalid")
    if marker_prefix is not None and (not isinstance(marker_prefix, str) or not marker_prefix
                                      or marker != marker_prefix + str(generation)):
        fail("invalid-manifest", "A guarded text declaration is invalid")
    if "\ufeff" in existing:
        fail("ambiguous-guarded-setting", "A guarded user setting is multiline or ambiguous")

    block = marker + "\n" + desired_line
    owned_block = block
    remainder = owned_guarded_remainder(existing, block)
    if remainder is None and marker_prefix is not None:
        # The marker names the generation that wrote it. The same line under
        # a strictly older Holy marker is Holy's own block from before an
        # upgrade: install restamps it, remove strips it. Any other value
        # stays foreign and fails closed below.
        first_line = existing.split("\n", 1)[0]
        if prior_generation_marker(first_line, marker_prefix, generation):
            owned_block = first_line + "\n" + desired_line
            remainder = owned_guarded_remainder(existing, owned_block)

    if remainder is not None:
        remainder_state = guarded_top_level_state(remainder, key)
        if remainder_state == "multiline":
            fail("ambiguous-guarded-setting", "A guarded user setting is multiline or ambiguous")
        if remainder_state == "single":
            fail("foreign-guarded-setting", "A guarded user setting already has a different value")
        if remove:
            return remainder, True
        return block + existing[len(owned_block):], True

    state = guarded_top_level_state(existing, key)
    if state == "multiline":
        fail("ambiguous-guarded-setting", "A guarded user setting is multiline or ambiguous")
    if state == "single":
        fail("foreign-guarded-setting", "A guarded user setting already has a different value")
    if remove:
        return existing, False
    return (block + "\n" if not existing else block + "\n\n" + existing), False

def prior_generation_marker(line, marker_prefix, generation):
    if not line.startswith(marker_prefix):
        return False
    suffix = line[len(marker_prefix):]
    # ASCII digits only, matching the Swift guard: str.isdigit() accepts
    # non-ASCII Unicode decimals, which would let a crafted foreign file
    # pass as a prior Holy generation and be overwritten.
    if not suffix or any(character not in "0123456789" for character in suffix):
        return False
    return 0 < int(suffix) < generation

def owned_generated(contents, expected, marker_prefix, generation, line_index):
    if contents == expected:
        return True
    lines = contents.splitlines()
    if line_index >= len(lines):
        return False
    return prior_generation_marker(lines[line_index], marker_prefix, generation)

def restamped_generated(contents, expected, marker_prefix, generation, line_index):
    """An exact file that differs from the manifest only in the generation
    number of Holy's own marker line. Unlike owned_generated, the body must
    match byte for byte: this file is executed with no further review."""
    if contents == expected:
        return True
    lines = contents.split("\n")
    wanted = expected.split("\n")
    if len(lines) != len(wanted) or line_index >= len(lines):
        return False
    if not prior_generation_marker(lines[line_index], marker_prefix, generation):
        return False
    lines[line_index] = wanted[line_index]
    return lines == wanted

def canonical_json(value):
    return (json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True, allow_nan=False) + "\n").encode("utf-8")

def make_parent(path):
    parent = os.path.dirname(path)
    missing = []
    cursor = parent
    while cursor and not os.path.exists(cursor):
        missing.append(cursor)
        cursor = os.path.dirname(cursor)
    for directory in reversed(missing):
        os.mkdir(directory, 0o700)
    return parent

def write_atomic(path, data, mode):
    parent = make_parent(path)
    descriptor, temporary = tempfile.mkstemp(prefix=".holy-agent-state-", dir=parent)
    try:
        os.fchmod(descriptor, mode)
        with os.fdopen(descriptor, "wb", closefd=True) as handle:
            descriptor = -1
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
        temporary = None
        directory = os.open(parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if descriptor >= 0:
            os.close(descriptor)
        if temporary and os.path.exists(temporary):
            os.unlink(temporary)

def restore(path, snapshot):
    if snapshot["exists"]:
        write_atomic(path, snapshot["data"], snapshot["mode"])
    elif os.path.exists(path):
        os.unlink(path)
        directory = os.open(os.path.dirname(path), os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)

def lock_transaction(home, budget_ms):
    folder = os.path.join(home, ".holy-host-link")
    try:
        os.mkdir(folder, 0o700)
    except FileExistsError:
        pass
    directory = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(directory)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
            fail("unsafe-recovery", "Holy's recovery directory is not private")
        descriptor = os.open("bridge.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600, dir_fd=directory)
        info = os.fstat(descriptor)
        if info.st_uid != os.getuid() or not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o600:
            os.close(descriptor)
            fail("unsafe-recovery", "Holy's bridge lock is not private")
    finally:
        os.close(directory)
    deadline = time.monotonic() + budget_ms / 1000
    while True:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return descriptor, os.path.join(folder, "bridge-transaction.json")
        except BlockingIOError:
            if time.monotonic() >= deadline:
                os.close(descriptor)
                fail("transaction-busy", "Another bridge transaction is still settling")
            time.sleep(0.02)


def packed_snapshot(snapshot):
    return dict(snapshot, data=None if snapshot["data"] is None else base64.b64encode(snapshot["data"]).decode("ascii"))


def unpacked_snapshot(snapshot):
    if not isinstance(snapshot, dict) or type(snapshot.get("exists")) is not bool:
        fail("invalid-recovery", "The bridge recovery record needs attention")
    if not snapshot["exists"]:
        return {"exists": False, "data": None, "mode": None}
    mode = snapshot.get("mode")
    if type(mode) is not int or not 0 <= mode <= 0o7777:
        fail("invalid-recovery", "The bridge recovery permissions are invalid")
    data = base64.b64decode(snapshot.get("data", ""), validate=True)
    if len(data) > MAX_CONFIG:
        fail("invalid-recovery", "The bridge recovery file exceeds its original file contract")
    return {"exists": True, "data": data, "mode": mode}


def load_transaction(path, home):
    if not os.path.lexists(path):
        return None
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(descriptor, "rb") as handle:
        info = os.fstat(handle.fileno())
        # Before + after for at most 32 config and 17 owned files, base64
        # expansion, plus two request-sized envelopes. These are existing caps.
        maximum = 2 * ((32 * MAX_CONFIG + 17 * MAX_OWNED + 2) // 3 * 4) + 2 * MAX_INPUT
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o600 or not stat.S_ISREG(info.st_mode) or info.st_size > maximum:
            fail("unsafe-recovery", "The bridge recovery record is not safe to read")
        data = handle.read(maximum + 1)
        if len(data) > maximum:
            raise ValueError("Bridge recovery record exceeds its derived size bound")
        record = strict_loads(data, "Bridge recovery record")
    if not isinstance(record, dict) or record.get("version") != 1 or record.get("state") not in ("prepared", "committed", "rolled_back"):
        fail("invalid-recovery", "The bridge recovery record has an unsupported format")
    if not isinstance(record.get("entries"), list) or len(record["entries"]) > 49:
        fail("invalid-recovery", "The bridge recovery target list is invalid")
    for entry in record["entries"]:
        relative = os.path.relpath(entry["path"], home)
        _, resolved = resolve_target(home, relative)
        if resolved != entry["path"]:
            fail("recovery-target-changed", "A bridge recovery target changed location")
        unpacked_snapshot(entry["before"])
        unpacked_snapshot(entry["after"])
    return record


def save_transaction(record):
    write_atomic(transaction_path, canonical_json(record), 0o600)


def finish_transaction(record, state):
    global active_record
    result = record["result"] if state == "committed" else {
        "protocolVersion": PROTOCOL, "ok": False, "state": "blocked", "manualTrust": [],
        "message": "Remote setup was interrupted and its file changes were rolled back", "outcome": "not_applied"}
    completed = dict(record, state=state, entries=[], result=result)
    save_transaction(completed)
    active_record = completed
    return completed


def recover_transaction(record):
    if record["state"] != "prepared":
        return record
    observed = []
    for entry in record["entries"]:
        current = read_snapshot(entry["path"], MAX_CONFIG, "Bridge recovery target")
        before, after = unpacked_snapshot(entry["before"]), unpacked_snapshot(entry["after"])
        if current != before and current != after:
            fail("recovery-conflict", "A bridge target was edited after interruption; its backup was retained without overwriting the edit")
        observed.append((entry, current, before, after))
    if all(current == after for _, current, _, after in observed):
        return finish_transaction(record, "committed")
    for entry, _, before, after in reversed(observed):
        current = read_snapshot(entry["path"], MAX_CONFIG, "Bridge recovery target")
        if current == before:
            continue
        if current != after:
            fail("recovery-conflict", "A bridge target changed during recovery; its backup was retained")
        restore(entry["path"], before)
    return finish_transaction(record, "rolled_back")


def emit_transaction(record):
    sys.stdout.write(json.dumps(record["result"], separators=(",", ":"), sort_keys=True) + "\n")


def apply_transaction(changes, snapshots):
    global active_record
    entries = []
    for path, data, default_mode in changes:
        before = snapshots[path]
        if data is not None and len(data) > (MAX_OWNED if path.endswith("agent-state-hook.sh") else MAX_CONFIG):
            fail("file-too-large", "The merged adapter configuration exceeds its existing file contract")
        after = {"exists": data is not None, "data": data,
                 "mode": (before["mode"] if before["exists"] else default_mode) if data is not None else None}
        entries.append({"path": path, "before": packed_snapshot(before), "after": packed_snapshot(after)})
    active_record = {"version": 1, "operation_id": request["operationID"], "digest": request["payloadDigest"],
                     "state": "prepared", "entries": entries, "result": planned_result}
    save_transaction(active_record)  # Durable backups precede every target mutation.
    fail_at = int(os.environ.get("HOLY_AGENT_STATE_TEST_FAIL_AT", "0") or "0")
    try:
        for index, entry in enumerate(entries, start=1):
            if fail_at == index:
                raise OSError("injected transaction failure")
            before, after = unpacked_snapshot(entry["before"]), unpacked_snapshot(entry["after"])
            if read_snapshot(entry["path"], MAX_CONFIG, "Bridge transaction target") != before:
                fail("transaction-conflict", "A bridge target changed before its update")
            restore(entry["path"], after)
        finish_transaction(active_record, "committed")
    except Exception:
        recovered = recover_transaction(active_record)
        if recovered["state"] == "committed":
            return
        fail("write-failed", "Remote setup failed and its completed file changes were rolled back")


def validate_manifest(manifest, home):
    if not isinstance(manifest, dict) or manifest.get("protocolVersion") != PROTOCOL:
        fail("invalid-manifest", "The adapter manifest version is unsupported")
    generation = manifest.get("generationVersion")
    lifecycles = manifest.get("lifecycleValues")
    helper = manifest.get("helper")
    documents = manifest.get("hookDocuments")
    guarded_documents = manifest.get("guardedTextDocuments")
    exact_files = manifest.get("exactFiles")
    if not isinstance(generation, int) or generation < 1:
        fail("invalid-manifest", "The adapter generation is invalid")
    if not isinstance(lifecycles, list) or not lifecycles or not all(metadata(value, 48) for value in lifecycles):
        fail("invalid-manifest", "The adapter lifecycle vocabulary is invalid")
    if not isinstance(helper, dict) or not isinstance(documents, list) or not isinstance(guarded_documents, list) or not isinstance(exact_files, list):
        fail("invalid-manifest", "The adapter manifest is incomplete")
    if len(documents) > 16 or len(guarded_documents) > 16 or len(exact_files) > 16:
        fail("invalid-manifest", "The adapter manifest contains too many targets")
    return generation, set(lifecycles), helper, documents, guarded_documents, exact_files

try:
    raw = sys.stdin.buffer.read(MAX_INPUT + 1)
    if len(raw) > MAX_INPUT:
        fail("request-too-large", "The Holy adapter request is too large")
    request = strict_loads(raw, "Holy adapter request")
    if not isinstance(request, dict):
        fail("invalid-request", "The Holy adapter request is invalid")
    action = request.get("action")
    if action not in ("inspect", "install", "remove"):
        fail("invalid-request", "The Holy adapter action is invalid")

    home = os.path.realpath(os.path.expanduser("~"))
    expected_home = request.get("expectedHome")
    if not isinstance(expected_home, str) or home != os.path.realpath(expected_home):
        fail("home-changed", "The remote home changed between preflight and setup")
    try:
        uuid.UUID(request["operationID"])
        if not isinstance(request["payloadDigest"], str) or len(request["payloadDigest"]) != 64:
            raise ValueError()
        if type(request["budgetMs"]) is not int or request["budgetMs"] <= 0:
            raise ValueError()
    except (KeyError, ValueError, TypeError, AttributeError):
        fail("invalid-operation", "The bridge operation identity is invalid")
    transaction_lock, transaction_path = lock_transaction(home, request["budgetMs"])
    record = load_transaction(transaction_path, home)
    if record and record["operation_id"] == request["operationID"]:
        if record["digest"] != request["payloadDigest"]:
            fail("operation-conflict", "A bridge operation identity was reused with different content")
        active_record = record
        if record["state"] == "prepared":
            if not request.get("reconcile"):
                fail("pending-transaction", "An interrupted bridge transaction requires reconciliation")
            record = recover_transaction(record)
        emit_transaction(record)
        raise SystemExit(0)
    if record and record["state"] == "prepared":
        fail("pending-transaction", "Another interrupted bridge transaction requires reconciliation before setup can continue")
    generation, lifecycles, helper, documents, guarded_documents, exact_files = validate_manifest(request.get("manifest"), home)

    helper_relative = helper.get("relativePath")
    helper_content = helper.get("content")
    helper_mode = helper.get("mode")
    helper_marker = helper.get("ownershipMarkerPrefix")
    if helper_relative != ".local/share/holy-ghostty/agent-state-hook.sh" or not isinstance(helper_content, str) or helper_mode != 0o700 or not isinstance(helper_marker, str):
        fail("invalid-manifest", "The Holy helper declaration is invalid")
    helper_logical_path, helper_path = resolve_target(home, helper_relative)
    if len(helper_content.encode("utf-8")) > MAX_OWNED:
        fail("invalid-manifest", "The Holy helper is too large")

    targets = {}
    helper_snapshot = read_snapshot(helper_path, MAX_OWNED, "Holy helper")
    targets[helper_path] = helper_snapshot
    if helper_snapshot["exists"]:
        helper_existing = helper_snapshot["data"].decode("utf-8", errors="strict")
        if not owned_generated(helper_existing, helper_content, helper_marker, generation, 1):
            fail("foreign-helper", "Holy's remote helper path contains a different file")

    prepared_documents = []
    manual_trust = []
    seen_paths = {helper_path}
    for document in documents:
        if not isinstance(document, dict):
            fail("invalid-manifest", "A hook document declaration is invalid")
        source = document.get("source")
        relative = document.get("relativePath")
        desired = document.get("desiredRoot")
        if not metadata(source, 48) or not isinstance(desired, dict):
            fail("invalid-manifest", "A hook document declaration is invalid")
        _, target = resolve_target(home, relative)
        if target in seen_paths:
            fail("invalid-manifest", "The adapter manifest repeats a target")
        seen_paths.add(target)
        snapshot = read_snapshot(target, MAX_CONFIG, "Remote harness configuration")
        targets[target] = snapshot
        existing = parse_object(snapshot, "Remote harness configuration")
        removed = merge_hook_document(existing, desired, helper_logical_path, source, lifecycles, True)
        merged = removed if action == "remove" else merge_hook_document(existing, desired, helper_logical_path, source, lifecycles, False)
        document_data = None if action == "remove" and not snapshot["exists"] and not merged else canonical_json(merged)
        prepared_documents.append((target, document_data, 0o600, existing == merged, existing != removed))
        if bool(document.get("manualTrust")):
            manual_trust.append(source)

    prepared_guarded = []
    for document in guarded_documents:
        if not isinstance(document, dict):
            fail("invalid-manifest", "A guarded text declaration is invalid")
        relative = document.get("relativePath")
        _, target = resolve_target(home, relative)
        if target in seen_paths:
            fail("invalid-manifest", "The adapter manifest repeats a target")
        seen_paths.add(target)
        snapshot = read_snapshot(target, MAX_CONFIG, "Remote guarded configuration")
        targets[target] = snapshot
        try:
            existing = snapshot["data"].decode("utf-8") if snapshot["exists"] else ""
        except Exception:
            fail("invalid-text", "Remote guarded configuration is not valid UTF-8")
        merged, owned = merge_guarded_text(existing, document, action == "remove", generation)
        data = None if action == "remove" and not merged else merged.encode("utf-8")
        prepared_guarded.append((target, data, 0o600, existing == merged, owned))

    prepared_files = []
    for exact_file in exact_files:
        if not isinstance(exact_file, dict):
            fail("invalid-manifest", "An exact-file declaration is invalid")
        relative = exact_file.get("relativePath")
        content = exact_file.get("content")
        mode = exact_file.get("mode")
        marker = exact_file.get("ownershipMarkerPrefix")
        marker_line = exact_file.get("ownershipMarkerLine")
        accept_prior = exact_file.get("acceptPriorGeneration")
        if not isinstance(content, str) or mode not in (0o600, 0o700) or not isinstance(marker, str) or marker_line not in (0, 1) or not isinstance(accept_prior, bool):
            fail("invalid-manifest", "An exact-file declaration is invalid")
        _, target = resolve_target(home, relative)
        if target in seen_paths:
            fail("invalid-manifest", "The adapter manifest repeats a target")
        seen_paths.add(target)
        encoded = content.encode("utf-8")
        if len(encoded) > MAX_OWNED:
            fail("invalid-manifest", "A generated adapter file is too large")
        snapshot = read_snapshot(target, MAX_OWNED, "Generated adapter file")
        targets[target] = snapshot
        if snapshot["exists"]:
            existing = snapshot["data"].decode("utf-8", errors="strict")
            recognized = owned_generated if accept_prior else restamped_generated
            if not recognized(existing, content, marker, generation, marker_line):
                fail("foreign-adapter", "A generated adapter path contains a different file")
        prepared_files.append((target, encoded, mode, snapshot["exists"] and snapshot["data"] == encoded))

    helper_exact = helper_snapshot["exists"] and helper_snapshot["data"] == helper_content.encode("utf-8")
    documents_exact = all(item[3] for item in prepared_documents)
    guarded_exact = all(item[3] for item in prepared_guarded)
    files_exact = all(item[3] for item in prepared_files)
    present_count = int(helper_snapshot["exists"]) + sum(int(item[4]) for item in prepared_documents) + sum(int(item[4]) for item in prepared_guarded) + sum(int(targets[item[0]]["exists"]) for item in prepared_files)
    total_count = 1 + len(prepared_documents) + len(prepared_guarded) + len(prepared_files)

    if action == "inspect" or request.get("reconcile"):
        if helper_exact and documents_exact and guarded_exact and files_exact:
            state = "installed"
        elif present_count == 0:
            state = "not-installed"
        else:
            state = "partial"
        if request.get("reconcile"):
            applied = state == ("installed" if action == "install" else "not-installed")
            if not applied:
                emit(False, "blocked", "The original bridge result cannot be proved from the current files")
                raise SystemExit(0)
        emit(True, state, manual_trust=manual_trust if state == "installed" else [])
        raise SystemExit(0)

    changes = []
    if action == "install":
        changes.append((helper_path, helper_content.encode("utf-8"), helper_mode))
        changes.extend((path, data, mode) for path, data, mode, _, _ in prepared_documents)
        changes.extend((path, data, mode) for path, data, mode, _, _ in prepared_guarded)
        changes.extend((path, data, mode) for path, data, mode, _ in prepared_files)
    else:
        changes.extend((path, data, mode) for path, data, mode, _, _ in prepared_documents)
        changes.extend((path, data, mode) for path, data, mode, _, _ in prepared_guarded)
        changes.extend((path, None, mode) for path, _, mode, _ in prepared_files)
        changes.append((helper_path, None, helper_mode))

    planned_result = {"protocolVersion": PROTOCOL, "ok": True,
                      "state": "installed" if action == "install" else "not-installed",
                      "manualTrust": sorted(set(manual_trust if action == "install" else [])), "outcome": "applied"}
    apply_transaction(changes, targets)
    emit(True, "installed" if action == "install" else "not-installed", manual_trust=manual_trust if action == "install" else [])
except Blocked as error:
    emit(False, "blocked", error.message)
except SystemExit:
    raise
except Exception:
    emit(False, "blocked", "Remote setup failed before Holy could verify a complete result")
finally:
    if transaction_lock is not None:
        os.close(transaction_lock)
