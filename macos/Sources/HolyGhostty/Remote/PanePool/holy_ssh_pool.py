"""Pane-only OpenSSH owner and terminal passenger. No SSH wire implementation.

The app supplies typed, read-only viewer evidence over stdio. Terminal bytes go
straight between OpenSSH and the renderer's PTY, never through this protocol.
"""
import asyncio
from collections import deque
import json
import os
from pathlib import Path
import random
import re
import signal
import stat
import subprocess
import sys
import time
import termios
import uuid

# Filled from the same immutable bundle as this module by the Swift launcher.
ATTACH_PROGRAM = ""
FRAME_BYTES = 65536
# Same bound as HolySSHPaneLaunchQueue, measured through the real renderer,
# private SSH listener and 50 tmux sessions. Authentication stays single-flight.
OPENINGS = 16
FOREGROUND_MASTER_CAP = 4
SHARED_MASTER_CAP = 12
CONNECT_SECONDS = 8
OBSERVE_SECONDS = 20
DIAGNOSTIC_SECONDS = 5
ALIVE_INTERVAL = 15
ALIVE_COUNT = 4
POLL_SECONDS = .1
HISTORY = 128
MIN_OPENSSH_VERSION = (9, 8)


def supported_openssh_version(banner):
    match = re.match(r"OpenSSH_([0-9]+)\.([0-9]+)", banner)
    if not match:
        return False
    return (int(match.group(1)), int(match.group(2))) >= MIN_OPENSSH_VERSION


class PoolError(Exception):
    pass


def encode(value):
    data = json.dumps(value, ensure_ascii=True, separators=(",", ":")).encode() + b"\n"
    if len(data) > FRAME_BYTES:
        raise PoolError("local_frame_too_large")
    return data


async def receive(reader):
    line = await reader.readline()
    if not line:
        raise EOFError()
    if len(line) > FRAME_BYTES:
        raise PoolError("local_frame_too_large")
    value = json.loads(line)
    if not isinstance(value, dict):
        raise PoolError("invalid_local_frame")
    return value


async def send(writer, value):
    writer.write(encode(value))
    await writer.drain()


def quote(value):
    return "'" + value.replace("'", "'\"'\"'") + "'"


def pid_alive(pid):
    if type(pid) is not int or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def valid_request(request):
    keys = set(request)
    if keys not in ({"route", "target", "viewer", "priority"}, {"route", "target", "viewer", "priority", "lane"}):
        raise PoolError("invalid_pane_request")
    route, target = request["route"], request["target"]
    if not isinstance(route, str) or len(route.encode()) > 512 or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9%\-.:@\[\]_]*", route):
        raise PoolError("invalid_route")
    if not isinstance(target, dict) or set(target) != {"socket", "server_epoch", "session_id", "created"} \
            or any(not isinstance(v, str) or "\x00" in v for v in target.values()):
        raise PoolError("invalid_target")
    if not target["socket"] or len(target["socket"].encode()) > 255 or ("/" in target["socket"] and not target["socket"].startswith("/")) or any(ord(c) < 32 or ord(c) == 127 for c in target["socket"]) or not re.fullmatch(r"[a-f0-9]{64}", target["server_epoch"]) \
            or not re.fullmatch(r"\$[0-9]{1,20}", target["session_id"]) or not re.fullmatch(r"[0-9]{1,20}", target["created"]):
        raise PoolError("invalid_target")
    if str(uuid.UUID(request["viewer"])).lower() != request["viewer"].lower() \
            or request["priority"] not in ("user", "batch") \
            or request.get("lane", "shared") not in ("shared", "foreground"):
        raise PoolError("invalid_viewer")


def parse_channels(raw):
    """Parse OpenSSH -O channels output by channel class; unknown rows fail closed."""
    lines = raw.splitlines()
    if not lines or lines[0] != "The following connections are open:":
        raise PoolError("channels_format_unknown")
    sessions, controls = set(), 0
    for line in lines[1:]:
        match = re.fullmatch(r"  #([0-9]+) (client-session|mux-control) \(t[0-9]+ \[([^\]]+)\] .+\)", line)
        if not match:
            raise PoolError("channels_format_unknown")
        number, kind, description = match.groups()
        if kind == "client-session" and (description == "session" or description.startswith("session:")):
            if int(number) in sessions:
                raise PoolError("channels_duplicate_identity")
            sessions.add(int(number))
        elif kind == "mux-control" and (description == "mux-control" or description.startswith("mux-control:")):
            controls += 1
        else:
            raise PoolError("channels_format_unknown")
    return sessions, controls


class Feedback:
    def __init__(self):
        self.channel = None
        self.rejected = False
        self.clean_exit = False
        self.tail = deque(maxlen=8)  # Only final diagnostics, each bounded to one frame.

    def line(self, line):
        line = line.rstrip("\r\n")
        match = re.fullmatch(r"debug1: mux_client_request_session: master session id: ([0-9]+)", line)
        if match:
            if self.channel is not None or self.rejected:
                raise PoolError("conflicting_channel_feedback")
            self.channel = int(match.group(1))
            return {"event": "accepted", "channel": self.channel}
        if line == "mux_client_request_session: session request failed: Session open refused by peer":
            if self.channel is not None:
                raise PoolError("conflicting_channel_feedback")
            self.rejected = True
        if re.fullmatch(r"debug2: Received exit status from master [0-9]+", line):
            self.clean_exit = True
        if not line.startswith("debug"):
            self.tail.append(line[:2048])
        return None


class Master:
    def __init__(self, route, path, process, lane="shared"):
        self.route, self.path, self.process = route, path, process
        self.lane = lane
        self.inode = None
        self.state = "starting"
        self.leases = {}
        self.successes = 0
        self.rejections = 0
        self.evidence = ""
        self.observed_channels = None
        self.unaccounted_channels = []


class Pool:
    def __init__(self, folder, observe, ssh="/usr/bin/ssh", config=None, notify=lambda _: None):
        self.notify = notify
        self.folder = Path(folder)
        self.observe = observe
        self.ssh, self.config = ssh, config
        self.masters = []
        self.queue = []
        self.routes_opening = {}
        self.admissions = {}
        self.opening = 0
        self.max_opening = 0
        self.circuits = {}
        self.tasks = set()
        self.changed = asyncio.Event()
        self.accepting = True
        self.last_priority = "batch"
        self.events = deque(maxlen=HISTORY)
        self.counts = {key: 0 for key in ("requests", "spawned", "accepted", "attached", "reaped", "released", "uncertain", "masters_started", "masters_reaped", "channel_rejections")}
        self.server = None
        self.scheduler = None
        self.janitor = None
        self.status_error = None
        self.failure = None

    def record(self, event, **values):
        self.events.append(dict(event=event, uptime=time.monotonic(), **values))
        if event in ("viewer_attached", "passenger_connection_closed") and values.get("viewer"):
            self.notify({"finished": values["viewer"]})
        if event == "route_blocked":
            self.notify({"blocked_route": values["route"], "reason": values["reason"]})
        status = dict(pid=os.getpid(), accepting=self.accepting, opening=self.opening,
            max_opening=self.max_opening, queued=len(self.queue), counts=self.counts,
            policy=dict(openings=OPENINGS, route_openings=OPENINGS, route_admissions=1, connect_seconds=CONNECT_SECONDS,
                foreground_master_cap=FOREGROUND_MASTER_CAP, shared_master_cap=SHARED_MASTER_CAP,
                observe_seconds=OBSERVE_SECONDS, diagnostic_seconds=DIAGNOSTIC_SECONDS,
                alive_interval=ALIVE_INTERVAL, alive_count=ALIVE_COUNT, frame_bytes=FRAME_BYTES,
                poll_seconds=POLL_SECONDS, history=HISTORY),
            status_error=self.status_error, failure=self.failure,
            circuits=self.circuits, events=list(self.events), masters=[dict(pid=m.process.pid, path=m.path,
                route=m.route, lane=m.lane, state=m.state, successful_opens=m.successes, rejections=m.rejections,
                evidence=m.evidence, observed_channels=m.observed_channels, unaccounted_channels=m.unaccounted_channels, leases=m.leases) for m in self.masters])
        temporary = self.folder / "status.new"
        try:
            temporary.write_text(json.dumps(status, ensure_ascii=True, indent=2) + "\n")
            os.chmod(temporary, 0o600)
            os.replace(temporary, self.folder / "status.json")
            self.status_error = None
        except OSError as error:
            # Diagnostics are not the lease ledger. Keep in-memory accounting
            # and scheduling alive; the next event retries the diagnostic file.
            self.status_error = type(error).__name__

    def supervise(self, task, name):
        def finished(completed):
            error = None if completed.cancelled() else completed.exception()
            if not self.accepting:
                return
            self.fail(name + "_stopped" + (":" + type(error).__name__ if error else ""))
        task.add_done_callback(finished)

    def fail(self, reason):
        if self.failure:
            return
        self.failure = reason
        self.accepting = False
        for _, future in self.queue:
            if not future.done():
                future.set_exception(PoolError(reason))
        self.queue.clear()
        self.changed.set()
        self.notify({"owner_failed": reason})
        self.record("owner_failed", reason=reason)

    def options(self, path):
        args = ["-F", self.config] if self.config else []
        return args + ["-S", path, "-o", "ControlPath=" + path, "-o", "ControlPersist=no",
            "-o", "Compression=yes", "-o", "IPQoS=ef",
            "-o", "ForkAfterAuthentication=no", "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no",
            "-o", "ForwardX11=no", "-o", "PermitLocalCommand=no", "-o", "RemoteCommand=none"]

    async def command(self, args):
        process = await asyncio.create_subprocess_exec(self.ssh, *args, stdin=subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, env=dict(os.environ, LC_ALL="C"))
        try:
            output, error = await asyncio.wait_for(process.communicate(), DIAGNOSTIC_SECONDS)
        except asyncio.TimeoutError:
            process.kill()  # This owned diagnostic passenger has no remote session.
            await process.communicate()
            raise PoolError("mux_diagnostic_timeout")
        if process.returncode != 0:
            raise PoolError("mux_diagnostic_failed:" + error.decode(errors="replace")[-2048:])
        return output.decode("utf-8")

    async def channels(self, master):
        if master.process.returncode is not None:
            return set(), 0
        info = os.stat(master.path, follow_symlinks=False)
        if not stat.S_ISSOCK(info.st_mode) or (info.st_dev, info.st_ino) != master.inode or info.st_uid != os.getuid():
            raise PoolError("master_socket_identity_changed")
        sessions, controls = parse_channels(await self.command(self.options(master.path) + ["-O", "channels", "--", master.route]))
        master.observed_channels = len(sessions)
        master.unaccounted_channels = sorted(sessions - {lease["channel"] for lease in master.leases.values() if lease["channel"] is not None})
        if master.unaccounted_channels:
            master.state = "suspect"
            master.evidence = "unaccounted_channels"
            self.circuit(master.route, "unaccounted_channels")
        return sessions, controls

    async def create_master(self, route, lane="shared"):
        path = str(self.folder / ("m" + uuid.uuid4().hex[:16]))
        if len(path.encode()) > 86 or os.path.lexists(path):
            raise PoolError("private_master_path_invalid")
        # Foreground child: retained Process identity, no pid-file adoption.
        process = await asyncio.create_subprocess_exec(self.ssh, "-M", "-N", *self.options(path),
            "-o", "ControlMaster=yes", "-o", "SessionType=none", "-o", "BatchMode=yes", "-o", "ConnectionAttempts=1",
            "-o", "ConnectTimeout=" + str(CONNECT_SECONDS), "-o", "ServerAliveInterval=" + str(ALIVE_INTERVAL),
            "-o", "ServerAliveCountMax=" + str(ALIVE_COUNT), "-o", "TCPKeepAlive=no", "--", route,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE,
            env=dict(os.environ, LC_ALL="C"))
        master = Master(route, path, process, lane=lane)
        self.masters.append(master)
        self.counts["masters_started"] += 1
        errors = bytearray()
        async def drain():
            while True:
                chunk = await process.stderr.read(4096)
                if not chunk:
                    return
                errors.extend(chunk)
                del errors[:-4096]
        reader = asyncio.create_task(drain())
        self.tasks.add(reader); reader.add_done_callback(self.tasks.discard)
        try:
            deadline = time.monotonic() + CONNECT_SECONDS
            while time.monotonic() < deadline:
                if process.returncode is not None:
                    await reader
                    raise PoolError("master_connect_failed:" + errors.decode(errors="replace"))
                if os.path.exists(path):
                    info = os.stat(path, follow_symlinks=False)
                    master.inode = (info.st_dev, info.st_ino)
                    text = await self.command(self.options(path) + ["-O", "check", "--", route])
                    # -O check prints PID on stderr. Exact child + private inode is
                    # authoritative; channels also proves the diagnostic extension.
                    sessions, controls = await self.channels(master)
                    if sessions or controls != 1:
                        raise PoolError("new_master_not_empty")
                    master.state = "accepting"
                    self.record("master_ready", route=route, pid=process.pid, lane=lane)
                    return master
                await asyncio.sleep(POLL_SECONDS)
            raise PoolError("master_connect_timeout")
        except BaseException:
            master.state = "closed"
            if process.returncode is None:
                process.terminate()
            await process.wait()
            await reader
            self.masters.remove(master)
            self.counts["masters_reaped"] += 1
            self.record("master_start_failed", route=route, evidence=errors.decode(errors="replace"))
            raise

    def circuit(self, route, reason):
        # Reject this queued wave. A later explicit request may probe once after
        # cooldown; elapsed time never frees a lease or closes a master.
        self.circuits[route] = dict(reason=reason, retry_after=time.monotonic() + CONNECT_SECONDS * random.uniform(1, 2))
        for request, future in self.queue:
            if request["route"] == route and not future.done():
                future.set_exception(PoolError(reason))
        self.record("route_blocked", route=route, reason=reason)

    async def start(self):
        version = await asyncio.create_subprocess_exec(self.ssh, "-V", stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        out, err = await version.communicate()
        if version.returncode or not supported_openssh_version((out + err).decode(errors="replace")):
            raise PoolError("ssh_feedback_version_unsupported")
        info = self.folder.stat()
        if self.folder.is_symlink() or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise PoolError("private_pool_directory_required")
        self.server = await asyncio.start_unix_server(self.client, str(self.folder / "pool.sock"), limit=FRAME_BYTES)
        os.chmod(self.folder / "pool.sock", 0o600)
        self.scheduler = asyncio.create_task(self.schedule())
        self.janitor = asyncio.create_task(self.maintain())
        self.supervise(self.scheduler, "scheduler")
        self.supervise(self.janitor, "janitor")
        self.record("owner_ready", version=(out + err).decode().strip())

    async def permit(self, request):
        if not self.accepting:
            raise PoolError(self.failure or "pool_draining")
        blocked = self.circuits.get(request["route"])
        if blocked:
            if time.monotonic() < blocked["retry_after"]:
                raise PoolError(blocked["reason"])
            self.circuits.pop(request["route"], None)
        future = asyncio.get_running_loop().create_future()
        self.queue.append((request, future))
        self.changed.set()
        try:
            # Queue wait is not a fleet-size deadline. Supervised scheduler
            # failure rejects waiters; cancellation removes only this request.
            return await future
        except BaseException:
            if future.done() and not future.cancelled() and future.exception() is None:
                self.release_permit(request["route"])
            raise
        finally:
            self.queue = [(r, f) for r, f in self.queue if f is not future]
            self.changed.set()

    async def schedule(self):
        while True:
            self.queue = [(r, f) for r, f in self.queue if not f.done()]
            eligible = [(i, r, f) for i, (r, f) in enumerate(self.queue)]
            if self.opening < OPENINGS and eligible:
                # Alternating classes, FIFO within class: a batch ages by at
                # most one user grant, so continuous clicks cannot starve it.
                # Within user requests, visible foreground panes go first.
                opposite = "batch" if self.last_priority == "user" else "user"
                chosen = None
                if opposite == "user":
                    chosen = next((item for item in eligible if item[1]["priority"] == "user" and item[1].get("lane") == "foreground"), None)
                if chosen is None:
                    chosen = next((item for item in eligible if item[1]["priority"] == opposite), eligible[0])
                index, request, future = chosen
                self.queue.pop(index)
                self.last_priority = request["priority"]
                self.routes_opening[request["route"]] = self.routes_opening.get(request["route"], 0) + 1
                self.opening += 1
                self.max_opening = max(self.max_opening, self.opening)
                future.set_result(None)
                self.record("opening_reserved", route=request["route"], viewer=request["viewer"])
                continue
            self.changed.clear()
            await self.changed.wait()

    def release_permit(self, route):
        self.routes_opening[route] -= 1
        if self.routes_opening[route] == 0:
            del self.routes_opening[route]
        self.opening -= 1
        self.changed.set()

    async def viewer(self, request):
        try:
            result = await asyncio.wait_for(self.observe(request), OBSERVE_SECONDS)
        except asyncio.TimeoutError as error:
            raise PoolError("viewer_observe_timeout") from error
        if result.get("status") not in ("prepared", "attached"):
            raise PoolError("viewer_evidence_invalid")
        if result["status"] == "attached" and any(not result.get(k) for k in ("client_pid", "client_name", "client_created")):
            raise PoolError("viewer_evidence_invalid")
        return result

    async def client(self, reader, writer):
        request = None
        lease = None
        master = None
        permit = False
        try:
            request = await receive(reader)
            valid_request(request)
            self.counts["requests"] += 1
            # Waiting client EOF cancels its queued reservation before launch.
            grant = asyncio.create_task(self.permit(request))
            disconnected = asyncio.create_task(reader.read(1))
            ready, _ = await asyncio.wait([grant, disconnected], return_when=asyncio.FIRST_COMPLETED)
            if disconnected in ready:
                grant.cancel()
                if grant.done() and not grant.cancelled() and grant.exception() is None:
                    self.release_permit(request["route"])
                raise EOFError()
            disconnected.cancel()
            try:
                await disconnected
            except asyncio.CancelledError:
                pass
            await grant
            permit = True
            evidence = await self.viewer(request)
            if evidence["status"] != "prepared":
                raise PoolError("viewer_already_attached")
            self.record("attach_prepared", route=request["route"], viewer=request["viewer"])
            # Only authentication and mux admission are serialized per route.
            # An accepted channel has its identity accounted before the next
            # admission; independent remote exec / viewer proofs then overlap.
            # This also makes capacity expansion single-flight: one rejected
            # channel fences one master and creates at most one replacement.
            admission = self.admissions.setdefault(request["route"], asyncio.Lock())
            lane = request.get("lane", "shared")
            cap = FOREGROUND_MASTER_CAP if lane == "foreground" else SHARED_MASTER_CAP
            async with admission:
                blocked = self.circuits.get(request["route"])
                if blocked and time.monotonic() < blocked["retry_after"]:
                    raise PoolError(blocked["reason"])
                masters = [m for m in self.masters if m.route == request["route"] and m.lane == lane
                           and m.state == "accepting" and m.process.returncode is None and len(m.leases) < cap]
                master = masters[-1] if masters else await self.create_master(request["route"], lane=lane)
                fresh = not masters
                for attempt in range(2):
                    lease = dict(viewer=request["viewer"], stage="reserved", channel=None, pid=None, reaped=False, uncertain=False)
                    master.leases[request["viewer"]] = lease
                    target = dict(request["target"], viewer_id=request["viewer"])
                    remote = "exec " + " ".join(quote(v) for v in ["python3", "-c", ATTACH_PROGRAM, json.dumps(target)])
                    remote = " ".join(quote(v) for v in ["zsh", "-lc", remote])
                    argv = [self.ssh, "-vv", "-tt", *self.options(master.path), "-o", "ControlMaster=no", "-o", "SessionType=default", "-o", "StdinNull=no", "-o", "ProxyCommand=/usr/bin/false", "--", request["route"], remote]
                    await send(writer, dict(action="launch", argv=argv))
                    result = await self.open_passenger(reader, writer, request, master, lease)
                    if result == "accepted":
                        break
                    if result == "rejected" and not fresh and attempt == 0:
                        master.state = "draining"
                        master = await self.create_master(request["route"], lane=lane)
                        fresh = True
                        continue
                    if result == "rejected":
                        self.circuit(request["route"], "fresh_master_channel_rejected")
                    await send(writer, dict(action="done"))
                    return
            result = await self.confirm_passenger(reader, request, master, lease, admission)
            if result == "attached":
                self.release_permit(request["route"]); permit = False
                result = await receive(reader)
                if result.get("event") != "exit":
                    raise PoolError("unexpected_passenger_event")
                async with admission:
                    await self.finish(master, lease, result)
            await send(writer, dict(action="done"))
            return
        except (Exception, asyncio.CancelledError) as error:
            if master and lease and lease.get("stage") != "released":
                lease["uncertain"] = True
                master.state = "suspect"
                self.counts["uncertain"] += 1
            reason = str(error) or (
                "passenger_feedback_lost" if isinstance(error, (EOFError, ConnectionError))
                else "passenger_cancelled" if isinstance(error, asyncio.CancelledError)
                else type(error).__name__
            )
            # Viewer proof and passenger IPC failures are local to this lease.
            # Only shared transport failures reject the queued route wave.
            if request and permit and (
                reason.startswith(("master_connect_", "mux_diagnostic_"))
                or reason in ("master_socket_identity_changed", "new_master_not_empty",
                              "private_master_path_invalid", "fresh_master_channel_rejected",
                              "unaccounted_channels")
            ):
                self.circuit(request["route"], reason)
            try:
                await send(writer, dict(action="error", reason=reason))
            except (ConnectionError, OSError):
                pass
        finally:
            if permit:
                self.release_permit(request["route"])
            writer.close()
            try:
                await writer.wait_closed()
            except (OSError, ConnectionError):
                pass
            self.record("passenger_connection_closed", viewer=request["viewer"] if request else None)

    async def open_passenger(self, reader, writer, request, master, lease):
        try:
            spawned = await asyncio.wait_for(receive(reader), OBSERVE_SECONDS)
        except asyncio.TimeoutError as error:
            raise PoolError("passenger_spawn_timeout") from error
        if spawned.get("event") != "spawned" or type(spawned.get("pid")) is not int:
            raise PoolError("passenger_spawn_unknown")
        lease.update(stage="opening", pid=spawned["pid"])
        self.counts["spawned"] += 1
        self.record("process_spawned", viewer=request["viewer"], pid=spawned["pid"])
        try:
            event = await asyncio.wait_for(receive(reader), OBSERVE_SECONDS)
        except asyncio.TimeoutError as error:
            raise PoolError("passenger_channel_timeout") from error
        if event.get("event") == "accepted" and type(event.get("channel")) is int:
            lease["channel"] = event["channel"]
            self.counts["accepted"] += 1
            self.record("channel_accepted", viewer=request["viewer"], channel=event["channel"])
            return "accepted"
        if event.get("event") != "exit":
            raise PoolError("channel_feedback_unknown")
        await self.finish(master, lease, event)
        if event.get("rejected") is True and lease["channel"] is None and lease["stage"] == "released":
            master.rejections += 1
            self.counts["channel_rejections"] += 1
            master.state = "suspect"
            self.record("channel_rejected", viewer=request["viewer"], pid=master.process.pid)
            return "rejected"
        raise PoolError("passenger_failed_without_pre_execution_proof:" + str(event.get("evidence", "")))

    async def confirm_passenger(self, reader, request, master, lease, admission):
        deadline = time.monotonic() + OBSERVE_SECONDS
        ended = asyncio.create_task(receive(reader))
        try:
            # Give the remote shell/tmux client a brief head start so we don't
            # burn a guaranteed-miss WAN viewer.inspect at t=0ms.
            await asyncio.wait([ended], timeout=min(0.04, POLL_SECONDS))
            delay = POLL_SECONDS
            while time.monotonic() < deadline:
                if ended.done():
                    async with admission:
                        await self.finish(master, lease, ended.result())
                    return "ended"
                evidence = await self.viewer(request)
                if ended.done():
                    async with admission:
                        await self.finish(master, lease, ended.result())
                    return "ended"
                if evidence["status"] == "attached":
                    lease.update(stage="attached", client=evidence)
                    master.successes += 1
                    self.counts["attached"] += 1
                    self.record("viewer_attached", viewer=request["viewer"], client=evidence)
                    return "attached"
                await asyncio.wait([ended], timeout=delay)
                delay = min(0.25, delay * 1.5)
            raise PoolError("attachment_outcome_unknown")
        finally:
            ended.cancel()
            try:
                await ended
            except asyncio.CancelledError:
                pass

    async def finish(self, master, lease, event):
        if event.get("event") != "exit" or type(event.get("status")) is not int or event.get("pid") != lease["pid"]:
            raise PoolError("passenger_reap_unknown")
        lease.update(stage="closing", reaped=True)
        self.counts["reaped"] += 1
        # The pinned mux client's clean-exit line follows control-channel EOF;
        # that is channel-close evidence even if a channel ID has been reused.
        clean = event.get("clean") is True and lease["channel"] is not None
        sessions, _ = await self.channels(master)
        if clean or (lease["channel"] is not None and lease["channel"] not in sessions) \
                or (lease["channel"] is None and event.get("rejected") is True) or master.process.returncode is not None:
            lease["stage"] = "released"
            master.leases.pop(lease["viewer"], None)
            self.counts["released"] += 1
            self.record("lease_released", viewer=lease["viewer"], status=event["status"])
        else:
            raise PoolError("channel_cleanup_unproven")

    async def maintain(self):
        while True:
            await asyncio.sleep(POLL_SECONDS)
            for master in list(self.masters):
                if master.state == "starting":
                    continue
                if master.process.returncode is not None:
                    await master.process.wait()
                    master.state = "closed"
                    master.leases.clear()
                    self.counts["masters_reaped"] += 1
                    self.masters.remove(master)
                    self.record("master_retired", pid=master.process.pid)
                    continue
                if not self.accepting and master.leases and master.route not in self.routes_opening:
                    if all(lease.get("uncertain") and not pid_alive(lease.get("pid")) for lease in master.leases.values()):
                        try:
                            sessions, controls = await self.channels(master)
                            if not sessions and controls <= 1:
                                for viewer in list(master.leases):
                                    master.leases.pop(viewer, None)
                                    self.counts["released"] += 1
                                    self.record("lease_released", viewer=viewer, status=255)
                        except (OSError, PoolError):
                            pass
                if master.leases or master.route in self.routes_opening:
                    continue
                try:
                    sessions, controls = await self.channels(master)
                    if sessions or controls > 1:
                        master.state = "suspect"
                        master.evidence = "unaccounted_channels"
                        continue
                    if master.process.returncode is None:
                        master.state = "draining"
                        master.process.terminate()
                    await master.process.wait()
                    master.state = "closed"
                    self.counts["masters_reaped"] += 1
                    self.masters.remove(master)
                    self.record("master_retired", pid=master.process.pid)
                except (OSError, PoolError) as error:
                    master.state = "suspect"
                    master.evidence = str(error)

    async def drain(self):
        self.accepting = False
        for _, future in self.queue:
            if not future.done():
                future.set_exception(PoolError("pool_draining"))
        self.changed.set()
        self.record("owner_draining")
        # A failed janitor cannot strand otherwise reclaimable masters. New
        # admission is already closed; this replacement only drains ownership.
        if self.janitor is None or self.janitor.done():
            self.janitor = asyncio.create_task(self.maintain())
        # Existing passengers and unknown leases keep their owner. No timer
        # or parent EOF is permission to close their master.
        while self.masters or self.opening or self.queue:
            await asyncio.sleep(POLL_SECONDS)
        self.server.close(); await self.server.wait_closed()
        self.scheduler.cancel(); self.janitor.cancel()
        await asyncio.gather(self.scheduler, self.janitor, return_exceptions=True)


async def owner(configuration):
    pending = {}
    buffer = bytearray()
    eof = asyncio.Event()
    loop = asyncio.get_running_loop()
    def incoming():
        data = os.read(0, FRAME_BYTES)
        if not data:
            loop.remove_reader(0); eof.set()
            for future in pending.values():
                if not future.done(): future.set_exception(PoolError("app_evidence_owner_lost"))
            return
        buffer.extend(data)
        while b"\n" in buffer:
            line, _, rest = buffer.partition(b"\n"); buffer[:] = rest
            try:
                response = json.loads(line)
                future = pending.get(response["id"])
                if future and not future.done():
                    if "error" in response: future.set_exception(PoolError(response["error"]))
                    else: future.set_result(response["result"])
            except (ValueError, KeyError):
                eof.set()
        if len(buffer) > FRAME_BYTES:
            eof.set()
    async def observe(request):
        if eof.is_set(): raise PoolError("app_evidence_owner_lost")
        identity = str(uuid.uuid4())
        future = loop.create_future(); pending[identity] = future
        try:
            sys.stdout.buffer.write(encode(dict(id=identity, request=request))); sys.stdout.buffer.flush()
            return await future
        finally:
            pending.pop(identity, None)
    loop.add_reader(0, incoming)
    def notify(event):
        if not eof.is_set():
            try:
                sys.stdout.buffer.write(encode(event)); sys.stdout.buffer.flush()
            except BrokenPipeError:
                eof.set()
    pool = Pool(configuration["folder"], observe, configuration.get("ssh", "/usr/bin/ssh"), configuration.get("config"), notify)
    await pool.start()
    sys.stdout.buffer.write(encode({"ready": True})); sys.stdout.buffer.flush()
    await eof.wait()
    await pool.drain()


async def passenger(configuration):
    request = configuration["request"]
    deadline = time.monotonic() + CONNECT_SECONDS
    while True:
        try:
            reader, writer = await asyncio.open_unix_connection(configuration["socket"], limit=FRAME_BYTES)
            break
        except (FileNotFoundError, ConnectionRefusedError):
            if time.monotonic() >= deadline:
                log = Path(configuration["socket"]).parent / "owner.log"
                detail = log.read_text()[-2048:] if log.exists() else ""
                raise PoolError("pane_pool_start_failed:" + detail)
            await asyncio.sleep(POLL_SECONDS)
    await send(writer, request)
    status = 255
    original_mode = termios.tcgetattr(0) if os.isatty(0) else None
    if original_mode: termios.tcflush(0, termios.TCIFLUSH)
    child = None
    feedback = None
    loop = asyncio.get_running_loop()
    task = asyncio.current_task()
    def forward(number):
        if (not child or child.returncode is not None) and number != signal.SIGWINCH:
            task.cancel()
        if child and child.returncode is None:
            try: child.send_signal(number)
            except ProcessLookupError: pass
    for number in (signal.SIGWINCH, signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(number, forward, number)
    try:
        while True:
            command = await receive(reader)
            if command.get("action") == "done":
                if status != 0 and feedback:
                    print("\n".join(feedback.tail), file=sys.stderr)
                return status
            if command.get("action") == "error":
                print("Holy pane: " + command["reason"], file=sys.stderr)
                return 255
            if command.get("action") != "launch": raise PoolError("invalid_owner_command")
            feedback = Feedback()
            child = await asyncio.create_subprocess_exec(*command["argv"], stdin=None, stdout=None,
                stderr=asyncio.subprocess.PIPE, env=dict(os.environ, LC_ALL="C"))
            await send(writer, dict(event="spawned", pid=child.pid))
            # Keep draining SSH diagnostics even if app/owner IPC disappears.
            # Terminal stdin/stdout stay inherited; SSH owns raw mode and PTY.
            connected = True
            while True:
                line = await child.stderr.readline()
                if not line: break
                event = feedback.line(line.decode("utf-8", errors="replace"))
                if event and connected:
                    try: await send(writer, event)
                    except (OSError, ConnectionError): connected = False
            status = await child.wait()
            await send(writer, dict(event="exit", pid=child.pid, status=status, clean=feedback.clean_exit,
                rejected=feedback.rejected, evidence="\n".join(feedback.tail)))
    finally:
        # Never abandon a spawned passenger merely because the broker failed.
        if child and child.returncode is None:
            while await child.stderr.read(4096): pass
            await child.wait()
        if status != 0 and original_mode:
            try:
                termios.tcsetattr(0, termios.TCSANOW, original_mode)
                termios.tcflush(0, termios.TCIFLUSH)
                os.write(1, b"\033[?1000l\033[?1002l\033[?1003l\033[?1006l\033[?1015l\033[?2004l\033[?25h")
            except (OSError, termios.error): pass
        writer.close()
        try: await writer.wait_closed()
        except (OSError, ConnectionError): pass


if __name__ == "__main__":
    os.umask(0o077)
    try:
        config = json.loads(sys.argv[2])
        result = asyncio.run(owner(config) if sys.argv[1] == "owner" else passenger(config))
        raise SystemExit(result or 0)
    except asyncio.CancelledError:
        raise SystemExit(130)
    except Exception as error:
        print("Holy pane pool: " + str(error), file=sys.stderr)
        raise SystemExit(255)
