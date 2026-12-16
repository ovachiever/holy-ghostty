#!/usr/bin/env python3
"""Two-turn-per-context native app-server proof. Requires explicit operator scope."""
import argparse
import json
from pathlib import Path
import subprocess
import shutil
import time

from native_fixture_transport import Terminal, UnixRPC, reap
from native_runtime_probe import ProbeError
from signed_native_fixture import signed_fixture


def run(binary, source_home, agent_do):
    evidence = {"runtime":"codex", "model":"gpt-6-astra", "effort":"high",
                "model_turns_started":0, "contexts":[], "callbacks":[], "questions":[],
                "managed_conversation_acceptance":False}
    with signed_fixture("codex", source_home) as (root, environment):
        evidence["fixture_root"] = str(root)
        # No provider home exists in any workspace ancestor.
        workspace = root / "workspace"
        workspace.mkdir()
        for argv in (["/usr/bin/git","init","-q"], [agent_do,"manna","init"]):
            p = subprocess.run(argv, cwd=workspace, env=environment,
                               capture_output=True, timeout=20, check=False)
            if p.returncode:
                raise ProbeError("isolated board initialization failed")
        config = Path(environment["CODEX_HOME"]) / "config.toml"
        config.write_text('model = "gpt-6-astra"\nmodel_reasoning_effort = "high"\n'
                          'check_for_update_on_startup = false\n'
                          '[features]\napps = false\nplugins = false\n')
        endpoint = root / "c.sock"
        terminal = Terminal()
        rpc = None
        log = (root / "server.log").open("wb")
        server = subprocess.Popen([binary,"app-server","--listen","unix://"+str(endpoint)],
                                  cwd=workspace, env=environment, stdout=log, stderr=log,
                                  start_new_session=True)
        evidence["server_pid"] = server.pid
        try:
            deadline = time.monotonic()+20
            while not endpoint.exists() and time.monotonic()<deadline and server.poll() is None:
                time.sleep(.05)
            rpc = UnixRPC(endpoint)
            evidence["initialize"] = rpc.initialize()
            spec = {"type":"function","name":"fixture_board_state",
                    "description":"Read the disposable fixture Manna board using agent-do. Call once when requested.",
                    "inputSchema":{"type":"object","properties":{},"additionalProperties":False}}
            for name in ("project", "general"):
                response = rpc.request("thread/start", {
                    "model":"gpt-6-astra","cwd":str(workspace),"sandbox":"read-only",
                    "approvalPolicy":"on-request","dynamicTools":[spec],
                    "developerInstructions":"This is a bounded native protocol fixture. Use only fixture_board_state and request_user_input when requested. No filesystem or network tools. Keep responses one line.",
                    "config":{"model_reasoning_effort":"high"}})
                tid = response["thread"]["id"]
                context = {"name":name,"thread_id":tid,"model":response.get("model"),"turns":[]}
                evidence["contexts"].append(context)
                context["mcp_before"] = rpc.request("mcpServerStatus/list",{"threadId":tid,"limit":100})
                if context["mcp_before"].get("data") != []:
                    raise ProbeError("effective MCP inventory is nonempty or unknown")
            evidence["ui_client_disconnected"] = False
            for index, context in enumerate(evidence["contexts"]):
                tid = context["thread_id"]
                prompts = (["Ask me which marker to submit using request_user_input, then call fixture_board_state once and answer SUBMITTED.",
                            "Lead correction: call fixture_board_state once, then answer RESUBMITTED."] if index==0 else
                           ["Call fixture_board_state once, then answer READY.",
                            "Continue after interruption: call fixture_board_state once, then answer REVIEWED."])
                for number, prompt in enumerate(prompts):
                    params = {"threadId":tid,"input":[{"type":"text","text":prompt}],"effort":"high"}
                    if index==0 and number==0:
                        params["collaborationMode"] = {"mode":"plan","settings":{
                            "model":"gpt-6-astra","reasoning_effort":"high"}}
                    started = rpc.request("turn/start", params)
                    turn = {"id":started["turn"]["id"],"events":[]}
                    context["turns"].append(turn)
                    evidence["model_turns_started"] += 1
                    deadline = time.monotonic()+150
                    while time.monotonic()<deadline:
                        message = rpc.receive()
                        method = message.get("method")
                        p = message.get("params", {})
                        if method == "item/tool/call":
                            if p.get("threadId") != tid or p.get("tool") != "fixture_board_state":
                                raise ProbeError("callback identity/tool mismatch")
                            if index==1 and number==0:
                                # Interrupt a real pending native callback, without executing it.
                                rpc.send({"id":9000,"method":"turn/interrupt","params":{
                                    "threadId":tid,"turnId":turn["id"]}})
                                turn["interrupt_sent"] = True
                                rpc.send({"id":message["id"],"result":{"success":False,"contentItems":[{
                                    "type":"inputText","text":"Fixture interrupted; no operation executed."}]}})
                            else:
                                result = subprocess.run([agent_do,"manna","state","--json"],
                                    cwd=workspace, env=environment,capture_output=True,timeout=15,check=False)
                                if result.returncode:
                                    raise ProbeError("isolated agent-do callback failed")
                                state = json.loads(result.stdout)
                                evidence["callbacks"].append({"thread_id":tid,"turn_id":turn["id"],
                                    "method":method,"exit_code":0,"state_type":type(state).__name__,
                                    "after_ui_disconnect":evidence["ui_client_disconnected"]})
                                rpc.send({"id":message["id"],"result":{"success":True,"contentItems":[{
                                    "type":"inputText","text":"Disposable Manna board read succeeded."}]}})
                        elif method == "item/tool/requestUserInput":
                            answers = {q["id"]:{"answers":["SUBMITTED"]} for q in p["questions"]}
                            evidence["questions"].append({"thread_id":tid,"question_ids":list(answers)})
                            rpc.send({"id":message["id"],"result":{"answers":answers}})
                        elif "id" in message and method:
                            raise ProbeError("unexpected permission or tool request: "+method)
                        elif method in {"item/completed","turn/completed","error"}:
                            turn["events"].append(message)
                            if method == "turn/completed" and p.get("threadId")==tid:
                                turn["status"] = p["turn"]["status"]
                                if turn["status"] not in {"completed","interrupted"}:
                                    raise ProbeError("native turn did not complete: "+str(p["turn"].get("error")))
                                break
                    else:
                        raise ProbeError("native turn deadline exceeded")
                    if index == 0 and number == 0:
                        tui = terminal.start([binary,"--remote","unix://"+str(endpoint),
                                              "--no-alt-screen","resume",tid], workspace, environment)
                        terminal.drain(3)
                        evidence["tui"] = {"pid":tui.pid,"thread_id":tid,
                                           "alive_before_disconnect":tui.poll() is None}
                        evidence["tui"]["exit_code"] = reap(tui)
                        evidence["tui"]["output"] = terminal.drain(.1).decode(errors="replace")[-12000:]
                        observer = UnixRPC(endpoint)
                        observer.initialize()
                        observer.request("thread/resume",{"threadId":tid})
                        observer.close()
                        evidence["ui_client_disconnected"] = True
                resumed = rpc.request("thread/resume",{"threadId":tid})
                context["reconnected_thread_id"] = resumed["thread"]["id"]
                context["mcp_after"] = rpc.request("mcpServerStatus/list",{"threadId":tid,"limit":100})
            evidence["protocol_proof_completed"] = True
        except Exception as error:
            evidence["failure"] = str(error)
        finally:
            if rpc:
                rpc.close()
            terminal.close()
            evidence["server_exit_code"] = reap(server)
            log.close()
            evidence["owned_children_reaped"] = all(p.poll() is not None for p in [server,*terminal.children])
    evidence["temporary_state_removed"] = not root.exists()
    return evidence


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--binary", default=shutil.which("codex"))
    parser.add_argument("--source-home", type=Path, default=Path.home())
    parser.add_argument("--agent-do", default=shutil.which("agent-do"))
    args = parser.parse_args()
    with args.output.open("x") as stream:
        result = run(args.binary, args.source_home, args.agent_do)
        json.dump(result,stream,indent=2)
        stream.write("\n")
    raise SystemExit(int("failure" in result))
