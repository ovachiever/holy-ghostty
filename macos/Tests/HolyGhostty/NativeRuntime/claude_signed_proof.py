#!/usr/bin/env python3
"""Two ordinary interactive Claude turns, second via the native owned inbox."""
import argparse
import json
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import sys
import time
import uuid

from native_fixture_transport import Terminal, reap
from native_runtime_probe import ProbeError
from signed_native_fixture import signed_fixture


def run(binary, source_home):
    evidence = {"runtime":"claude","model":"claude-opus-5-5","effort":"high",
                "managed_conversation_acceptance":False,"model_turns_started":0}
    with signed_fixture("claude", source_home) as (root, environment):
        evidence["fixture_root"] = str(root)
        workspace = root / "workspace"
        workspace.mkdir()
        config_home = Path(environment["CLAUDE_CONFIG_DIR"])
        # Known disposable workspace trust only; no permission bypass.
        (config_home / ".claude.json").write_text(json.dumps({
            "hasCompletedOnboarding":True,"theme":"dark","projects":{
                str(workspace):{"hasTrustDialogAccepted":True}}}))
        hook = root / "hook.py"
        hook.write_text('''import json,os,sys
from pathlib import Path
d=json.load(sys.stdin)
out={k:d[k] for k in ("hook_event_name","session_id","transcript_path","last_assistant_message") if k in d}
out["socket"]=os.environ.get("CLAUDE_CODE_MESSAGING_SOCKET")
with Path(__file__).with_name("events.jsonl").open("a") as f:
 f.write(json.dumps(out)+"\\n")
''')
        command = shlex.join([sys.executable,str(hook)])
        settings = {"crossSessionInbound":"accept","enabledPlugins":{},
                    "permissions":{"deny":["SendMessage","ListAgents"]},
                    "hooks":{event:[{"hooks":[{"type":"command","command":command}]}]
                             for event in ("SessionStart","Stop")}}
        settings_path = root / "settings.json"
        settings_path.write_text(json.dumps(settings))
        session = str(uuid.uuid4())
        evidence["session_id"] = session
        argv = [binary,"--model","claude-opus-5-5","--effort","high", "--session-id",session,
                "--setting-sources","","--settings",str(settings_path),"--strict-mcp-config",
                "--mcp-config",'{"mcpServers":{}}',"--no-chrome","--tools","","--",
                "Reply with exactly SUBMITTED. Do not call any tools."]
        terminal = Terminal()
        try:
            child = terminal.start(argv,workspace,environment)
            evidence["owned_pid"] = child.pid
            events_path = root / "events.jsonl"
            def events():
                return [json.loads(line) for line in events_path.read_text().splitlines()] if events_path.exists() else []
            def await_stop(count):
                deadline = time.monotonic()+90
                while time.monotonic()<deadline:
                    terminal.drain(.2)
                    current = events()
                    if sum(e.get("hook_event_name")=="Stop" for e in current)>=count:
                        return current
                    if child.poll() is not None:
                        raise ProbeError("interactive Claude exited before idle receipt")
                raise ProbeError("interactive Claude did not produce native Stop receipt")
            initial = await_stop(1)
            evidence["model_turns_started"] = 1
            evidence["initial_hooks"] = initial
            start = next(e for e in initial if e.get("hook_event_name")=="SessionStart")
            if start.get("session_id") != session or not start.get("socket"):
                raise ProbeError("native session/socket binding missing")
            address = start["socket"]
            ownership = subprocess.run(["/usr/sbin/lsof","-a","-U","-p",str(child.pid),"-F","n"],
                                       capture_output=True,text=True,timeout=5,check=False)
            if address not in ownership.stdout:
                raise ProbeError("native inbox not owned by exact fixture PID")
            # Reuse production framing; receipt is transport acknowledgment and
            # a second native Stop with the same session, never sendall alone.
            hostlink = Path(__file__).resolve().parents[3] / "Sources/HolyGhostty/Remote/HostLink"
            sys.path.insert(0,str(hostlink))
            from holy_host_notify import notify_frame
            request_id = str(uuid.uuid4())
            frame = notify_frame({"request_id":request_id,"expected_session":session,
                                  "instruction":"Lead correction: reply with exactly RESUBMITTED. Do not call tools."})
            with socket.socket(socket.AF_UNIX) as inbox:
                inbox.settimeout(5)
                inbox.connect(address)
                inbox.sendall(frame)
            evidence["followup_request_id"] = request_id
            evidence["final_hooks"] = await_stop(2)
            evidence["model_turns_started"] = 2
            evidence["native_inbox_followup_completed"] = True
            evidence["interactive_child_alive_after_followup"] = child.poll() is None
            evidence["owned_stop_exit"] = reap(child)
            resume_argv = argv[:]
            index = resume_argv.index("--session-id")
            resume_argv[index] = "--resume"
            resume_argv.pop()  # Exact history reopen, no third model turn.
            resume_argv.pop()  # Prompt separator.
            resumed = terminal.start(resume_argv,workspace,environment)
            terminal.drain(3)
            evidence["resume_pid"] = resumed.pid
            evidence["resume_alive"] = resumed.poll() is None
            evidence["resume_hooks"] = events()[len(evidence["final_hooks"]):]
        except Exception as error:
            evidence["failure"] = str(error)
        finally:
            evidence["terminal_output"] = terminal.drain(.1).decode(errors="replace")[-16000:]
            terminal.close()
            evidence["owned_children_reaped"] = all(p.poll() is not None for p in terminal.children)
    evidence["temporary_state_removed"] = not root.exists()
    return evidence


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",required=True,type=Path)
    parser.add_argument("--binary",default=shutil.which("claude"))
    parser.add_argument("--source-home",type=Path,default=Path.home())
    args = parser.parse_args()
    with args.output.open("x") as stream:
        result = run(args.binary,args.source_home)
        json.dump(result,stream,indent=2)
        stream.write("\n")
    raise SystemExit(int("failure" in result))
