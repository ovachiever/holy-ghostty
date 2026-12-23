"""Read-only exact recovery confirmation on the execution host.

Uses the existing native hook admission and process-incarnation contract.
No history search, transcript, terminal capture, or input injection.
"""
import json
import hashlib
import re
import subprocess
import sys
import uuid

RESTORE_FACTS = ("session_name", "session_id", "session_created", "window_active", "pane_active",
                 "pane_id", "pane_pid", "pane_tty", "pane_dead", "pane_current_path", "pid", "start_time", "socket_path",
                 "@holy_runtime", "@holy_agent_state_owner_v1", "@holy_hook_owner_v1",
                 "@holy_harness_metadata_v1", "@holy_restore_attempt_v1", "@holy_restore_exit_v1")

REKEY_FACTS = RESTORE_FACTS + ("@holy_agent_state_v1", "@holy_harness_identity_v1", "session_windows", "window_panes")


def restore_native_processes(facts, command=None):
    # hook_processes is an ancestry reader, not a machine-wide process census.
    # Start at the recorded native producer, never this recovery helper.
    owner = facts.get(HOOK_OWNER, "")
    fields = owner.split("|")
    if len(fields) != 8 or not fields[5].isdigit() or not 1 < int(fields[5]) <= 2147483647:
        return {}
    try:
        return hook_processes(command, pid=int(fields[5]), previous_owner=owner)
    except Exception as error:
        raise ValueError("Native process evidence could not be read.") from error


def restore_live_facts(prefix, target, command):
    """One pane only: a session name must never silently choose a different pane."""
    panes = command(prefix + ["list-panes", "-s", "-t", target, "-F", "#{pane_id}"]).splitlines()
    if len(panes) != 1 or not re.fullmatch(r"%[0-9]+", panes[0]):
        raise ValueError("Recovery requires exactly one live pane in this session.")
    args = list(prefix)
    for index, field in enumerate(REKEY_FACTS):
        if index:
            args += [";"]
        args += ["display-message", "-p", "-t", panes[0], "#{" + field + "}"]
    values = command(args).splitlines()
    if len(values) != len(REKEY_FACTS):
        raise ValueError("The live pane supplied malformed recovery evidence.")
    facts = dict(zip(REKEY_FACTS, values))
    if (target.startswith("=") and facts["session_name"] != target[1:].rstrip(":")) or (
            target.startswith("$") and facts["session_id"] != target.rstrip(":")):
        raise ValueError("The recovery session changed during inspection.")
    return facts


def restore_live_identity(facts, rows):
    """Current native process evidence, using the same owner validator as hooks."""
    metadata = hook_decode_metadata(facts.get(HOOK_METADATA, ""))
    if not metadata or metadata.get("ended") is True or facts.get("pane_dead") != "0":
        raise ValueError("No current native conversation identity is available for this pane.")
    source, conversation, owner = (metadata.get(key, "") for key in ("source", "conversation", "owner"))
    runtime = {"claude": "claude", "codex": "codex", "gemini": "antigravity", "opencode": "opencode",
               "shoggoth": "shoggoth", "droid": "droid", "cursor": "cursor", "amp": "amp"}.get(source)
    if not runtime or not re.fullmatch(r"[A-Za-z0-9._-]{1,128}", conversation):
        raise ValueError("The live conversation identity is unsupported or malformed.")
    fields = owner.split("|")
    if owner != facts.get(HOOK_OWNER) or len(fields) != 8 or not fields[5].isdigit():
        raise ValueError("The conversation owner does not match the live pane.")
    pid = int(fields[5])
    if pid not in rows or hook_start_token(rows[pid]) != fields[6]:
        raise ValueError("The native process that reported this conversation is no longer present.")
    environment = {"TMUX": facts["socket_path"] + "," + facts["pid"] + ",0", "TMUX_PANE": facts["pane_id"]}
    if hook_binding(source, conversation, environment, facts, rows, pid, native=True) != owner:
        raise ValueError("The native process incarnation changed.")
    token = hashlib.sha256(json.dumps(facts, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    return {"live_runtime": runtime, "live_conversation": conversation, "rekey_token": token}


def restore_live_target(prefix, target, command=None):
    run = command or (lambda argv: subprocess.check_output(argv, text=True, stderr=subprocess.PIPE, timeout=4))
    try:
        before = restore_live_facts(prefix, target, run)
        value = restore_live_identity(before, restore_native_processes(before, command))
        if before != restore_live_facts(prefix, target, run):
            raise ValueError("The live conversation changed during inspection.")
        return value
    except (HookRefused, ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
        return {"identity_failure": str(error)}


def restore_tmux_source_word(value):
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


def restore_rekey(prefix, target, token, attempt, runtime, conversation, directory, bootstrap,
                  command=None, mutate=None, reconcile=False):
    """Compare-and-respawn in one tmux queue. Unknown outcomes are never retried."""
    restore_request(attempt, runtime, conversation, directory)
    if runtime == "shell" or not re.fullmatch(r"[a-f0-9]{64}", token) or not bootstrap.strip():
        raise ValueError("Invalid re-key request.")
    run = command or (lambda argv, input_data=None: subprocess.check_output(
        argv, input=input_data, stderr=subprocess.PIPE, timeout=4).decode("utf-8"))
    before = restore_live_facts(prefix, target, run)
    if before.get("@holy_restore_attempt_v1") == attempt:
        return {"status": "applied", "reason": "This re-key attempt was already dispatched; check native confirmation."}
    if reconcile:
        return {"status": "unknown", "reason": "No receipt proves the re-key outcome. The pane will not be replaced again."}
    try:
        identity = restore_live_identity(before, restore_native_processes(before, command))
    except (HookRefused, ValueError) as error:
        return {"status": "not_applied", "reason": str(error)}
    if identity["rekey_token"] != token or (identity["live_runtime"] == runtime and identity["live_conversation"] == conversation):
        return {"status": "not_applied", "reason": "The live conversation changed after confirmation. Refresh before re-keying."}
    if before != restore_live_facts(prefix, target, run):
        return {"status": "not_applied", "reason": "The live pane changed during the re-key check."}
    # Values pass hook_equal's closed alphabet before entering a tmux format.
    guard_fields = ("pid", "start_time", "session_created", "pane_id", "pane_pid", "pane_dead", "session_windows", "window_panes",
                    "@holy_runtime", HOOK_OWNER, HOOK_METADATA, "@holy_restore_attempt_v1",
                    "@holy_agent_state_v1", "@holy_harness_identity_v1")
    if not re.fullmatch(r"\$[0-9]+", before["session_id"]):
        raise ValueError("Invalid tmux session identity.")
    condition = hook_all(["#{==:#{session_id}," + before["session_id"] + "}"]
                         + [hook_equal(key, before[key]) for key in guard_fields])
    pane = before["pane_id"]
    # Mark dispatch before respawn, so a crash or command failure cannot authorize
    # a second kill. The persisted viewer attempt is the matching durable intent.
    action = "set-option -p -t " + pane + " @holy_restore_attempt_v1 " + hook_quote(attempt)
    action += " ; set-option -pu -t " + pane + " @holy_restore_exit_v1"
    # if-shell parses its action as another tmux source command. Encode this
    # layer too, so embedded newlines cannot lose Python indentation there.
    action += " ; " + " ".join(restore_tmux_source_word(part) for part in [
        "respawn-pane", "-k", "-t", pane, "-c", directory, bootstrap,
    ])
    action += " ; display-message -p " + hook_quote("rekey:" + attempt)
    source = " ".join(restore_tmux_source_word(part) for part in [
        "if-shell", "-F", "-t", pane, condition, action, "display-message -p rekey-refused",
    ]) + "\n"
    output = (mutate or run)(prefix + ["source-file", "-"], input_data=source.encode("utf-8"))
    if output.strip() == "rekey-refused":
        return {"status": "not_applied", "reason": "The pane changed before the guarded replacement. No process was stopped."}
    if output.strip() != "rekey:" + attempt:
        return {"status": "unknown", "reason": "The re-key queue did not confirm dispatch. Check the saved attempt; do not repeat it."}
    return {"status": "applied", "reason": "The re-key was dispatched; native conversation confirmation is required."}


def restore_request(attempt, runtime, conversation, directory):
    uuid.UUID(attempt)
    if runtime not in ("claude", "codex", "antigravity", "opencode", "shoggoth", "droid", "cursor", "amp", "shell"):
        raise ValueError("unsupported recovery runtime")
    if runtime != "shell" and not re.fullmatch(r"[A-Za-z0-9._-]{1,128}", conversation):
        raise ValueError("invalid recovery conversation")
    if runtime == "antigravity":
        uuid.UUID(conversation)
    if not directory.startswith("/") or any(ord(c) < 32 for c in directory):
        raise ValueError("invalid recovery directory")


def restore_verdict(facts, rows, attempt, runtime, conversation, directory):
    restore_request(attempt, runtime, conversation, directory)
    def result(outcome, reason):
        evidence = {"outcome": outcome, "reason": reason, "attempt": attempt,
                    "runtime": runtime, "requested_conversation": conversation,
                    "pane_id": facts.get("pane_id", ""), "pane_pid": facts.get("pane_pid", "")}
        return evidence
    if facts.get("@holy_restore_attempt_v1") != attempt:
        return result("conflict", "The existing pane does not belong to this recovery attempt.")
    exit_value = facts.get("@holy_restore_exit_v1", "")
    if exit_value:
        fields = exit_value.split("|")
        if len(fields) != 2 or fields[0] != attempt or not fields[1].isdigit():
            return result("conflict", "The recovery exit receipt is inconsistent.")
        return result("rejected", "The requested provider exited with status " + fields[1] + "; the remaining shell is not a resumed conversation.")
    if facts.get("pane_dead") == "1":
        return result("rejected", "The recovery pane exited before confirmation.")
    if runtime == "shell":
        if facts.get("pane_current_path") != directory:
            return result("unconfirmed", "The intentional shell has not confirmed the requested directory.")
        return result("confirmed", "The intentional shell was created for this attempt.")
    source = {"claude": "claude", "codex": "codex", "antigravity": "gemini", "opencode": "opencode",
              "shoggoth": "shoggoth", "droid": "droid", "cursor": "cursor", "amp": "amp"}[runtime]
    try:
        metadata = hook_decode_metadata(facts.get(HOOK_METADATA, ""))
        if not metadata:
            return result("unconfirmed", "Waiting for native conversation evidence from this pane.")
        owner = metadata.get("owner", "")
        if owner != facts.get(HOOK_OWNER) or metadata.get("source") != source:
            return result("conflict", "The native evidence belongs to a different runtime or pane owner.")
        if metadata.get("conversation") != conversation:
            return result("rejected", "The provider reported a different native conversation.")
        if metadata.get("ended") is True:
            return result("rejected", "The native conversation ended before recovery was confirmed.")
        fields = owner.split("|")
        if len(fields) != 8 or not fields[5].isdigit() or not isinstance(metadata.get("observed_ms"), int):
            return result("unconfirmed", "Native process-incarnation evidence is malformed.")
        native_pid = int(fields[5])
        process = rows.get(native_pid)
        if process is None or hook_start_token(process) != fields[6]:
            return result("rejected", "The native process that published this evidence is no longer present.")
        environment = {"TMUX": facts["socket_path"] + "," + facts["pid"] + ",0", "TMUX_PANE": facts["pane_id"]}
        current = hook_binding(source, conversation, environment, facts, rows, native_pid, native=True)
        if current != owner:
            return result("conflict", "The native process incarnation changed.")
        if not metadata.get("cwd"):
            return result("unconfirmed", "Native hooks did not report a project directory for this runtime; conversation identity alone cannot confirm recovery.")
        if metadata.get("cwd") != directory:
            return result("unconfirmed", "The native conversation has not confirmed the requested project directory.")
        value = result("confirmed", "Native conversation, runtime, project and current pane/process incarnation confirmed.")
        value.update(conversation=conversation, source=source, owner=owner, native_pid=str(native_pid),
                     native_start=fields[6], directory=metadata["cwd"], observed_ms=str(metadata["observed_ms"]))
        return value
    except (HookRefused, KeyError, TypeError, ValueError):
        return result("unconfirmed", "Native ownership evidence is unavailable or inconsistent.")


def restore_observe(prefix, target, attempt, runtime, conversation, directory, command=None):
    restore_request(attempt, runtime, conversation, directory)
    def run(argv):
        if command is not None:
            return command(argv)
        return subprocess.check_output(argv, text=True, stderr=subprocess.PIPE, timeout=4)
    def read():
        # q: preserves tab/newline boundaries. Split each field by a separate
        # display command, as the existing producer does for owner pipes.
        pane = run(prefix + ["display-message", "-p", "-t", target, "#{pane_id}"]).strip()
        if not re.fullmatch(r"%[0-9]+", pane):
            raise ValueError("pane unavailable")
        args = list(prefix)
        for index, field in enumerate(RESTORE_FACTS):
            if index:
                args += [";"]
            args += ["display-message", "-p", "-t", pane, "#{" + field + "}"]
        values = run(args).splitlines()
        if len(values) != len(RESTORE_FACTS):
            raise ValueError("invalid pane facts")
        facts = dict(zip(RESTORE_FACTS, values))
        if target.startswith("=") and facts["session_name"] != target[1:].rstrip(":"):
            raise ValueError("session target changed")
        if target.startswith("$") and facts["session_id"] != target.rstrip(":"):
            raise ValueError("session target changed")
        return facts
    before = read()
    try:
        rows = {} if runtime == "shell" or before.get("@holy_restore_exit_v1") else restore_native_processes(before, command)
    except ValueError as error:
        return {"outcome": "unconfirmed", "reason": str(error)}
    result = restore_verdict(before, rows, attempt, runtime, conversation, directory)
    after = read()
    # Re-read after process inspection: a replacement pane, ended owner or
    # provider exit racing the probe cannot inherit a successful verdict.
    if before != after:
        return {"outcome": "unconfirmed", "reason": "Recovery evidence changed during confirmation."}
    return result


def restore_main():
    try:
        prefix = json.loads(sys.argv[1])
        if sys.argv[2] == "target":
            result = restore_live_target(prefix, sys.argv[3])
        elif sys.argv[2] == "rekey":
            result = restore_rekey(prefix, **json.loads(sys.argv[3]))
        else:
            result = restore_observe(prefix, *sys.argv[2:7])
    except (ValueError, OSError, subprocess.SubprocessError):
        result = {"outcome": "unconfirmed", "reason": "The execution host could not confirm the recovery target."}
    print(json.dumps(result, sort_keys=True))
