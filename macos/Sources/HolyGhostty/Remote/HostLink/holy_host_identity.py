"""One server-incarnation calculation for census, creation and attachment."""
import hashlib
import json


def host_server_epoch(boot, pid, started, path, uid, info):
    # tmux chmods its socket whenever its attached/unattached state changes.
    # ctime is therefore mutable during a single server lifetime. Birth time
    # (where available), device/inode, server PID/start and boot are stable.
    coordinates = [boot, pid, started, path, str(info.st_dev), str(info.st_ino),
                   str(getattr(info, "st_birthtime", 0)), uid]
    return hashlib.sha256(json.dumps(coordinates, ensure_ascii=False,
        separators=(",", ":"), allow_nan=False).encode("utf-8")).hexdigest()
