#!/usr/bin/env python3
"""Zero-turn native terminal-before-assignment feasibility. Explicit invocation only."""
import argparse
import json
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import time
import uuid
from native_fixture_transport import Terminal, UnixRPC, reap
from private_tmux_terminal import PrivateTmuxTerminal
from signed_native_fixture import signed_fixture
from native_runtime_probe import optional_binary


def run(runtime, source_home):
    evidence={"runtime":runtime,"model_turns_started":0}
    binary = optional_binary("agy", home=source_home) if runtime == "antigravity" else None
    if runtime == "antigravity" and not binary:
        return dict(evidence, skipped="optional agy binary unavailable")
    with signed_fixture(runtime,source_home) as (root,env):
        evidence["fixture_root"]=str(root)
        workspace=root/'workspace';workspace.mkdir()
        hook=root/'hook.py'
        hook.write_text('import json,sys,os\nfrom pathlib import Path\nd=json.load(sys.stdin)\nd["socket"]=os.environ.get("CLAUDE_CODE_MESSAGING_SOCKET")\nwith Path(__file__).with_name("events.jsonl").open("a") as f:f.write(json.dumps(d)+"\\n")\nprint(json.dumps({"terminationBehavior":"terminate"}) if d.get("hookEventName")=="PreInvocation" else "{}")\n')
        command=shlex.join([sys.executable,str(hook)])
        terminal=PrivateTmuxTerminal(root,env);server=None;rpc=None;log=None
        try:
            if runtime=='codex':
                (Path(env['CODEX_HOME'])/'config.toml').write_text('model="gpt-6-astra"\nmodel_reasoning_effort="high"\ncheck_for_update_on_startup=false\n[features]\napps=false\nplugins=false\n')
                endpoint=root/'c.sock';log=(root/'server.log').open('wb')
                server=subprocess.Popen([shutil.which('codex'),'app-server','--listen','unix://'+str(endpoint)],cwd=workspace,env=env,stdout=log,stderr=log)
                deadline=time.monotonic()+20
                while not endpoint.exists() and time.monotonic()<deadline:time.sleep(.05)
                rpc=UnixRPC(endpoint);rpc.initialize()
                argv=[shutil.which('codex'),'--remote','unix://'+str(endpoint),'--no-alt-screen']
            elif runtime=='claude':
                config=Path(env['CLAUDE_CONFIG_DIR'])
                (config/'.claude.json').write_text(json.dumps({'hasCompletedOnboarding':True,'theme':'dark','projects':{str(workspace):{'hasTrustDialogAccepted':True}}}))
                settings=root/'settings.json';settings.write_text(json.dumps({'crossSessionInbound':'accept','enabledPlugins':{},'hooks':{'SessionStart':[{'hooks':[{'type':'command','command':command}]}]}}))
                argv=[shutil.which('claude'),'--model','claude-opus-5-5','--effort','high','--session-id',str(uuid.uuid4()),'--setting-sources','','--settings',str(settings),'--strict-mcp-config','--mcp-config','{"mcpServers":{}}','--no-chrome','--tools','']
            else:
                config=Path(env['HOME'])/'.gemini/config';config.mkdir(parents=True)
                (config/'hooks.json').write_text(json.dumps({'fixture':{event:[{'type':'command','command':command}] for event in ('SessionStart','PreInvocation','Stop')}}))
                cache=Path(env['HOME'])/'.gemini/antigravity-cli/cache';cache.mkdir(parents=True)
                (cache/'onboarding.json').write_text(json.dumps({'consumerOnboardingComplete':True,'onboardingComplete':True}))
                argv=[binary,'--model','gemini-4-neon','--effort','low','--settings',json.dumps({'trustedWorkspaces':[str(workspace)],'colorScheme':'dark'}),'-i','Initialize this terminal binding only; no assignment is admitted.']
            child=terminal.start(argv,workspace,env)
            terminal.drain(5)
            evidence['pane']={'socket':str(terminal.socket),'session_id':terminal.session_id,'pane_id':terminal.pane_id,'wrapper_pid':terminal.wrapper_pid,'tty':terminal.tty};evidence['owned_pid']=child.pid;evidence['alive']=child.poll() is None
            if rpc:
                evidence['loaded_threads']=rpc.request('thread/loaded/list',{})
                evidence['events']=rpc.events
            events=root/'events.jsonl'
            evidence['native_hooks']=[json.loads(line) for line in events.read_text().splitlines()] if events.exists() else []
            evidence['terminal_output']=terminal.drain(.1).decode(errors='replace')[-16000:]
            if runtime=='antigravity' and evidence['native_hooks']:
                transcript=Path(evidence['native_hooks'][-1]['transcriptPath'])
                evidence['transcript']=transcript.read_text() if transcript.exists() else None
        except Exception as error:evidence['failure']=str(error)
        finally:
            terminal.close()
            if rpc:rpc.socket.close()
            if server:reap(server)
            if log:log.close()
            evidence['owned_children_reaped']=all(p.poll() is not None for p in terminal.children) and (server is None or server.poll() is not None)
    evidence['temporary_state_removed']=not root.exists()
    return evidence

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    with args.output.open('x') as stream:json.dump([run(r,Path.home()) for r in ('codex','claude','antigravity')],stream,indent=2)
