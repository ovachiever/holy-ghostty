"""Viewer-owned complete roster registers. Never operates on tmux or transcripts.

Each viewer replaces only its own document, including an empty tombstone on
Clear. Host receipt time supplies the lease clock. Expiry is uncertainty, never
proof of detachment. A reconnect republishes all rows, even hibernated ones.
"""
import contextlib
import fcntl
import json
import os
from pathlib import Path
import stat
import time
import uuid

ROSTER_LEASE_MS = 45000


def roster_validate(document):
    if not isinstance(document, dict) or set(document) != {"schema", "viewer_instance_id", "viewer_host_label", "revision", "rows"}:
        raise ValueError("invalid_roster_document")
    if document["schema"] != "holy-roster-membership/1":
        raise ValueError("unsupported_roster_schema")
    uuid.UUID(document["viewer_instance_id"])
    if not isinstance(document["viewer_host_label"], str) or not document["viewer_host_label"] or len(document["viewer_host_label"]) > 256:
        raise ValueError("invalid_viewer_label")
    if type(document["revision"]) is not int or document["revision"] <= 0 or not isinstance(document["rows"], list):
        raise ValueError("invalid_roster_revision")
    seen = set()
    for row in document["rows"]:
        if not isinstance(row, dict) or set(row) != {"session_uuid", "tmux_socket", "tmux_session_name", "runtime", "title", "note", "is_lead", "today_pinned"}:
            raise ValueError("invalid_roster_row")
        uuid.UUID(row["session_uuid"])
        for field in ("tmux_socket", "tmux_session_name", "runtime", "title", "note"):
            if not isinstance(row[field], str) or "\0" in row[field]:
                raise ValueError("invalid_roster_text")
        if not row["tmux_socket"] or not row["tmux_session_name"]:
            raise ValueError("missing_roster_target")
        if type(row["is_lead"]) is not bool or type(row["today_pinned"]) is not bool:
            raise ValueError("invalid_roster_flags")
        if row["session_uuid"] in seen:
            raise ValueError("duplicate_roster_row")
        seen.add(row["session_uuid"])
    return document


def roster_directory():
    return Path.home() / ".holy-host-link" / "roster"


def roster_read_file(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(descriptor) as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o600:
            raise ValueError("unsafe_roster_file")
        return json.load(stream)


def roster_replace(document, root=None, now_ms=None):
    document = roster_validate(document)
    root = Path(root) if root is not None else roster_directory()
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
        raise ValueError("unsafe_roster_directory")
    viewer = str(uuid.UUID(document["viewer_instance_id"]))
    target = root / (viewer + ".json")
    lock = os.open(root / (viewer + ".lock"), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock, "a") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        try:
            previous = roster_read_file(target)
        except FileNotFoundError:
            previous = None
        if previous and previous["revision"] >= document["revision"]:
            # A delayed retry must not revive removed rows or extend an old lease.
            return {"status": "superseded"}
        value = dict(document, updated_at_ms=now_ms if now_ms is not None else time.time_ns() // 1000000)
        temporary = root / (viewer + "." + uuid.uuid4().hex + ".pending")
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(descriptor, "w") as output:
            json.dump(value, output, ensure_ascii=False, separators=(",", ":"))
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, target)
    return {"status": "applied"}


def roster_read(root=None, now_ms=None):
    """Read-only: no mkdir, lock, expiry cleanup, or presence renewal."""
    root = Path(root) if root is not None else roster_directory()
    now_ms = time.time_ns() // 1000000 if now_ms is None else now_ms
    memberships, errors = [], []
    if not root.exists():
        return memberships, errors
    for path in sorted(root.glob("*.json")):
        try:
            document = roster_read_file(path)
            updated = document.pop("updated_at_ms")
            roster_validate(document)
            if type(updated) is not int:
                raise ValueError("invalid_roster_timestamp")
            fresh = 0 <= now_ms - updated <= ROSTER_LEASE_MS
            for row in document["rows"]:
                memberships.append(dict(row, viewer_instance_id=document["viewer_instance_id"],
                    viewer_host_label=document["viewer_host_label"], updated_at_ms=updated, fresh=fresh))
        except (OSError, ValueError, KeyError, TypeError) as error:
            errors.append(type(error).__name__ + ":" + path.name)
    return memberships, errors


def roster_reconcile(document, root=None):
    document = roster_validate(document)
    root = Path(root) if root is not None else roster_directory()
    try:
        current = roster_read_file(root / (str(uuid.UUID(document["viewer_instance_id"])) + ".json"))
    except FileNotFoundError:
        return {"status": "not_applied"}
    if current["revision"] > document["revision"]:
        return {"status": "superseded"}
    current.pop("updated_at_ms")
    if current == document:
        return {"status": "applied"}
    return {"status": "not_applied" if current["revision"] < document["revision"] else "unknown"}
