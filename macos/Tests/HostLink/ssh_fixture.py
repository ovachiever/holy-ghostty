"""Isolated sshd/tmux lab for P1. No production SSH config, key or socket is used.

Starts on loopback with generated keys, a private HOME and known_hosts. Receipts
and the ownership manifest stay in repo .dev. stdin EOF retires only this lab.
"""
import getpass
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[3]


def main():
    base = ROOT / ".dev/host-link-p1"
    base.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="ssh-lab-", dir=base))
    # A real Ghostty terminal needs its installed terminfo entry on the host.
    # Renderer tests supply the exact app bundle's database, copied into this
    # lab's private HOME. Native PTY tests use the system xterm-256color entry.
    if len(sys.argv) == 3 and sys.argv[1] == "--terminfo":
        shutil.copytree(sys.argv[2], folder / ".terminfo")
    elif len(sys.argv) != 1:
        raise ValueError("usage: ssh_fixture.py [--terminfo directory]")
    # App-hosted tests inherit launchd's PATH. Resolve the lab dependency
    # independently of a developer's interactive-shell PATH.
    tmux = shutil.which("tmux", path=os.environ.get("PATH", "") + ":/opt/homebrew/bin:/usr/local/bin")
    if not tmux:
        raise RuntimeError("tmux is required")
    namespace = "holy-p1-ssh-" + uuid.uuid4().hex[:12]
    route = "holy-p1-lab-" + uuid.uuid4().hex[:12]
    for name in ("host", "client"):
        subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(folder / name)], check=True)
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    (folder / "authorized_keys").write_bytes((folder / "client.pub").read_bytes())
    os.chmod(folder / "authorized_keys", 0o600)
    (folder / "known_hosts").write_text("[127.0.0.1]:%d %s" % (port, (folder / "host.pub").read_text()))
    (folder / "wrong_known_hosts").write_text("[127.0.0.1]:%d %s" % (port, (folder / "client.pub").read_text()))
    (folder / ".zprofile").write_text("export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\n")
    config = folder / "sshd_config"
    config.write_text("\n".join([
        "Port " + str(port), "ListenAddress 127.0.0.1", "HostKey " + str(folder / "host"),
        "PidFile " + str(folder / "sshd.pid"), "AuthorizedKeysFile " + str(folder / "authorized_keys"),
        "StrictModes yes", "PasswordAuthentication no", "KbdInteractiveAuthentication no", "UsePAM no",
        "AuthenticationMethods publickey", "PermitRootLogin no", "PermitUserRC no", "AllowUsers " + getpass.getuser(),
        "AllowTcpForwarding no", "AllowAgentForwarding no", "X11Forwarding no", "MaxSessions " + str(int(os.environ.get("HOLY_TEST_SSH_MAX_SESSIONS", "1"))),
        "LogLevel VERBOSE", "SetEnv " + " ".join(json.dumps(key + "=" + str(value)) for key, value in {
            "HOME": folder, "ZDOTDIR": folder, "CFFIXED_USER_HOME": folder,
            "XDG_STATE_HOME": folder / ".local/state", "XDG_CONFIG_HOME": folder / ".config",
            "XDG_CACHE_HOME": folder / ".cache", "AGENT_DO_HOME": folder / ".agent-do",
            "HOLY_HOST_STATE_DATABASE": folder / "host.sqlite3",
        }.items()),
        "UseDNS no", "PrintMotd no", "PrintLastLog no", "",
    ]))
    client_config = folder / "ssh_config"
    client_config.write_text("\n".join([
        "Host holy-p1-lab " + route, "  HostName 127.0.0.1", "  Port " + str(port), "  User " + getpass.getuser(),
        "  IdentityFile " + str(folder / "client"), "  IdentitiesOnly yes", "  IdentityAgent none",
        "  UserKnownHostsFile " + str(folder / "known_hosts"), "  GlobalKnownHostsFile /dev/null",
        "  StrictHostKeyChecking yes", "  BatchMode yes", "",
    ]))
    env = {key: value for key, value in os.environ.items() if key not in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR")}
    env.update(HOME=str(folder), ZDOTDIR=str(folder), CFFIXED_USER_HOME=str(folder),
               XDG_STATE_HOME=str(folder / ".local/state"), XDG_CONFIG_HOME=str(folder / ".config"),
               XDG_CACHE_HOME=str(folder / ".cache"))
    subprocess.run([tmux, "-L", namespace, "-f", "/dev/null", "new-session", "-d", "-s", "preserved", "sleep 600"], env=env, check=True)
    count = int(os.environ.get("HOLY_TEST_SSH_SESSION_COUNT", "1"))
    if not 1 <= count <= 1000:
        raise ValueError("invalid fixture session count")
    if count > 1:
        commands = []
        for index in range(1, count):
            if commands: commands.append(";")
            commands += ["new-session", "-d", "-s", "preserved-" + str(index), "sleep 600"]
        subprocess.run([tmux, "-L", namespace] + commands, env=env, check=True)
    server = None
    with (folder / "sshd.log").open("wb") as log:
        try:
            server = subprocess.Popen(["/usr/sbin/sshd", "-D", "-e", "-f", str(config)], env=env, stdout=log, stderr=log)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if server.poll() is not None:
                    raise RuntimeError((folder / "sshd.log").read_text())
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                        break
                except OSError:
                    time.sleep(0.02)
            else:
                raise RuntimeError("lab sshd did not listen")
            manifest = {"server_pid": server.pid, "socket": namespace, "config": str(client_config), "route": route,
                        "log": str(folder / "sshd.log"), "folder": str(folder), "port": port}
            (folder / "ownership.json").write_text(json.dumps(manifest, indent=2))
            print(json.dumps(manifest), flush=True)
            for line in sys.stdin:
                if line.strip() == "stop":
                    break
        finally:
            if server and server.poll() is None:
                server.terminate()
                server.wait(timeout=5)
            subprocess.run([tmux, "-L", namespace, "kill-server"], env=env, check=True)
            # tmux leaves the socket file behind; env carries no TMUX_TMPDIR.
            Path("/tmp/tmux-%d" % os.getuid(), namespace).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
