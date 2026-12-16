"""Fixture-only Option 1 state machine. Not wired into Holy hiring.

The terminal owner must serialize native lifecycle, focus, draft and dispatch
events through this object. Unknown evidence holds work. A crash after the
dispatch mark stays unknown; it never authorizes a second model submission.
"""
import json
import os
from pathlib import Path
import threading

from native_fixture_transport import reap
from native_runtime_probe import ProbeError


class AlwaysTerminalReload:
    def __init__(self, terminal, base_argv, root, environment, journal):
        if any(flag in base_argv for flag in ("acp", "--conversation", "--resume", "-i", "--prompt-interactive")):
            raise ProbeError("base command must be the pinned ordinary interactive runtime")
        self.terminal, self.base_argv = terminal, list(base_argv)
        self.root, self.environment = root, environment
        self.journal = Path(journal)
        self.lock = threading.RLock()
        self.conversation = None
        self.idle = self.focused = self.draft = None
        self.bound_process = None
        self.requests = json.loads(self.journal.read_text()) if self.journal.exists() else {}

    def persist(self):
        temporary = self.journal.with_suffix(".new")
        with temporary.open("w") as stream:
            os.chmod(temporary, 0o600)
            json.dump(self.requests, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, self.journal)

    def bind(self, process, conversation):
        with self.lock:
            if process is not self.terminal.process or process.poll() is not None or not conversation:
                raise ProbeError("native conversation does not bind the owned live child")
            if self.conversation and conversation != self.conversation:
                raise ProbeError("reload changed conversation identity")
            self.bound_process, self.conversation = process, conversation
            self.idle = None

    def lifecycle(self, process, conversation, *, fully_idle):
        with self.lock:
            if process is not self.bound_process or conversation != self.conversation:
                raise ProbeError("stale native lifecycle evidence")
            self.idle = fully_idle if type(fully_idle) is bool else None

    def input_state(self, *, focused, draft):
        with self.lock:
            self.focused = focused if type(focused) is bool else None
            self.draft = draft if type(draft) is bool else None

    def enqueue(self, request_id, instruction):
        with self.lock:
            old = self.requests.get(request_id)
            if old and old["instruction"] != instruction:
                raise ProbeError("request identity reused for different content")
            if not old:
                self.requests[request_id] = {"instruction":instruction,"state":"queued"}
                self.persist()

    def dispatch(self, request_id):
        with self.lock:
            request = self.requests[request_id]
            if request["state"] != "queued":
                return request["state"]
            process = self.bound_process
            if (self.idle is not True or self.focused is not False or self.draft is not False
                    or process is None or process is not self.terminal.process
                    or process.poll() is not None or not self.conversation):
                return "queued"
            # Persist uncertainty before touching the transport. Recovery must
            # reconcile native history; it must never blindly retry this record.
            request.update(state="dispatching",conversation=self.conversation,pid=process.pid)
            self.persist()
            self.idle = None
            reap(process)
            new_process = self.terminal.start(
                [*self.base_argv,"--conversation",self.conversation,"-i",request["instruction"]],
                self.root,self.environment)
            request["new_pid"] = new_process.pid
            self.bound_process = None  # New native SessionStart must rebind it.
            self.persist()
            return "dispatching"

    def acknowledge(self, request_id, process, conversation):
        with self.lock:
            request = self.requests[request_id]
            if (request["state"] != "dispatching" or process is not self.bound_process
                    or conversation != request["conversation"]
                    or process.pid != request.get("new_pid") or self.idle is not True):
                raise ProbeError("native completion does not acknowledge this dispatch")
            request["state"] = "completed"
            self.persist()
