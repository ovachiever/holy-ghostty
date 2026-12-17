"""Foreground pane attachment only. No create, bootstrap, metadata or journal writes."""
import json
import os
import re
import shutil
import stat
import subprocess
import sys

# Bundled -c launches prepend this function. Direct development/test execution
# imports the same sibling module; no host installation or fallback transport.
if "host_server_epoch" not in globals():
    from holy_host_identity import host_server_epoch, host_socket_is_valid, host_socket_arguments


def attach():
    target = json.loads(sys.argv[1])
    if set(target) != {"socket", "server_epoch", "session_id", "created", "viewer_id"} or any(not isinstance(value, str) or "\x00" in value for value in target.values()):
        raise ValueError("invalid attachment identity")
    if not host_socket_is_valid(target["socket"]) or not re.fullmatch(r"\$[0-9]+", target["session_id"]) \
            or not target["created"].isdecimal() or not re.fullmatch(r"[a-f0-9]{64}", target["server_epoch"]) \
            or not re.fullmatch(r"[A-Fa-f0-9-]{36}", target["viewer_id"]):
        raise ValueError("invalid attachment identity")
    for key in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR"):
        os.environ.pop(key, None)
    binary = shutil.which("tmux")
    if not binary:
        raise ValueError("tmux is unavailable")
    # Pane SSH pins LC_ALL=C for diagnostics. Without -u, tmux replaces the
    # identity's tab separators (and non-ASCII socket paths) with underscores.
    prefix = [binary, "-u", "-N"] + host_socket_arguments(target["socket"])
    def read(fmt):
        return subprocess.check_output(prefix + ["display-message", "-p", "-t", target["session_id"] + ":", fmt],
            stderr=subprocess.PIPE, timeout=5).decode("utf-8").removesuffix("\n")
    values = read("#{pid}\t#{start_time}\t#{uid}\t#{session_id}\t#{session_created}\t#{socket_path}").split("\t", 5)
    if len(values) != 6 or not all(value.isdecimal() for value in values[:3] + values[4:5]) \
            or values[3] != target["session_id"] or values[4] != target["created"] or values[2] != str(os.getuid()) or not values[5]:
        raise ValueError("session identity changed")
    path = values[5]
    values = values[:5]
    info = os.stat(path)
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid():
        raise ValueError("socket identity changed")
    if sys.platform == "darwin":
        boot = subprocess.check_output(["/usr/sbin/sysctl", "-n", "kern.bootsessionuuid"], timeout=5).decode().strip()
    else:
        with open("/proc/sys/kernel/random/boot_id") as stream:
            boot = stream.read().strip()
    epoch = host_server_epoch(boot, values[0], values[1], path, values[2], info)
    if epoch != target["server_epoch"]:
        raise ValueError("server identity changed")
    condition = "1"
    for key, value in zip(("pid", "start_time", "uid", "session_id", "session_created"), values):
        condition = "#{&&:#{==:#{" + key + "}," + value + "}," + condition + "}"
    # Heal existing servers only after identity verification. Keep the same
    # queue-time identity guard so a replaced server is never configured.
    for option, value in (("window-size", "latest"), ("focus-events", "on")):
        try:
            subprocess.run(prefix + ["if-shell", "-F", "-t", target["session_id"] + ":", condition,
                "set-option -gq " + option + " " + value],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False)
        except (OSError, subprocess.TimeoutExpired):
            pass  # Optional configuration must not prevent a verified attachment.
    os.environ["HOLY_VIEWER_ID"] = target["viewer_id"]
    os.execv(binary, prefix + ["if-shell", "-F", "-t", target["session_id"] + ":", condition,
        "attach-session -t " + target["session_id"],
        "display-message -p HOLY_ATTACH_IDENTITY_CHANGED ; run-shell 'exit 1'"])


try:
    attach()
except Exception as error:
    print("HOLY_ATTACH_REFUSED: " + str(error), file=sys.stderr)
    if isinstance(error, subprocess.CalledProcessError) and error.stderr:
        # Same retained diagnostic budget as the control link. These identity
        # probes carry no register values or command/transcript bodies.
        print(error.stderr[:4096].decode("utf-8", errors="replace").strip(), file=sys.stderr)
    raise SystemExit(1)
