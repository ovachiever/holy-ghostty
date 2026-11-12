"""Typed detached creation. Invoked only through Operation's owned mutation lane."""
import shlex
import errno
import socket


def creation_payload(raw):
    try:
        value = decode(raw, limit=len(raw))
    except LinkError as error:
        raise LinkError("invalid_creation_payload", "admission") from error
    fields = {"runtime", "command", "initial_input", "directory", "title", "objective", "task_title", "task_source",
              "transport_target", "note", "note_stamp", "journal_timeout_ms", "environment"}
    if not isinstance(value, dict) or set(value) != fields or any(
            not isinstance(value[key], str) or "\x00" in value[key] for key in fields - {"environment"}):
        raise LinkError("invalid_creation_payload", "admission")
    if value["runtime"] not in ("shell", "claude", "codex", "opencode") or \
            not value["journal_timeout_ms"].isdecimal() or not 0 < int(value["journal_timeout_ms"]) <= (1 << 31) - 1:
        raise LinkError("invalid_creation_payload", "admission")
    if value["directory"] and not os.path.isabs(value["directory"]):
        raise LinkError("invalid_directory", "admission")
    environment = value["environment"]
    if not isinstance(environment, dict) or any(not isinstance(key, str) or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key)
            or not isinstance(item, str) or "\x00" in item or key in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR", "HOLY_VIEWER_ID", "HOLY_HOST_STATE_DATABASE")
            or key.startswith("HOLY_CREATE_") or key == "HOLY_SESSION_RECORD_ID" for key, item in environment.items()):
        raise LinkError("invalid_creation_environment", "admission")
    if value["note_stamp"]:
        try:
            note = base64.b64decode(value["note"], validate=True).decode("utf-8", "strict")
            if not value["note_stamp"].isdecimal() or int(value["note_stamp"]) > (1 << 63) - 1 or len(note.encode()) > 4096 or "\x00" in note:
                raise ValueError()
        except (ValueError, UnicodeError):
            raise LinkError("invalid_metadata", "admission")
    elif value["note"]:
        raise LinkError("invalid_metadata", "admission")
    return value


def creation_script(operation, payload, operation_id, digest):
    """Runs inside the hosted pane. Transient cleanup cannot own this group."""
    args = operation.request["args"]
    tmux = shlex.quote(operation.collector.tmux)
    lines = ["set -e", tmux + ' set-option -pq -t "$TMUX_PANE" @holy_agent_state_owner_v1 holy']
    metadata = {"@holy_title": payload["title"], "@holy_runtime": payload["runtime"], "@holy_transport": "ssh",
                "@holy_transport_target": payload["transport_target"], "@holy_session_name": args["name"],
                "@holy_working_directory": payload["directory"], "@holy_objective": payload["objective"],
                "@holy_command": payload["command"], "@holy_task_title": payload["task_title"], "@holy_task_source": payload["task_source"]}
    if payload["note_stamp"]:
        metadata.update({"@holy_note_v1": payload["note"], "@holy_note_updated_at_v1": payload["note_stamp"]})
    for key, value in metadata.items():
        lines.append(tmux + ' set-option -q -t "$TMUX_PANE" ' + key + " " + shlex.quote(value))
    database = operation.collector.environment.get("HOLY_HOST_STATE_DATABASE", "")
    if database:
        lines.append(tmux + ' set-option -q -t "$TMUX_PANE" @holy_host_state_db_v1 ' + shlex.quote(database))
    journal = shlex.join([sys.executable, "-c", JOURNAL_PROGRAM + "\njournal_main()\n", "sync", database,
                          json.dumps([operation.collector.tmux]), str(int(payload["journal_timeout_ms"]) / 1000), ""])
    lines.append("if ! " + journal + " </dev/null; then " + tmux + ' set-option -q -t "$TMUX_PANE" @holy_create_journal_issue restore_failed; fi')
    if payload["initial_input"]:
        lines.append(tmux + ' send-keys -l -t "$TMUX_PANE" -- ' + shlex.quote(payload["initial_input"]))
    lines.append(tmux + ' set-option -q -t "$TMUX_PANE" @holy_create_ready ' + shlex.quote(operation_id))
    # Only the requested hosted program is a shell command. The control API
    # cannot run an arbitrary script outside the new pane.
    lines.append("set +e")
    if payload["command"]:
        lines.append(payload["command"])
        if payload["runtime"] == "claude":
            lines.append(tmux + ' if-shell -F -t "$TMUX_PANE" \'#{==:#{@holy_model_source},claude}\' '
                '"set-option -pu -t \'$TMUX_PANE\' @holy_model_label ; set-option -pu -t \'$TMUX_PANE\' @holy_model_source" 2>/dev/null || true')
    lines.append('exec "${SHELL:-/bin/zsh}" -l')
    return "sh -lc " + shlex.quote("; ".join(lines))


def creation_observation(operation, operation_id, digest):
    args = operation.request["args"]
    fields = ("session_id", "session_created", "session_name", "pid", "start_time", "socket_path", "uid",
              "HOLY_CREATE_OPERATION_ID", "HOLY_CREATE_DIGEST", "HOLY_CREATE_ID", "HOLY_SESSION_RECORD_ID",
              "@holy_create_ready", "@holy_create_journal_issue")
    decoder = TmuxDecoder()
    fmt = "\t".join("#{q:" + field + "}" for field in fields)
    raw = operation.command([operation.collector.tmux, "-N", "-L", args["socket"], "list-sessions", "-F", fmt])
    values = list(decoder.feed(raw.encode("utf-8"))); decoder.finish()
    if any(len(row) != len(fields) for row in values):
        raise LinkError("invalid_creation_observation", "reconciliation")
    matches = [dict(zip(fields, row)) for row in values if row[7] == operation_id or row[9] == args["creation_id"]]
    if not matches:
        raise LinkError("creation_not_found", "reconciliation")
    if len(matches) != 1:
        raise LinkError("ambiguous_creation", "reconciliation")
    row = matches[0]
    if row["HOLY_CREATE_OPERATION_ID"] != operation_id or row["HOLY_CREATE_DIGEST"] != digest \
            or row["HOLY_CREATE_ID"] != args["creation_id"] or row["HOLY_SESSION_RECORD_ID"] != args["holy_session_id"]:
        raise LinkError("conflict", "precondition")
    info = os.stat(row["socket_path"])
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid() or row["uid"] != args["uid"]:
        raise LinkError("identity_changed", "precondition")
    epoch = host_server_epoch(operation.collector.boot, row["pid"], row["start_time"], row["socket_path"], row["uid"], info)
    if row["@holy_create_ready"] != operation_id:
        return None
    return {"status": "applied", "socket": args["socket"], "server_epoch": epoch, "session_id": row["session_id"],
            "created": row["session_created"], "name": row["session_name"], "uid": row["uid"],
            "journal_issue": row["@holy_create_journal_issue"]}


def creation_socket_absent(operation):
    # tmux leaves its socket file behind on clean server exit. A filesystem
    # existence check alone would prevent explicit creation after that exit.
    # Only ENOENT/ECONNREFUSED permits starting a server for this new intent.
    path = os.path.join("/tmp", "tmux-" + str(os.getuid()), operation.request["args"]["socket"])
    try:
        info = os.lstat(path)
        if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid():
            return False
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
            probe.settimeout(max(.001, operation.deadline - time.monotonic()))
            probe.connect(path)
        return False
    except OSError as error:
        return error.errno in (errno.ENOENT, errno.ECONNREFUSED)


def host_session_create(operation, reconcile=False):
    args = operation.request["args"]
    if args["uid"] != str(os.getuid()) or args["host_boot_id"] != operation.collector.boot:
        raise LinkError("identity_changed", "precondition")
    # Size is the declared request size, streamed to the owned spool. Actual
    # allocation or OS argv exhaustion is an explicit failure, not a fleet cap.
    payload = creation_payload(operation.body.read())
    operation_id = args["original_operation_id"] if reconcile else operation.request["operation_id"]
    digest = operation.request["body_sha256"]
    should_create = False
    try:
        existing = creation_observation(operation, operation_id, digest)
        if existing is not None:
            return existing
    except LinkError as error:
        # A completed census without the creation marker proves it is not on
        # this server. For first creation only, a missing default -L socket
        # also permits new-session. An unreachable existing socket does not.
        missing_socket = not reconcile and error.code.startswith("tmux_exit_") and creation_socket_absent(operation)
        if reconcile or (error.code != "creation_not_found" and not missing_socket):
            raise LinkError("outcome_unknown", "reconciliation") from error
        should_create = True
    if should_create:
        directory = payload["directory"] or os.path.expanduser("~")
        if not os.path.isdir(directory):
            raise LinkError("directory_missing", "precondition")
        prefix = [operation.collector.tmux, "-L", args["socket"]]
        if args["socket"] == "holy":
            # This fixed config goes to the authenticated host, never a path
            # guessed on the viewing Mac. Existing servers keep their config.
            with tempfile.NamedTemporaryFile(mode="w", prefix="holy-create-config-", encoding="utf-8") as config:
                config.write(CREATE_MANAGED_CONFIG); config.flush()
                creation_dispatch(operation, prefix + ["-f", config.name], payload, operation_id, digest, directory)
        else:
            creation_dispatch(operation, prefix, payload, operation_id, digest, directory)
    while True:
        result = creation_observation(operation, operation_id, digest)
        if result is not None:
            return result
        if operation.cancel.wait(.02) or time.monotonic() >= operation.deadline:
            raise LinkError("outcome_unknown", "reconciliation")


def tmux_source_word(value):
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


def creation_dispatch(operation, prefix, payload, operation_id, digest, directory):
    args = operation.request["args"]
    argv = ["new-session", "-d", "-P", "-F", "#{session_id}", "-s", args["name"], "-c", directory]
    environment = dict(payload["environment"])
    environment.update(HOLY_CREATE_OPERATION_ID=operation_id, HOLY_CREATE_DIGEST=digest,
                       HOLY_CREATE_ID=args["creation_id"], HOLY_SESSION_RECORD_ID=args["holy_session_id"])
    for key in ("DIRENV_DIR", "DIRENV_DIFF", "DIRENV_FILE", "DIRENV_LAYOUT", "DIRENV_WATCHES"):
        environment[key] = ""
    for key, value in sorted(environment.items()):
        argv += ["-e", key + "=" + value]
    argv.append(creation_script(operation, payload, operation_id, digest))
    # tmux's command message is only ~16 KiB, including all arguments. The
    # journal plus an ordinary Board brief can exceed it. Stream the same
    # literal new-session command through tmux's native stdin source reader;
    # it is not a shell command, a truncation, or a second creation attempt.
    # start-server allows this one admitted creation on an absent socket.
    # On an existing server it is a no-op, preserving every hosted session.
    # The stream is tmux configuration syntax, not shell syntax. Inside a
    # quoted word that spans lines tmux drops each continuation line's leading
    # whitespace, which unindents the journal program and any indented brief.
    # Every word therefore travels on one line with tmux's own escapes.
    operation.command(prefix + ["start-server", ";", "source-file", "-"], mutation=True,
                      input_data=(" ".join(tmux_source_word(word) for word in argv) + "\n").encode("utf-8"))
