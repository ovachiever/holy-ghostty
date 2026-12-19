import json
import os
import stat
import sys
import tempfile
import base64
import fcntl
import time
import uuid
import re
import select
import signal
import subprocess
import shlex
import shutil

MAX_INPUT = (
    1024 * 1024 + 4096
)  # Existing manifest bound plus the fixed Host Link envelope.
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
        "outcome": "applied"
        if ok
        else (
            "unknown"
            if active_record and active_record.get("state") == "prepared"
            else "not_applied"
        ),
    }
    if message:
        value["message"] = message
    sys.stdout.write(json.dumps(value, separators=(",", ":"), sort_keys=True) + "\n")


def fail(code, message):
    raise Blocked(code, message)


def strict_loads(raw, label):
    try:
        return json.loads(
            raw.decode("utf-8"),
            parse_constant=lambda _: fail("invalid-json", label + " is not valid JSON"),
        )
    except Blocked:
        raise
    except Exception:
        fail("invalid-json", label + " is not a valid JSON object")


def validate_relative(value):
    if not isinstance(value, str) or not value or len(value.encode("utf-8")) > 512:
        fail(
            "invalid-manifest", "The adapter manifest contains an invalid relative path"
        )
    if value.startswith("/") or "\x00" in value or "\n" in value:
        fail(
            "invalid-manifest", "The adapter manifest contains an invalid relative path"
        )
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


def alternate_helper_path(helper_path):
    if not isinstance(helper_path, str):
        return None
    app_support = "/Library/Application Support/Holy Ghostty/agent-state-hook.sh"
    xdg_share = "/.local/share/holy-ghostty/agent-state-hook.sh"
    for candidate in (os.path.normpath(helper_path), helper_path):
        if candidate.endswith(app_support):
            raw_home = candidate[: -len(app_support)]
            home = os.path.normpath(raw_home) if raw_home else ""
            if home and home not in (".", "/"):
                return os.path.join(
                    home, ".local/share/holy-ghostty/agent-state-hook.sh"
                )
        if candidate.endswith(xdg_share):
            raw_home = candidate[: -len(xdg_share)]
            home = os.path.normpath(raw_home) if raw_home else ""
            if home and home not in (".", "/"):
                return os.path.join(
                    home, "Library/Application Support/Holy Ghostty/agent-state-hook.sh"
                )
    return None


def owned_hook_exact(command, helper_path, source, lifecycle_values):
    if not isinstance(command, str):
        return False
    prefix = shell_quote(helper_path) + " " + source + " "
    if not command.startswith(prefix):
        return False
    remainder = command[len(prefix) :]
    if remainder.endswith(" --observer"):
        remainder = remainder[: -len(" --observer")]
    # Byte-exact mirror of HolyAgentStateBridge.hookSessionIDCaptureArgument.
    # The current generation appends it to stdin-backed commands; a bare
    # remainder is the prior shape, still owned so upgrades replace it.
    capture = ' "$(/usr/bin/python3 -c \'import json,sys;print(json.load(sys.stdin).get("session_id") or "")\' 2>/dev/null)"'
    if remainder.endswith(capture):
        remainder = remainder[: -len(capture)]
    elif remainder.endswith(" --native"):
        remainder = remainder[: -len(" --native")]
    fields = remainder.split(" ")
    return (
        len(fields) == 2 and fields[0] in lifecycle_values and metadata(fields[1], 64)
    )


def owned_hook(command, helper_path, source, lifecycle_values):
    if owned_hook_exact(command, helper_path, source, lifecycle_values):
        return True
    alt = alternate_helper_path(helper_path)
    return bool(alt and owned_hook_exact(command, alt, source, lifecycle_values))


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


def droid_hook_metadata(key, value):
    return (key == "claudeHooksImported" and type(value) is bool) or (
        key == "importedClaudeHooks"
        and isinstance(value, list)
        and all(isinstance(item, str) for item in value)
    )


def checked_hook_root(value, label, source=None):
    if not isinstance(value, dict):
        fail("invalid-hooks", label + " is not a JSON object")
    hooks = value.get("hooks")
    if hooks is not None and not isinstance(hooks, dict):
        fail("invalid-hooks", label + " has a malformed hooks object")
    for event, groups in (hooks or {}).items():
        if source == "droid" and droid_hook_metadata(event, groups):
            continue
        if not isinstance(event, str) or not isinstance(groups, list):
            fail("invalid-hooks", label + " has malformed hook groups")
        for group in groups:
            if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
                fail("invalid-hooks", label + " has malformed hook handlers")
            if not all(isinstance(handler, dict) for handler in group["hooks"]):
                fail("invalid-hooks", label + " has malformed hook handlers")
    return value


def antigravity_commands(group):
    commands = []
    for event, handlers in group.items():
        if event == "enabled":
            continue
        if not isinstance(handlers, list):
            return None
        for handler in handlers:
            if not isinstance(handler, dict):
                return None
            if isinstance(handler.get("command"), str):
                commands.append(handler["command"])
            else:
                nested = handler.get("hooks")
                if not isinstance(nested, list) or not nested:
                    return None
                for item in nested:
                    if not isinstance(item, dict) or not isinstance(
                        item.get("command"), str
                    ):
                        return None
                    commands.append(item["command"])
    return commands


def merge_antigravity_document(existing, desired, helper_path, remove):
    result = dict(existing)
    command = "/usr/bin/python3 " + shell_quote(
        os.path.join(os.path.dirname(helper_path), "antigravity-state-hook.py")
    )
    allowed_commands = {command}
    alt = alternate_helper_path(helper_path)
    if alt:
        allowed_commands.add(
            "/usr/bin/python3 "
            + shell_quote(
                os.path.join(os.path.dirname(alt), "antigravity-state-hook.py")
            )
        )
    if "holy-ghostty" in result:
        group = result["holy-ghostty"]
        commands = antigravity_commands(group) if isinstance(group, dict) else None
        if not commands or any(c not in allowed_commands for c in commands):
            fail("invalid-hooks", "The holy-ghostty group contains foreign handlers")
    legacy = result.get("holy-and-agent-do")
    if (
        isinstance(legacy, dict)
        and legacy.get("enabled") is False
        and antigravity_commands(legacy)
        and all("gemini-hook-bridge.py" in c for c in antigravity_commands(legacy))
    ):
        result.pop("holy-and-agent-do")
    result.pop("holy-ghostty", None)
    if not remove:
        group = desired.get("holy-ghostty")
        commands = antigravity_commands(group) if isinstance(group, dict) else None
        if not commands or any(c != command for c in commands):
            fail("invalid-manifest", "The Antigravity adapter group is invalid")
        result["holy-ghostty"] = group
    return result


def merge_hook_document(
    existing, desired, helper_path, source, lifecycle_values, remove
):
    if source == "gemini":
        return merge_antigravity_document(existing, desired, helper_path, remove)
    if source == "cursor":
        result = dict(checked_cursor_root(existing))
        desired_hooks = checked_cursor_root(desired).get("hooks") or {}
        hooks = dict(result.get("hooks") or {})
        for event in sorted(set(hooks) | set(desired_hooks)):
            retained, insertion = [], None
            for handler in hooks.get(event, []):
                if owned_hook(
                    handler.get("command"), helper_path, source, lifecycle_values
                ):
                    if insertion is None:
                        insertion = len(retained)
                else:
                    retained.append(handler)
            index = len(retained) if insertion is None else insertion
            retained[index:index] = [] if remove else desired_hooks.get(event, [])
            if retained:
                hooks[event] = retained
            else:
                hooks.pop(event, None)
        if hooks:
            result["hooks"] = hooks
        else:
            result.pop("hooks", None)
        if not remove:
            result["version"] = 1
        return result
    result = dict(checked_hook_root(existing, "Remote harness configuration", source))
    desired = checked_hook_root(desired, "Holy adapter manifest", source)
    hooks = dict(result.get("hooks") or {})
    desired_hooks = desired.get("hooks") or {}
    events = sorted(set(hooks.keys()) | set(desired_hooks.keys()))
    for event in events:
        if (
            source == "droid"
            and event in hooks
            and droid_hook_metadata(event, hooks[event])
        ):
            continue
        retained = []
        insertion = None
        for group in hooks.get(event, []):
            handlers = group["hooks"]
            keep = [
                handler
                for handler in handlers
                if not owned_hook(
                    handler.get("command"), helper_path, source, lifecycle_values
                )
                and not owned_watcher_hook(handler.get("command"))
            ]
            if len(keep) != len(handlers) and insertion is None:
                insertion = len(retained)
            if keep:
                copy = dict(group)
                copy["hooks"] = keep
                retained.append(copy)
        wanted = [] if remove else desired_hooks.get(event, [])
        index = min(
            insertion if insertion is not None else len(retained), len(retained)
        )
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


def checked_cursor_root(root):
    if not isinstance(root, dict) or (
        "version" in root and (type(root["version"]) is not int or root["version"] != 1)
    ):
        fail("invalid-hooks", "Unsupported Cursor hooks version")
    hooks = root.get("hooks", {})
    if not isinstance(hooks, dict) or any(
        not isinstance(event, str)
        or not isinstance(handlers, list)
        or any(not isinstance(handler, dict) for handler in handlers)
        for event, handlers in hooks.items()
    ):
        fail("invalid-hooks", "Cursor has malformed hook handlers")
    return root


def guarded_assignment_prefix(line, key):
    for candidate in (key, '"' + key + '"', "'" + key + "'"):
        if not line.startswith(candidate):
            continue
        remainder = line[len(candidate) :]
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
        remainder = body[len(candidate) :]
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


def guarded_top_level_state(contents, key, with_span=False):
    multiline = None
    square_depth = 0
    brace_depth = 0
    entered_table = False
    result, span, offset = "absent", None, 0
    for raw_line in contents.split("\n"):
        line = raw_line[:-1] if raw_line.endswith("\r") else raw_line
        starts_top = multiline is None and square_depth == 0 and brace_depth == 0
        if starts_top and not entered_table:
            stripped = line.strip(" \t")
            if stripped and not stripped.startswith("#"):
                if stripped.startswith("["):
                    if guarded_table_header(stripped, key):
                        return ("single", None) if with_span else "single"
                    entered_table = True
                elif guarded_assignment_prefix(stripped, key):
                    if result != "absent":
                        return ("multiline", None) if with_span else "multiline"
                    result = (
                        "single"
                        if guarded_assignment_single_line(stripped)
                        else "multiline"
                    )
                    span = (offset, offset + len(line))
        multiline, square_depth, brace_depth = scan_toml_line(
            line, multiline, square_depth, brace_depth
        )
        offset += len(raw_line) + 1
    return (result, span) if with_span else result


def owned_guarded_remainder(existing, block):
    if existing in (block, block + "\n"):
        return ""
    if existing.startswith(block + "\n\n"):
        return existing[len(block + "\n\n") :]
    if existing.startswith(block + "\n"):
        return existing[len(block + "\n") :]
    return None


CODEX_WRAP_MARKER = (
    "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify-wrap.v1 ("
)
CODEX_DELEGATION_MARKER = (
    "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify-delegation.v1"
)
CODEX_ADAPTER_NAME = "holy-codex-turn-complete.py"


def notify_command(line):
    """The same bounded single-line TOML string-array grammar as the Swift owner."""
    match = re.match(r"^[ \t]*(?:notify|\"notify\"|'notify')[ \t]*=[ \t]*\[", line)
    if not match:
        return None
    index, arguments, ends = match.end(), [], []
    escapes = {
        '"': '"',
        "\\": "\\",
        "b": "\b",
        "t": "\t",
        "n": "\n",
        "f": "\f",
        "r": "\r",
    }
    while True:
        while index < len(line) and line[index] in " \t":
            index += 1
        if index < len(line) and line[index] == "]":
            break
        if index >= len(line) or line[index] not in "\"'":
            return None
        quote, value = line[index], ""
        index += 1
        while index < len(line):
            char = line[index]
            index += 1
            if char == quote:
                break
            if (ord(char) < 32 and char != "\t") or ord(char) == 127:
                return None
            if char == "\\" and quote == '"':
                if index >= len(line):
                    return None
                char = line[index]
                index += 1
                if char in escapes:
                    char = escapes[char]
                elif char in ("u", "U"):
                    count = 4 if char == "u" else 8
                    digits = line[index : index + count]
                    if len(digits) != count or not re.fullmatch(
                        r"[0-9a-fA-F]+", digits
                    ):
                        return None
                    number = int(digits, 16)
                    if number > 0x10FFFF or 0xD800 <= number <= 0xDFFF:
                        return None
                    char = chr(number)
                    index += count
                else:
                    return None
            value += char
        else:
            return None
        arguments.append(value)
        ends.append(index)
        while index < len(line) and line[index] in " \t":
            index += 1
        if index < len(line) and line[index] == "]":
            break
        if index >= len(line) or line[index] != ",":
            return None
        index += 1
    rest = line[index + 1 :].lstrip(" \t")
    if (rest and not rest.startswith("#")) or not arguments or not arguments[0]:
        return None
    return arguments, ends


def notify_json(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def wrapped_notify_line(arguments, adapter):
    return (
        "notify = ["
        + ", ".join(
            notify_json(v)
            for v in (adapter, "--previous-notify", notify_json(arguments))
        )
        + "]"
    )


def merge_codex_notify(existing, span, desired_line, remove):
    if span is None:
        fail("foreign-guarded-setting", "Codex notify cannot be preserved safely")
    start, end = span
    line, prefix, suffix = existing[start:end], existing[:start], existing[end:]
    desired = notify_command(desired_line)
    command = notify_command(line)
    if not desired or len(desired[0]) != 1 or not command:
        fail("foreign-guarded-setting", "Codex notify cannot be preserved safely")
    adapter, (arguments, ends) = desired[0][0], command
    marker = prefix[:-1].rsplit("\n", 1)[-1] if prefix.endswith("\n") else ""
    if marker.startswith(CODEX_WRAP_MARKER):
        try:
            if not marker.endswith(")"):
                raise ValueError()
            original = base64.b64decode(
                marker[len(CODEX_WRAP_MARKER) : -1], validate=True
            ).decode("utf-8")
            previous = notify_command(original)
            if (
                "\n" in original
                or "\r" in original
                or not previous
                or any(CODEX_ADAPTER_NAME in arg for arg in previous[0])
            ):
                raise ValueError()
            if line != wrapped_notify_line(previous[0], adapter):
                raise ValueError()
        except (ValueError, UnicodeError):
            fail("foreign-guarded-setting", "Holy's wrapped Codex notify was modified")
        return (
            prefix[: -len(marker) - 1] + original + suffix if remove else existing
        ), True
    sky = (
        len(arguments) >= 2
        and arguments[0].endswith("/SkyComputerUseClient")
        and arguments[1] == "turn-ended"
    )
    delegation = ', "--previous-notify", ' + notify_json(notify_json([adapter]))
    if marker == CODEX_DELEGATION_MARKER and remove:
        if not sky or len(arguments) != 4 or line[ends[1] : ends[3]] != delegation:
            fail(
                "foreign-guarded-setting", "Holy's delegated Codex notify was modified"
            )
        return prefix[: -len(marker) - 1] + line[: ends[1]] + line[
            ends[3] :
        ] + suffix, True
    if sky and len(arguments) == 4 and arguments[2] == "--previous-notify":
        try:
            previous = json.loads(arguments[3])
            if (
                isinstance(previous, list)
                and len(previous) == 1
                and isinstance(previous[0], str)
                and os.path.basename(previous[0]) == CODEX_ADAPTER_NAME
            ):
                return existing, True
        except ValueError:
            pass
    if remove or any(CODEX_ADAPTER_NAME in arg for arg in arguments):
        fail("foreign-guarded-setting", "Codex notify cannot be preserved safely")
    if sky and len(arguments) == 2:
        return prefix + CODEX_DELEGATION_MARKER + "\n" + line[
            : ends[1]
        ] + delegation + line[ends[1] :] + suffix, False
    marker = CODEX_WRAP_MARKER + base64.b64encode(line.encode()).decode() + ")"
    return prefix + marker + "\n" + wrapped_notify_line(
        arguments, adapter
    ) + suffix, False


def merge_guarded_text(existing, declaration, remove, generation):
    key = declaration.get("guardedTopLevelKey")
    marker = declaration.get("ownershipMarker")
    marker_prefix = declaration.get("ownershipMarkerPrefix")
    desired_line = declaration.get("desiredLine")
    if (
        not metadata(key, 64)
        or not isinstance(marker, str)
        or not isinstance(desired_line, str)
    ):
        fail("invalid-manifest", "A guarded text declaration is invalid")
    if "\n" in marker or "\r" in marker or "\n" in desired_line or "\r" in desired_line:
        fail("invalid-manifest", "A guarded text declaration is invalid")
    if marker_prefix is not None and (
        not isinstance(marker_prefix, str)
        or not marker_prefix
        or marker != marker_prefix + str(generation)
    ):
        fail("invalid-manifest", "A guarded text declaration is invalid")
    if "\ufeff" in existing:
        fail(
            "ambiguous-guarded-setting",
            "A guarded user setting is multiline or ambiguous",
        )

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
            fail(
                "ambiguous-guarded-setting",
                "A guarded user setting is multiline or ambiguous",
            )
        if remainder_state == "single":
            fail(
                "foreign-guarded-setting",
                "A guarded user setting already has a different value",
            )
        if remove:
            return remainder, True
        return block + existing[len(owned_block) :], True

    state, span = guarded_top_level_state(existing, key, with_span=True)
    if state == "multiline":
        fail(
            "ambiguous-guarded-setting",
            "A guarded user setting is multiline or ambiguous",
        )
    if state == "single":
        if key == "notify" and declaration.get("id") == "codex-notify-config":
            return merge_codex_notify(existing, span, desired_line, remove)
        fail(
            "foreign-guarded-setting",
            "A guarded user setting already has a different value",
        )
    if remove:
        return existing, False
    return (block + "\n" if not existing else block + "\n\n" + existing), False


def prior_generation_marker(line, marker_prefix, generation):
    if not line.startswith(marker_prefix):
        return False
    suffix = line[len(marker_prefix) :]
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
    return (
        json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True, allow_nan=False)
        + "\n"
    ).encode("utf-8")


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
        descriptor = os.open(
            "bridge.lock",
            os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW,
            0o600,
            dir_fd=directory,
        )
        info = os.fstat(descriptor)
        if (
            info.st_uid != os.getuid()
            or not stat.S_ISREG(info.st_mode)
            or stat.S_IMODE(info.st_mode) != 0o600
        ):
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
    return dict(
        snapshot,
        data=None
        if snapshot["data"] is None
        else base64.b64encode(snapshot["data"]).decode("ascii"),
    )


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
        fail(
            "invalid-recovery",
            "The bridge recovery file exceeds its original file contract",
        )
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
        if (
            info.st_uid != os.getuid()
            or stat.S_IMODE(info.st_mode) != 0o600
            or not stat.S_ISREG(info.st_mode)
            or info.st_size > maximum
        ):
            fail("unsafe-recovery", "The bridge recovery record is not safe to read")
        data = handle.read(maximum + 1)
        if len(data) > maximum:
            raise ValueError("Bridge recovery record exceeds its derived size bound")
        record = strict_loads(data, "Bridge recovery record")
    if (
        not isinstance(record, dict)
        or record.get("version") != 1
        or record.get("state") not in ("prepared", "committed", "rolled_back")
    ):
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
    result = (
        record["result"]
        if state == "committed"
        else {
            "protocolVersion": PROTOCOL,
            "ok": False,
            "state": "blocked",
            "manualTrust": [],
            "message": "Remote setup was interrupted and its file changes were rolled back",
            "outcome": "not_applied",
        }
    )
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
        before, after = (
            unpacked_snapshot(entry["before"]),
            unpacked_snapshot(entry["after"]),
        )
        if current != before and current != after:
            fail(
                "recovery-conflict",
                "A bridge target was edited after interruption; its backup was retained without overwriting the edit",
            )
        observed.append((entry, current, before, after))
    if all(current == after for _, current, _, after in observed):
        return finish_transaction(record, "committed")
    for entry, _, before, after in reversed(observed):
        current = read_snapshot(entry["path"], MAX_CONFIG, "Bridge recovery target")
        if current == before:
            continue
        if current != after:
            fail(
                "recovery-conflict",
                "A bridge target changed during recovery; its backup was retained",
            )
        restore(entry["path"], before)
    return finish_transaction(record, "rolled_back")


def emit_transaction(record):
    sys.stdout.write(
        json.dumps(record["result"], separators=(",", ":"), sort_keys=True) + "\n"
    )


def apply_transaction(changes, snapshots, owned_modes=None):
    global active_record
    entries = []
    for path, data, default_mode in changes:
        before = snapshots[path]
        if data is not None and len(data) > (
            MAX_OWNED if path.endswith("agent-state-hook.sh") else MAX_CONFIG
        ):
            fail(
                "file-too-large",
                "The merged adapter configuration exceeds its existing file contract",
            )
        mode = (owned_modes or {}).get(
            path, before["mode"] if before["exists"] else default_mode
        )
        after = {
            "exists": data is not None,
            "data": data,
            "mode": mode if data is not None else None,
        }
        if data is not None and path.endswith("agent-state-hook.sh"):
            after["mode"] |= 0o100
        entries.append(
            {
                "path": path,
                "before": packed_snapshot(before),
                "after": packed_snapshot(after),
            }
        )
    active_record = {
        "version": 1,
        "operation_id": request["operationID"],
        "digest": request["payloadDigest"],
        "state": "prepared",
        "entries": entries,
        "result": planned_result,
    }
    save_transaction(active_record)  # Durable backups precede every target mutation.
    fail_at = int(os.environ.get("HOLY_AGENT_STATE_TEST_FAIL_AT", "0") or "0")
    try:
        for index, entry in enumerate(entries, start=1):
            if fail_at == index:
                raise OSError("injected transaction failure")
            before, after = (
                unpacked_snapshot(entry["before"]),
                unpacked_snapshot(entry["after"]),
            )
            if (
                read_snapshot(entry["path"], MAX_CONFIG, "Bridge transaction target")
                != before
            ):
                fail(
                    "transaction-conflict", "A bridge target changed before its update"
                )
            restore(entry["path"], after)
        finish_transaction(active_record, "committed")
    except Exception:
        recovered = recover_transaction(active_record)
        if recovered["state"] == "committed":
            return
        fail(
            "write-failed",
            "Remote setup failed and its completed file changes were rolled back",
        )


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
    if (
        not isinstance(lifecycles, list)
        or not lifecycles
        or not all(metadata(value, 48) for value in lifecycles)
    ):
        fail("invalid-manifest", "The adapter lifecycle vocabulary is invalid")
    if (
        not isinstance(helper, dict)
        or not isinstance(documents, list)
        or not isinstance(guarded_documents, list)
        or not isinstance(exact_files, list)
    ):
        fail("invalid-manifest", "The adapter manifest is incomplete")
    if len(documents) > 16 or len(guarded_documents) > 16 or len(exact_files) > 16:
        fail("invalid-manifest", "The adapter manifest contains too many targets")
    return (
        generation,
        set(lifecycles),
        helper,
        documents,
        guarded_documents,
        exact_files,
    )


# Read-only diagnostics share the installer manifest. Native command output and
# configuration never leave this process; only the fixed vocabulary below does.
def readiness_fact(state, code):
    return {"state": state, "code": code}


def readiness_stop(process):
    if process.returncode is None:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        except PermissionError:
            # Darwin can report EPERM for an unreaped zombie-only group.
            # Reap our exited child, then only check for disappearance. Never
            # send another destructive signal after its PID can be reused.
            process.wait(timeout=1)
            try:
                os.killpg(process.pid, 0)
            except ProcessLookupError:
                pass
            else:
                raise
    process.wait()
    for stream in (process.stdin, process.stdout, process.stderr):
        if stream is not None:
            stream.close()


def readiness_run(argv, directory, deadline, environment=None, rpc=False):
    """Bound both time and bytes, including children, without a shell or model turn.

    The Codex RPC uses only initialize and hooks/list. It never creates a thread,
    connects to a shared daemon, executes hooks, changes trust or starts MCP.
    """
    process = None
    try:
        if time.monotonic() >= deadline:
            return None
        process = subprocess.Popen(
            argv,
            cwd=directory,
            env=environment,
            stdin=subprocess.PIPE if rpc else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL if rpc else subprocess.STDOUT,
            start_new_session=True,
        )
        pending = bytearray()
        total = 0
        if rpc:
            process.stdin.write(
                json.dumps(
                    {
                        "id": 1,
                        "method": "initialize",
                        "params": {
                            "clientInfo": {"name": "holy-readiness", "version": "1"},
                            "capabilities": {"experimentalApi": True},
                        },
                    }
                ).encode()
                + b"\n"
            )
            process.stdin.flush()
        while time.monotonic() < deadline:
            if not select.select(
                [process.stdout], [], [], max(0, deadline - time.monotonic())
            )[0]:
                return None
            chunk = os.read(process.stdout.fileno(), 16384)
            if not chunk:
                return (
                    (
                        process.wait(timeout=max(0.01, deadline - time.monotonic())),
                        bytes(pending),
                    )
                    if not rpc
                    else None
                )
            total += len(chunk)
            if total > 262144:
                return None
            pending.extend(chunk)
            if not rpc:
                continue
            while b"\n" in pending:
                line, _, rest = pending.partition(b"\n")
                pending = bytearray(rest)
                reply = json.loads(line)
                if not isinstance(reply, dict):
                    return None
                if reply.get("id") == 1:
                    if "error" in reply:
                        return None
                    process.stdin.write(b'{"method":"initialized"}\n')
                    process.stdin.write(
                        json.dumps(
                            {
                                "id": 2,
                                "method": "hooks/list",
                                "params": {"cwds": [directory]},
                            }
                        ).encode()
                        + b"\n"
                    )
                    process.stdin.flush()
                elif reply.get("id") == 2:
                    return reply.get("result")
        return None
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    finally:
        if process is not None:
            readiness_stop(process)


def readiness_agy_tmux(path, directory, deadline, environment, home, socket):
    """Probe only an existing GUI server; its child owns the same deadline.

    run-shell's client exit status alone does not attest to the job's result.
    Suppress all native output and require a private receipt from our wrapper.
    No run-shell output or failure status may put an operator pane in view mode.
    """
    if (
        not isinstance(socket, str)
        or not socket
        or len(socket.encode()) > 255
        or "/" in socket
        or any(ord(c) < 32 for c in socket)
        or time.monotonic() >= deadline
    ):
        return None
    candidates = [
        shutil.which("tmux", path=environment.get("PATH", os.defpath)),
        "/opt/homebrew/bin/tmux",
        "/usr/local/bin/tmux",
    ]
    tmux = next(
        (p for p in candidates if p and os.path.isfile(p) and os.access(p, os.X_OK)),
        None,
    )
    if not tmux:
        return None
    marker = "holy-agy-ready-" + uuid.uuid4().hex
    # The server's run-shell child is outside the tmux client's process group.
    # Bound it independently so client timeout/cancellation cannot orphan agy.
    program = """import os,signal,subprocess,sys,time
remaining = float(sys.argv[3]) - time.clock_gettime(time.CLOCK_MONOTONIC)
if remaining <= 0:
    sys.exit(1)
p = subprocess.Popen([sys.argv[1], 'models'], cwd=sys.argv[2],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    start_new_session=True)
try:
    status = p.wait(timeout=max(0, float(sys.argv[3]) - time.clock_gettime(time.CLOCK_MONOTONIC)))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    p.wait()
    sys.exit(1)
if status == 0:
    with open(sys.argv[4], 'x') as receipt:
        receipt.write(sys.argv[5])
"""
    env_args = [
        "/usr/bin/env",
        "-i",
        "HOME=" + home,
        "PATH=" + environment.get("PATH", os.defpath),
    ]
    for key in ("USER", "LOGNAME"):
        if environment.get(key):
            env_args.append(key + "=" + environment[key])
    with tempfile.TemporaryDirectory(prefix="holy-agy-readiness-") as temporary:
        receipt = os.path.join(temporary, "result")
        # Python 3.9's Darwin time.monotonic() has a process-local origin.
        # CLOCK_MONOTONIC is host-wide, so a long-lived bridge and a new job agree.
        server_deadline = time.clock_gettime(time.CLOCK_MONOTONIC) + max(
            0, deadline - time.monotonic()
        )
        command = shlex.join(
            env_args
            + [
                sys.executable,
                "-c",
                program,
                path,
                directory,
                str(server_deadline),
                receipt,
                marker,
            ]
        )
        # tmux expands formats before /bin/sh parses quotes. Escape that layer,
        # and swallow job errors as well as output to leave the current pane alone.
        command = command.replace("#", "##") + " >/dev/null 2>&1; :"
        result = readiness_run(
            [tmux, "-N", "-L", socket, "run-shell", command],
            directory,
            deadline,
            environment,
        )
        if result and result[0] == 0:
            try:
                with open(receipt) as stream:
                    if stream.read(len(marker) + 1) == marker:
                        return (0, b"")
            except OSError:
                pass
    return None


def readiness_codex_hooks(listing, desired, directory):
    """Consume native effective hashes/trust, never implement a second trust store."""
    if (
        not desired.get("hooks")
        or not isinstance(listing, dict)
        or not isinstance(listing.get("data"), list)
    ):
        return readiness_fact("unavailable", "hooks_unverified")
    rows = [
        row
        for row in listing["data"]
        if isinstance(row, dict) and row.get("cwd") == directory
    ]
    if (
        len(rows) != 1
        or rows[0].get("errors")
        or not isinstance(rows[0].get("hooks"), list)
    ):
        return readiness_fact("unavailable", "hooks_unverified")
    hooks = rows[0]["hooks"]
    for event, groups in desired.get("hooks", {}).items():
        for group in groups:
            for handler in group["hooks"]:
                matches = [
                    h
                    for h in hooks
                    if h.get("eventName") == event[0].lower() + event[1:]
                    and h.get("handlerType") == "command"
                    and h.get("command") == handler.get("command")
                    and (h.get("matcher") or None) == (group.get("matcher") or None)
                ]
                if len(matches) != 1:
                    return readiness_fact("missing", "hooks_missing")
                hook = matches[0]
                if hook.get("enabled") is not True:
                    return readiness_fact("missing", "hooks_disabled")
                if hook.get("trustStatus") == "modified":
                    return readiness_fact("stale", "hooks_changed")
                if hook.get("trustStatus") == "untrusted":
                    return readiness_fact("missing", "hooks_unapproved")
                if hook.get("trustStatus") not in ("trusted", "managed"):
                    return readiness_fact("unavailable", "hooks_unverified")
                if hook.get("timeoutSec") != handler.get("timeout", 600) or hook.get(
                    "async"
                ) != handler.get("async", False):
                    return readiness_fact("stale", "hooks_mismatch")
    return readiness_fact("healthy", "hooks_approved")


def readiness_hook_document(declaration, home):
    _, path = resolve_target(home, declaration["relativePath"])
    source = declaration.get("source")
    check = (
        checked_cursor_root
        if source == "cursor"
        else lambda value: checked_hook_root(value, "Hook configuration", source)
    )
    current = (
        check(
            parse_object(
                read_snapshot(path, MAX_CONFIG, "Hook configuration"),
                "Hook configuration",
            )
        ).get("hooks")
        or {}
    )
    desired = check(declaration["desiredRoot"]).get("hooks") or {}
    if not desired:
        return False
    if source == "cursor":
        return all(
            all(handler in current.get(event, []) for handler in handlers)
            for event, handlers in desired.items()
        )
    return all(
        all(
            any(
                (cg.get("matcher") or "") == (group.get("matcher") or "")
                and all(handler in cg.get("hooks", []) for handler in group["hooks"])
                for cg in current.get(event, [])
            )
            for group in groups
        )
        for event, groups in desired.items()
    )


def opencode_config_override(home):
    """OPENCODE_CONFIG_DIR names the folder itself and wins over XDG_CONFIG_HOME."""
    configured = os.environ.get("OPENCODE_CONFIG_DIR") or os.path.join(
        os.environ.get("XDG_CONFIG_HOME") or os.path.join(home, ".config"), "opencode"
    )
    return os.path.realpath(configured) != os.path.realpath(
        os.path.join(home, ".config/opencode")
    )


def readiness_integration(runtime, manifest, home, directory, deadline):
    if runtime in ("opencode", "amp"):
        if runtime == "opencode" and opencode_config_override(home):
            return readiness_fact("unavailable", "config_override")
        if (
            runtime == "amp"
            and os.environ.get("XDG_CONFIG_HOME")
            and os.path.realpath(os.environ["XDG_CONFIG_HOME"])
            != os.path.join(home, ".config")
        ):
            return readiness_fact("unavailable", "config_override")
        declaration = next(
            (d for d in manifest["exactFiles"] if d.get("id") == runtime), None
        )
        if declaration:
            _, path = resolve_target(home, declaration["relativePath"])
            if (
                read_snapshot(path, MAX_OWNED, "OpenCode plugin")["data"]
                == declaration["content"].encode()
            ):
                return readiness_fact("healthy", "integration_current")
        return readiness_fact("missing", "integration_missing")
    if runtime == "shoggoth":
        declarations = [d for d in manifest["exactFiles"] if d.get("id") == "shoggoth"]
        expected = {
            ".local/bin/holy-shoggoth",
            ".local/bin/shoggoth",
            ".local/share/holy-ghostty/holy-agent-state",
        }
        if {d["relativePath"] for d in declarations} != expected:
            return readiness_fact("missing", "integration_missing")
        for declaration in declarations:
            _, path = resolve_target(home, declaration["relativePath"])
            current = read_snapshot(path, MAX_OWNED, "Holy Shoggoth wrapper")
            if (
                current["data"] != declaration["content"].encode()
                or not current["mode"] & 0o100
            ):
                return readiness_fact("missing", "integration_missing")
        return readiness_fact("healthy", "integration_current")
    if runtime == "antigravity":
        # Registration stays owned by agent-do. Its read-only status command
        # checks the effective project/global chain independently of CLI release.
        agent_home = os.environ.get("AGENT_DO_HOME", os.path.join(home, ".agent-do"))
        try:
            root = (
                (
                    read_snapshot(
                        os.path.join(agent_home, "install-path"),
                        4096,
                        "agent-do location",
                    )["data"]
                    or b""
                )
                .decode()
                .strip()
            )
            if root:
                register = os.path.join(
                    root, "hooks/antigravity/agent-do-antigravity-register.py"
                )
                result = readiness_run(
                    [
                        sys.executable,
                        register,
                        "status",
                        "--command",
                        os.path.join(
                            agent_home, "hooks/antigravity/agent-do-antigravity-hook.py"
                        ),
                        "--project",
                        directory,
                        "--json",
                    ],
                    directory,
                    min(deadline, time.monotonic() + 3),
                )
                status = json.loads(result[1]) if result and result[0] == 0 else None
                if (
                    isinstance(status, dict)
                    and status.get("contract") == "antigravity-hooks-status/1"
                    and status.get("ready") is True
                ):
                    return readiness_fact("healthy", "integration_current")
        except (Blocked, OSError, ValueError):
            pass
        return readiness_fact("missing", "agy_hooks_missing")
    if runtime in ("codex", "claude"):
        variable, default = (
            ("CODEX_HOME", ".codex")
            if runtime == "codex"
            else ("CLAUDE_CONFIG_DIR", ".claude")
        )
        override = os.environ.get(variable)
        if override and os.path.realpath(override) != os.path.join(home, default):
            return readiness_fact("unavailable", "config_override")
    documents = [d for d in manifest["hookDocuments"] if d.get("source") == runtime]
    if not documents or not all(readiness_hook_document(d, home) for d in documents):
        return readiness_fact("missing", "integration_missing")
    if runtime == "codex":
        for declaration in manifest["exactFiles"]:
            if declaration.get("id") != "codex-notify":
                continue
            _, path = resolve_target(home, declaration["relativePath"])
            current = read_snapshot(path, MAX_OWNED, "Codex completion adapter")
            if current["data"] != declaration["content"].encode():
                return readiness_fact("missing", "integration_missing")
        for declaration in manifest["guardedTextDocuments"]:
            _, path = resolve_target(home, declaration["relativePath"])
            current = read_snapshot(path, MAX_CONFIG, "Codex configuration")
            text = (current["data"] or b"").decode()
            merged, _ = merge_guarded_text(
                text, declaration, False, manifest["generationVersion"]
            )
            if text != merged:
                return readiness_fact("missing", "integration_missing")
    return readiness_fact("healthy", "integration_current")


def readiness_fingerprint(runtime, manifest, home, directory, helper, executable):
    names = {
        "claude": (".claude/settings.json", ".claude/settings.local.json"),
        "codex": (".codex/config.toml", ".codex/hooks.json"),
        "antigravity": (".gemini/settings.json",),
        "opencode": (),
        "shoggoth": (),
        "droid": (".factory/settings.json",),
        "cursor": (".cursor/hooks.json",),
        "amp": (),
    }[runtime]
    paths = {helper, executable}
    paths.update(os.path.join(home, name) for name in names)
    declarations = [d for d in manifest["hookDocuments"] if d.get("source") == runtime]
    if runtime == "codex":
        declarations += manifest["guardedTextDocuments"]
        declarations += [
            d for d in manifest["exactFiles"] if d.get("id") == "codex-notify"
        ]
    if runtime in ("opencode", "shoggoth", "amp"):
        declarations += [d for d in manifest["exactFiles"] if d.get("id") == runtime]
    paths.update(os.path.join(home, d["relativePath"]) for d in declarations)
    if runtime == "antigravity":
        agent_home = os.environ.get("AGENT_DO_HOME", os.path.join(home, ".agent-do"))
        paths.update(
            (
                os.path.join(agent_home, "install-path"),
                os.path.join(
                    agent_home, "hooks/antigravity/agent-do-antigravity-hook.py"
                ),
                os.path.join(home, ".gemini/antigravity-cli/settings.json"),
                os.path.expanduser(
                    os.environ.get("AGENT_DO_ANTIGRAVITY_HOOKS_JSON")
                    or os.path.join(home, ".gemini/config/hooks.json")
                ),
            )
        )
    cursor = directory
    for _ in range(64):
        paths.update(os.path.join(cursor, name) for name in names)
        parent = os.path.dirname(cursor)
        if parent == cursor:
            break
        cursor = parent
    facts = []
    for path in sorted(paths):
        try:
            info = os.stat(path)
            facts.append(
                (path, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)
            )
        except OSError:
            facts.append((path, None))
    return facts


def readiness_snapshot(request, home):
    manifest = request["manifest"]
    generation, _, helper, documents, _, _ = validate_manifest(manifest, home)
    directory = request.get("directory") or home
    if (
        not isinstance(directory, str)
        or not os.path.isabs(directory)
        or not os.path.isdir(directory)
    ):
        fail("invalid-directory", "Choose an existing project on this execution host")
    if len(directory.encode()) > 4096 or any(ord(c) < 32 for c in directory):
        fail("invalid-directory", "The readiness project path is invalid")
    _, helper_path = resolve_target(home, helper["relativePath"])
    deadline = time.monotonic() + min(16, request["budgetMs"] / 1000)
    rows = []
    for capability in manifest.get("nativeCapabilities", []):
        runtime, executable = capability["runtime"], capability["executable"]
        if (runtime, executable) not in (
            ("claude", "claude"),
            ("codex", "codex"),
            ("antigravity", "agy"),
            ("opencode", "opencode"),
            ("shoggoth", "holy-shoggoth"),
            ("droid", "droid"),
            ("cursor", "cursor-agent"),
            ("amp", "amp"),
        ):
            continue
        path = request.get("readinessExecutables", {}).get(executable, "")
        before = readiness_fingerprint(
            runtime, manifest, home, directory, helper_path, path
        )
        saved = read_snapshot(helper_path, MAX_OWNED, "Holy helper")
        helper_fact = readiness_fact("missing", "helper_missing")
        if saved["exists"]:
            helper_fact = (
                readiness_fact("healthy", "helper_current")
                if (
                    saved["data"] == helper["content"].encode()
                    and saved["mode"] & 0o100
                )
                else readiness_fact("stale", "helper_mismatch")
            )
        row = {
            "runtime": runtime,
            "executable": "",
            "version": "",
            "expectedVersion": capability["release"],
            "helperGeneration": generation,
            "helper": helper_fact,
            "binary": readiness_fact("missing", "executable_missing"),
            "authentication": readiness_fact("unavailable", "auth_unverified"),
            "integration": readiness_fact("unavailable", "integration_missing"),
            "hooks": readiness_fact("unavailable", "hooks_unverified"),
            "capabilities": readiness_fact("unsupported", "events_unsupported"),
            "unavailableEvents": capability.get("unavailable", []),
        }
        rows.append(row)
        try:
            try:
                row["integration"] = readiness_integration(
                    runtime, manifest, home, directory, deadline
                )
            except (Blocked, OSError, ValueError):
                row["integration"] = readiness_fact(
                    "unavailable", "integration_missing"
                )
            if runtime == "shoggoth":
                row["authentication"] = readiness_fact(
                    "unavailable", "backend_auth_unverified"
                )
                row["hooks"] = readiness_fact("unavailable", "native_events_unverified")
                row["capabilities"] = readiness_fact(
                    "unavailable", "native_events_unverified"
                )
            if runtime == "antigravity":
                row["hooks"] = (
                    readiness_fact("healthy", "hooks_configured")
                    if row["integration"]["state"] == "healthy"
                    else row["integration"]
                )
            if runtime in ("opencode", "droid", "cursor", "amp"):
                row["hooks"] = {
                    "integration_current": readiness_fact(
                        "healthy", "hooks_configured"
                    ),
                    "integration_missing": readiness_fact("missing", "hooks_missing"),
                }.get(row["integration"]["code"], row["integration"])
            if (
                not isinstance(path, str)
                or not os.path.isabs(path)
                or not os.path.isfile(path)
                or not os.access(path, os.X_OK)
            ):
                continue
            row["executable"] = path
            if runtime == "shoggoth":
                help_result = readiness_run(
                    [path, "--help"], directory, min(deadline, time.monotonic() + 3)
                )
                if (
                    help_result
                    and help_result[0] == 0
                    and b"holy-shoggoth" in help_result[1]
                    and b"--session" in help_result[1]
                ):
                    row["version"] = capability["release"]
                    row["binary"] = readiness_fact("healthy", "cli_help_verified")
                else:
                    row["binary"] = readiness_fact("unavailable", "version_unverified")
                continue
            version_result = readiness_run(
                [path, "--version"], directory, min(deadline, time.monotonic() + 3)
            )
            pattern = (
                rb"\b([0-9]{4}-[0-9]{2}-[0-9]{2})\b"
                if runtime == "amp"
                else rb"(?:\b|v)([0-9]+\.[0-9]+\.[0-9]+)\b"
            )
            match = (
                re.search(pattern, version_result[1])
                if version_result and version_result[0] == 0
                else None
            )
            if not match:
                row["binary"] = readiness_fact("unavailable", "version_unverified")
                continue
            row["version"] = match[1].decode()
            row["binary"] = readiness_fact("healthy", "executable_current")
            if runtime == "opencode" and int(row["version"].split(".")[0]) < 2:
                # Version 1 has neither this plugin API nor a private server.
                row["binary"] = readiness_fact("unsupported", "version_unsupported")
                row["capabilities"] = readiness_fact(
                    "unsupported", "events_unsupported"
                )
                continue
            if row["version"] != capability["release"]:
                row["capabilities"] = readiness_fact("stale", "release_unverified")
            elif not row["unavailableEvents"]:
                row["capabilities"] = readiness_fact("healthy", "events_supported")
            if row["integration"]["code"] == "config_override":
                row["hooks"] = readiness_fact("unavailable", "config_override")
                continue
            if runtime == "codex":
                auth = readiness_run(
                    [path, "login", "status"],
                    directory,
                    min(deadline, time.monotonic() + 3),
                )
                if auth:
                    if auth[0] == 0:
                        row["authentication"] = readiness_fact(
                            "healthy", "auth_present"
                        )
                    elif b"not logged in" in auth[1].lower():
                        row["authentication"] = readiness_fact(
                            "missing", "auth_required"
                        )
                doc = next((d for d in documents if d.get("source") == "codex"), None)
                if doc:
                    listing = readiness_run(
                        [
                            path,
                            "-c",
                            "check_for_update_on_startup=false",
                            "app-server",
                            "--listen",
                            "stdio://",
                        ],
                        directory,
                        min(deadline, time.monotonic() + 5),
                        rpc=True,
                    )
                    row["hooks"] = readiness_codex_hooks(
                        listing, doc["desiredRoot"], directory
                    )
            elif runtime == "claude":
                auth = readiness_run(
                    [path, "auth", "status", "--json"],
                    directory,
                    min(deadline, time.monotonic() + 3),
                )
                try:
                    logged_in = json.loads(auth[1]).get("loggedIn") if auth else None
                    if type(logged_in) is bool and (auth[0] == 0 or logged_in is False):
                        row["authentication"] = (
                            readiness_fact("healthy", "auth_present")
                            if logged_in
                            else readiness_fact("missing", "auth_required")
                        )
                except (ValueError, AttributeError):
                    pass
                doc = next((d for d in documents if d.get("source") == "claude"), None)
                if doc:
                    try:
                        configured = readiness_hook_document(doc, home)
                        # Managed policy, session settings and native hook review are
                        # not observable through a file installation check. Do not
                        # invent an effective policy merge or promote it to healthy.
                        row["hooks"] = (
                            readiness_fact("unavailable", "hooks_native_review")
                            if configured
                            else readiness_fact("missing", "hooks_missing")
                        )
                    except (Blocked, OSError, ValueError, TypeError):
                        row["hooks"] = readiness_fact("unavailable", "hooks_unverified")
            elif runtime in ("droid", "cursor", "amp"):
                row["authentication"] = readiness_native_auth(
                    runtime, path, directory, deadline
                )
            elif runtime == "opencode":
                # A private server keeps this check from starting the shared
                # background service. Names and labels in the list are discarded.
                auth = readiness_run(
                    [path, "auth", "list", "--standalone", "--format", "json"],
                    directory,
                    min(deadline, time.monotonic() + 6),
                )
                try:
                    integrations = (
                        json.loads(auth[1]) if auth and auth[0] == 0 else None
                    )
                    if isinstance(integrations, list):
                        row["authentication"] = (
                            readiness_fact("healthy", "auth_present")
                            if any(item.get("connections") for item in integrations)
                            else readiness_fact("missing", "auth_required")
                        )
                except (ValueError, AttributeError):
                    pass
            else:
                # The existing native launch check uses models for account readiness.
                # Discard the body; a missing quota never changes launch readiness.
                environment = dict(os.environ)
                if sys.platform == "darwin":
                    for key in ("SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY"):
                        environment.pop(key, None)
                auth_deadline = min(deadline, time.monotonic() + 3)
                auth = readiness_run(
                    [path, "models"], directory, auth_deadline, environment
                )
                if (
                    auth
                    and auth[0] != 0
                    and sys.platform == "darwin"
                    and not os.environ.get("TMUX")
                ):
                    auth = readiness_agy_tmux(
                        path,
                        directory,
                        auth_deadline,
                        environment,
                        home,
                        request.get("readinessSocket", "holy"),
                    )
                if auth and auth[0] == 0:
                    row["authentication"] = readiness_fact("healthy", "auth_present")
        finally:
            if (
                row["version"] != capability["release"]
                and row["hooks"]["state"] == "healthy"
            ):
                row["hooks"] = readiness_fact("stale", "release_unverified")
            if before != readiness_fingerprint(
                runtime, manifest, home, directory, helper_path, path
            ):
                for key in (
                    "binary",
                    "helper",
                    "integration",
                    "hooks",
                    "authentication",
                ):
                    row[key] = readiness_fact("stale", "config_changed")
    return {
        "protocolVersion": 1,
        "generation": generation,
        "directory": directory,
        "runtimes": rows,
    }


def readiness_native_auth(runtime, path, directory, deadline):
    """Read native account status only. Never start inference or retain identity."""
    if runtime == "amp" and os.environ.get("AMP_API_KEY", "").strip():
        return readiness_fact("healthy", "auth_present")
    arguments = {
        "droid": ["doctor", "--checks", "auth", "--json"],
        "cursor": ["status"],
        "amp": ["account", "list"],
    }[runtime]
    result = readiness_run(
        [path, *arguments], directory, min(deadline, time.monotonic() + 5)
    )
    unknown = readiness_fact("unavailable", "auth_unverified")
    if result is None:
        return unknown
    code, output = result
    if runtime == "droid":
        try:
            payload = json.loads(output)
            results = payload.get("results")
            if not isinstance(results, list):
                return unknown
            checks = [
                row.get("status")
                for row in results
                if isinstance(row, dict) and row.get("id") == "auth.verify"
            ]
            if checks == ["pass"] and code == 0:
                return readiness_fact("healthy", "auth_present")
            if len(checks) == 1 and checks[0] in ("warn", "fail"):
                return readiness_fact("missing", "auth_required")
        except (ValueError, AttributeError):
            pass
        return unknown
    text = re.sub(
        r"\x1b\[[0-?]*[ -/]*[@-~]", "", output.decode("utf-8", errors="replace")
    )
    if runtime == "cursor":
        if re.search(r"\bnot logged in\b", text, re.IGNORECASE):
            return readiness_fact("missing", "auth_required")
        if code == 0 and re.search(
            r"\b(?:logged in as|authenticated as)\s+\S+", text, re.IGNORECASE
        ):
            return readiness_fact("healthy", "auth_present")
    elif code == 0:
        if re.search(
            r"^\s*\*\s+[^\s@]+@[^\s@]+\s+\([^()\s]+\)\s*$", text, re.MULTILINE
        ):
            return readiness_fact("healthy", "auth_present")
        if not text.strip() or re.search(
            r"\bno accounts?\b|\bnot logged in\b", text, re.IGNORECASE
        ):
            return readiness_fact("missing", "auth_required")
    return unknown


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
        if (
            not isinstance(request["payloadDigest"], str)
            or len(request["payloadDigest"]) != 64
        ):
            raise ValueError()
        if type(request["budgetMs"]) is not int or request["budgetMs"] <= 0:
            raise ValueError()
    except (KeyError, ValueError, TypeError, AttributeError):
        fail("invalid-operation", "The bridge operation identity is invalid")
    if request.get("readiness") is True:
        if action != "inspect":
            fail("invalid-request", "Readiness cannot mutate configuration")
        sys.stdout.write(
            json.dumps(readiness_snapshot(request, home), separators=(",", ":")) + "\n"
        )
        raise SystemExit(0)
    transaction_lock, transaction_path = lock_transaction(home, request["budgetMs"])
    record = load_transaction(transaction_path, home)
    if record and record["operation_id"] == request["operationID"]:
        if record["digest"] != request["payloadDigest"]:
            fail(
                "operation-conflict",
                "A bridge operation identity was reused with different content",
            )
        active_record = record
        if record["state"] == "prepared":
            if not request.get("reconcile"):
                fail(
                    "pending-transaction",
                    "An interrupted bridge transaction requires reconciliation",
                )
            record = recover_transaction(record)
        emit_transaction(record)
        raise SystemExit(0)
    if record and record["state"] == "prepared":
        fail(
            "pending-transaction",
            "Another interrupted bridge transaction requires reconciliation before setup can continue",
        )
    generation, lifecycles, helper, documents, guarded_documents, exact_files = (
        validate_manifest(request.get("manifest"), home)
    )
    selected_runtime = request["manifest"].get("selectedRuntime")
    if (
        selected_runtime == "amp"
        and os.environ.get("XDG_CONFIG_HOME")
        and os.path.realpath(os.environ["XDG_CONFIG_HOME"])
        != os.path.join(home, ".config")
    ):
        fail(
            "custom-config",
            "Custom CLI configuration requires native review; the default configuration was not changed",
        )
    if selected_runtime in ("claude", "codex", "opencode"):
        variable, default = (
            ("CODEX_HOME", ".codex")
            if selected_runtime == "codex"
            else ("CLAUDE_CONFIG_DIR", ".claude")
        )
        if (
            opencode_config_override(home)
            if selected_runtime == "opencode"
            else (
                os.environ.get(variable)
                and os.path.realpath(os.environ[variable])
                != os.path.join(home, default)
            )
        ):
            fail(
                "custom-config",
                "Custom CLI configuration requires native review; the default configuration was not changed",
            )

    helper_relative = helper.get("relativePath")
    helper_content = helper.get("content")
    helper_mode = helper.get("mode")
    helper_marker = helper.get("ownershipMarkerPrefix")
    if (
        helper_relative != ".local/share/holy-ghostty/agent-state-hook.sh"
        or not isinstance(helper_content, str)
        or helper_mode != 0o700
        or not isinstance(helper_marker, str)
    ):
        fail("invalid-manifest", "The Holy helper declaration is invalid")
    helper_logical_path, helper_path = resolve_target(home, helper_relative)
    if len(helper_content.encode("utf-8")) > MAX_OWNED:
        fail("invalid-manifest", "The Holy helper is too large")

    targets = {}
    helper_snapshot = read_snapshot(helper_path, MAX_OWNED, "Holy helper")
    targets[helper_path] = helper_snapshot
    if helper_snapshot["exists"]:
        helper_existing = helper_snapshot["data"].decode("utf-8", errors="strict")
        if not owned_generated(
            helper_existing, helper_content, helper_marker, generation, 1
        ):
            fail(
                "foreign-helper", "Holy's remote helper path contains a different file"
            )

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
        removed = merge_hook_document(
            existing, desired, helper_logical_path, source, lifecycles, True
        )
        merged = (
            removed
            if action == "remove"
            else merge_hook_document(
                existing, desired, helper_logical_path, source, lifecycles, False
            )
        )
        document_data = (
            None
            if action == "remove" and not snapshot["exists"] and not merged
            else canonical_json(merged)
        )
        prepared_documents.append(
            (target, document_data, 0o600, existing == merged, existing != removed)
        )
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
        merged, owned = merge_guarded_text(
            existing, document, action == "remove", generation
        )
        data = None if action == "remove" and not merged else merged.encode("utf-8")
        prepared_guarded.append((target, data, 0o600, existing == merged, owned))

    prepared_files = []
    owned_modes = {}
    for exact_file in exact_files:
        if not isinstance(exact_file, dict):
            fail("invalid-manifest", "An exact-file declaration is invalid")
        relative = exact_file.get("relativePath")
        content = exact_file.get("content")
        mode = exact_file.get("mode")
        marker = exact_file.get("ownershipMarkerPrefix")
        marker_line = exact_file.get("ownershipMarkerLine")
        accept_prior = exact_file.get("acceptPriorGeneration")
        if (
            not isinstance(content, str)
            or mode not in (0o600, 0o700)
            or not isinstance(marker, str)
            or marker_line not in (0, 1)
            or not isinstance(accept_prior, bool)
        ):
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
            alternate = alternate_helper_path(helper_logical_path)
            alternate_owned = (
                relative
                in (
                    ".config/opencode/plugins/holy-agent-state.ts",
                    ".config/amp/plugins/holy-agent-state.ts",
                )
                and alternate
                and existing == content.replace(helper_logical_path, alternate)
            )
            if not alternate_owned and not recognized(
                existing, content, marker, generation, marker_line
            ):
                fail(
                    "foreign-adapter",
                    "A generated adapter path contains a different file",
                )
        if relative == ".local/share/holy-ghostty/antigravity-state-hook.py":
            owned_modes[target] = mode
        exact = snapshot["exists"] and snapshot["data"] == encoded
        if target in owned_modes:
            exact = exact and snapshot["mode"] == mode
        prepared_files.append((target, encoded, mode, exact))

    helper_exact = helper_snapshot["exists"] and helper_snapshot[
        "data"
    ] == helper_content.encode("utf-8")
    documents_exact = all(item[3] for item in prepared_documents)
    guarded_exact = all(item[3] for item in prepared_guarded)
    files_exact = all(item[3] for item in prepared_files)
    present_count = (
        (0 if selected_runtime else int(helper_snapshot["exists"]))
        + sum(int(item[4]) for item in prepared_documents)
        + sum(int(item[4]) for item in prepared_guarded)
        + sum(int(targets[item[0]]["exists"]) for item in prepared_files)
    )
    total_count = (
        1 + len(prepared_documents) + len(prepared_guarded) + len(prepared_files)
    )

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
                emit(
                    False,
                    "blocked",
                    "The original bridge result cannot be proved from the current files",
                )
                raise SystemExit(0)
        emit(True, state, manual_trust=manual_trust if state == "installed" else [])
        raise SystemExit(0)

    changes = []
    if action == "install":
        changes.append((helper_path, helper_content.encode("utf-8"), helper_mode))
        changes.extend(
            (path, data, mode) for path, data, mode, _, _ in prepared_documents
        )
        changes.extend(
            (path, data, mode) for path, data, mode, _, _ in prepared_guarded
        )
        changes.extend((path, data, mode) for path, data, mode, _ in prepared_files)
    else:
        changes.extend(
            (path, data, mode) for path, data, mode, _, _ in prepared_documents
        )
        changes.extend(
            (path, data, mode) for path, data, mode, _, _ in prepared_guarded
        )
        changes.extend((path, None, mode) for path, _, mode, _ in prepared_files)
        if not selected_runtime:
            changes.append((helper_path, None, helper_mode))

    planned_result = {
        "protocolVersion": PROTOCOL,
        "ok": True,
        "state": "installed" if action == "install" else "not-installed",
        "manualTrust": sorted(set(manual_trust if action == "install" else [])),
        "outcome": "applied",
    }
    apply_transaction(changes, targets, owned_modes)
    emit(
        True,
        "installed" if action == "install" else "not-installed",
        manual_trust=manual_trust if action == "install" else [],
    )
except Blocked as error:
    emit(False, "blocked", error.message)
except SystemExit:
    raise
except Exception:
    emit(
        False,
        "blocked",
        "Remote setup failed before Holy could verify a complete result",
    )
finally:
    if transaction_lock is not None:
        os.close(transaction_lock)
