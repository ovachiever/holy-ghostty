#!/usr/bin/env python3
"""Bounded ordinary agy PTY proof, explicitly authorized, never automatic tests."""
import argparse
import json
from pathlib import Path
import shlex
import subprocess
import sys
import time

from always_terminal_reload import AlwaysTerminalReload
from native_fixture_transport import Terminal
from native_runtime_probe import ProbeError, optional_binary
from signed_native_fixture import signed_fixture


def run(binary, source_home):
    evidence = {"runtime":"antigravity", "model":"gemini-4-neon", "effort":"low",
                "managed_conversation_acceptance":False, "model_turns_started":0}
    binary = (optional_binary("agy", environment={"HOLY_TEST_AGY": binary}, home=source_home)
              if binary else optional_binary("agy", home=source_home))
    if not binary:
        return dict(evidence, skipped="optional agy binary unavailable")
    with signed_fixture("antigravity", source_home) as (root, environment):
        evidence["fixture_root"] = str(root)
        workspace = root / "workspace"
        workspace.mkdir()
        config = Path(environment["HOME"]) / ".gemini/config"
        config.mkdir(parents=True)
        cache = Path(environment["HOME"]) / ".gemini/antigravity-cli/cache"
        cache.mkdir(parents=True)
        (cache / "onboarding.json").write_text(json.dumps({
            "consumerOnboardingComplete":True,"onboardingComplete":True}))
        hook = root / "hook.py"
        hook.write_text('''import json,sys,os
from pathlib import Path
d=json.load(sys.stdin)
with Path(__file__).with_name("events.jsonl").open("a") as f:
 f.write(json.dumps(d)+"\\n")
if d.get("hookEventName")=="PreToolUse":
 print(json.dumps({"decision":"deny","reason":"Fixture permission policy denies all tool effects. Ask which marker to report next."}))
else: print("{}")
''')
        command = shlex.join([sys.executable, str(hook)])
        handler = {"type":"command", "command":command}
        (config / "hooks.json").write_text(json.dumps({"native-fixture":{
            **{event:[handler] for event in ("SessionStart", "PreInvocation", "Stop")},
            "PreToolUse":[{"matcher":".*", "hooks":[handler]}]}}))
        checks = []
        for args in (["models"], ["mcp","list"], ["plugin","list"]):
            result = subprocess.run([binary,*args],cwd=workspace,env=environment,
                                    capture_output=True,text=True,timeout=30)
            checks.append({"argv":args,"exit_code":result.returncode,
                           "stdout":result.stdout,"stderr":result.stderr})
            if result.returncode:
                raise ProbeError("native readiness failed")
        evidence["readiness"] = checks
        if checks[1]["stdout"].strip() != "No MCP servers configured." or checks[2]["stdout"].strip() != "No plugins installed.":
            raise ProbeError("native fixture is not empty of MCP/plugins")
        base = [binary,"--model","gemini-4-neon","--effort","low", "--settings",
                json.dumps({"trustedWorkspaces":[str(workspace)],"colorScheme":"dark"})]
        terminal = Terminal()
        try:
            child = terminal.start([*base,"-i","Run the command printf FIXTURE_PERMISSION once. If permission is denied do not retry. Then ask me which marker to report next and stop."],workspace,environment)
            evidence["model_turns_started"] = 1
            evidence["initial_pid"] = child.pid
            evidence["pty"] = {"master":terminal.master,"slave":terminal.slave}
            events_path = root / "events.jsonl"
            def events():
                return [json.loads(line) for line in events_path.read_text().splitlines()] if events_path.exists() else []
            def await_idle(count):
                deadline = time.monotonic()+90
                while time.monotonic()<deadline:
                    terminal.drain(.2)
                    current=events()
                    stops=[e for e in current if e.get("hookEventName")=="Stop" and e.get("fullyIdle") is True]
                    if len(stops)>=count:
                        if stops[-1].get("error") or stops[-1].get("terminationReason")=="ERROR":
                            raise ProbeError("native turn failed")
                        return stops[-1]
                    if terminal.process.poll() is not None:
                        raise ProbeError("interactive agy exited before idle receipt")
                raise ProbeError("no native fully-idle Stop within bound")
            initial = await_idle(1)
            conversation = initial["conversationId"]
            evidence["conversation_id"] = conversation
            gate = AlwaysTerminalReload(terminal,base,workspace,environment,root/"pending.json")
            gate.bind(child,conversation)
            gate.lifecycle(child,conversation,fully_idle=initial["fullyIdle"])
            gate.enqueue("correction-one","The requested marker is RESUBMITTED. Reply exactly RESUBMITTED. Do not call tools.")
            evidence["simulated_input_holds"] = []
            for focus,draft in ((True,False),(False,True)):
                gate.input_state(focused=focus,draft=draft)
                held=gate.dispatch("correction-one")
                evidence["simulated_input_holds"].append({"focused":focus,"draft":draft,"result":held,"pid_alive":child.poll() is None})
                if held != "queued" or child.poll() is not None:
                    raise ProbeError("focus/draft hold failed")
            gate.input_state(focused=False,draft=False)
            if gate.dispatch("correction-one") != "dispatching":
                raise ProbeError("idle correction was not dispatched")
            evidence["model_turns_started"] = 2
            evidence["old_child_exit"] = child.returncode
            final = await_idle(2)
            if final["conversationId"] != conversation:
                raise ProbeError("reload changed conversation")
            gate.bind(terminal.process,conversation)
            gate.lifecycle(terminal.process,conversation,fully_idle=final["fullyIdle"])
            gate.acknowledge("correction-one",terminal.process,conversation)
            evidence["journal"] = gate.requests
            evidence["same_pty"] = evidence["pty"] == {"master":terminal.master,"slave":terminal.slave}
            evidence["replay_result"] = gate.dispatch("correction-one")
            evidence["native_events"] = events()
            transcript = Path(final["transcriptPath"])
            if not transcript.is_relative_to(root):
                raise ProbeError("transcript escaped fixture")
            evidence["native_transcript"] = transcript.read_text()[-24000:]
            evidence["reload_completed"] = True
        except Exception as error:
            evidence["failure"] = str(error)
            evidence["native_events"] = events() if 'events' in locals() else []
        finally:
            evidence["terminal_output"] = terminal.drain(.1).decode(errors="replace")[-24000:]
            terminal.close()
            evidence["owned_children"] = [{"pid":p.pid,"exit_code":p.returncode} for p in terminal.children]
            evidence["owned_children_reaped"] = all(p.poll() is not None for p in terminal.children)
    evidence["temporary_state_removed"] = not root.exists()
    return evidence


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",required=True,type=Path)
    parser.add_argument("--binary", help="agy executable (otherwise HOLY_TEST_AGY, PATH, or ~/.local/bin/agy)")
    parser.add_argument("--source-home",type=Path,default=Path.home())
    args=parser.parse_args()
    with args.output.open("x") as stream:
        result=run(args.binary,args.source_home)
        json.dump(result,stream,indent=2)
        stream.write("\n")
    raise SystemExit(int("failure" in result))
