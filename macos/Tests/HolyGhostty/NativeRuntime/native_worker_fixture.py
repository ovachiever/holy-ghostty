"""Owned native worker, private pane and isolated board. Explicit proof only."""
import json
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import sys
import time
import uuid
from unittest import SkipTest
from always_terminal_reload import AlwaysTerminalReload
from native_board_fixture import NativeBoard
from native_fixture_transport import Terminal, UnixRPC, reap
from native_runtime_probe import ProbeError, optional_binary
from private_tmux_terminal import PrivateTmuxTerminal


def exact_fixture_command(command, expected):
    if command==expected:return True
    try:
        # Native Codex approval envelopes include the executable shell. Accept
        # only this observed wrapper around the entire exact allowed command.
        return shlex.split(command)==['/bin/zsh','-lc',expected]
    except ValueError:return False


class NativeWorker:
    def __init__(self,runtime,root,environment):
        self.agy = optional_binary("agy") if runtime == "antigravity" else None
        if runtime == "antigravity" and not self.agy:
            raise SkipTest("optional agy binary unavailable")
        self.runtime,self.root=runtime,root
        self.workspace=root/'workspace';self.workspace.mkdir()
        self.board=NativeBoard(root,self.workspace,environment,runtime)
        self.env=self.board.worker
        self.terminal=PrivateTmuxTerminal(root,self.env)
        self.server=self.rpc=self.log=None
        self.events_path=root/'events.jsonl'
        self.turns=[];self.approvals=[];self.started_turns=0
        self.conversation=None
        self.admitted_row=None
        self.base=[]
        self.hook=root/'hook.py'
        self.hook.write_text('''import json,os,sys
from pathlib import Path
d=json.load(sys.stdin)
d["socket"]=os.environ.get("CLAUDE_CODE_MESSAGING_SOCKET")
with Path(__file__).with_name("events.jsonl").open("a") as f:f.write(json.dumps(d)+"\\n")
event=d.get("hookEventName",d.get("hook_event_name"))
if event=="PreInvocation" and d.get("lastUserInput","").startswith("Initialize this terminal binding only"):
 print(json.dumps({"terminationBehavior":"terminate"}))
elif event=="PreToolUse":
 command=d.get("toolCall",{}).get("args",{}).get("CommandLine",d.get("tool_input",{}).get("command",""))
 allowed=json.loads(Path(__file__).with_name("allowed.json").read_text())
 decision="allow" if command in allowed else "deny"
 if "hookEventName" in d:print(json.dumps({"decision":"auto_approve" if decision=="allow" else "deny","reason":"Exact disposable fixture command policy"}))
 else:print(json.dumps({"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":decision,"permissionDecisionReason":"Exact disposable fixture command policy"}}))
else:print("{}")
''')
        (root/'allowed.json').write_text(json.dumps(list(self.board.commands.values())))

    def events(self):
        return [json.loads(line) for line in self.events_path.read_text().splitlines()] if self.events_path.exists() else []

    def start(self):
        command=shlex.join([sys.executable,str(self.hook)])
        self.no_mcp=[]
        if self.runtime=='antigravity':
            for args,expected in ((['mcp','list'],'No MCP servers configured.'),(['plugin','list'],'No plugins installed.')):
                result=subprocess.run([self.agy,*args],cwd=self.workspace,env=self.env,capture_output=True,text=True,timeout=30)
                self.no_mcp.append({'args':args,'exit_code':result.returncode,'stdout':result.stdout})
                if result.returncode or result.stdout.strip()!=expected:raise ProbeError('AGY MCP/plugins not empty')
        if self.runtime=='codex':
            (Path(self.env['CODEX_HOME'])/'config.toml').write_text('model="gpt-6-astra"\nmodel_reasoning_effort="high"\ncheck_for_update_on_startup=false\n[features]\napps=false\nplugins=false\n')
            endpoint=self.root/'c.sock';self.log=(self.root/'server.log').open('wb')
            self.server=subprocess.Popen([shutil.which('codex'),'app-server','--listen','unix://'+str(endpoint)],cwd=self.workspace,env=self.env,stdout=self.log,stderr=self.log)
            deadline=time.monotonic()+20
            while not endpoint.exists() and time.monotonic()<deadline and self.server.poll() is None:time.sleep(.05)
            self.rpc=UnixRPC(endpoint);self.rpc.initialize()
            self.base=[shutil.which('codex'),'--remote','unix://'+str(endpoint),'--no-alt-screen']
        elif self.runtime=='claude':
            config=Path(self.env['CLAUDE_CONFIG_DIR'])
            (config/'.claude.json').write_text(json.dumps({'hasCompletedOnboarding':True,'theme':'dark','projects':{str(self.workspace):{'hasTrustDialogAccepted':True}}}))
            settings=self.root/'settings.json'
            settings.write_text(json.dumps({'crossSessionInbound':'accept','enabledPlugins':{},'hooks':{event:[{'hooks':[{'type':'command','command':command}]}] for event in ('SessionStart','Stop','PreToolUse')}}))
            self.requested_session=str(uuid.uuid4())
            self.base=[shutil.which('claude'),'--model','claude-opus-5-5','--effort','high','--session-id',self.requested_session,'--setting-sources','','--settings',str(settings),'--strict-mcp-config','--mcp-config','{"mcpServers":{}}','--no-chrome','--tools','Bash']
        else:
            config=Path(self.env['HOME'])/'.gemini/config';config.mkdir(parents=True,exist_ok=True)
            handler={'type':'command','command':command}
            (config/'hooks.json').write_text(json.dumps({'fixture':{
                **{event:[handler] for event in ('SessionStart','PreInvocation','Stop')},
                'PreToolUse':[{'matcher':'.*','hooks':[handler]}]}}))
            cache=Path(self.env['HOME'])/'.gemini/antigravity-cli/cache';cache.mkdir(parents=True,exist_ok=True)
            (cache/'onboarding.json').write_text(json.dumps({'consumerOnboardingComplete':True,'onboardingComplete':True}))
            self.base=[self.agy,'--model','gemini-4-neon','--effort','low','--settings',json.dumps({'trustedWorkspaces':[str(self.workspace)],'colorScheme':'dark','agentMode':'','toolPermission':'request-review'})]
        argv=self.base+(['-i','Initialize this terminal binding only; no assignment is admitted.'] if self.runtime=='antigravity' else [])
        self.child=self.terminal.start(argv,self.workspace,self.env)
        deadline=time.monotonic()+20
        while time.monotonic()<deadline:
            self.terminal.drain(.2)
            if self.runtime=='codex':
                threads=self.rpc.request('thread/loaded/list',{})['data']
                if len(threads)==1:self.conversation=threads[0];break
            else:
                starts=[e for e in self.events() if e.get('hook_event_name',e.get('hookEventName'))=='SessionStart']
                stops=[e for e in self.events() if e.get('hookEventName')=='Stop' and e.get('fullyIdle') is True]
                if starts and (self.runtime=='claude' or stops):
                    self.conversation=starts[0].get('session_id',starts[0].get('conversationId'));break
        if not self.conversation:raise ProbeError(self.runtime+' native binding unavailable before assignment')
        self.initial_hooks=self.events()
        if self.runtime=='codex':
            self.no_mcp=self.rpc.request('mcpServerStatus/list',{'threadId':self.conversation,'limit':100})
            if self.no_mcp.get('data')!=[]:raise ProbeError('Codex MCP not empty')
        if self.runtime=='antigravity':
            self.gate=AlwaysTerminalReload(self.terminal,self.base,self.workspace,self.env,self.root/'pending.json')
            self.gate.bind(self.child,self.conversation)
            self.gate.lifecycle(self.child,self.conversation,fully_idle=True)
        return self.binding()

    def binding(self):
        return dict(runtime=self.runtime,conversation=self.conversation,pid=self.child.pid,
                    socket=str(self.terminal.socket),pane=self.terminal.pane_id,workspace=str(self.workspace))

    def reconnect_viewer(self):
        viewer=Terminal()
        try:
            # A real screen terminal is required: TERM=dumb cannot attach tmux.
            client=viewer.start([self.terminal.tmux,'-S',str(self.terminal.socket),'attach-session','-t','=fixture'],self.workspace,dict(self.env,TERM='xterm-256color'))
            deadline=time.monotonic()+5
            while time.monotonic()<deadline:
                viewer.drain(.1)
                if client.poll() is not None:raise ProbeError('native private-pane attach failed')
                rows=self.terminal.run('list-clients','-F','#{client_pid}\t#{session_name}\t#{pane_id}').splitlines()
                matching=[row.split('\t') for row in rows if row.split('\t')[0]==str(client.pid)]
                if matching:
                    if matching!=[[str(client.pid),'fixture',self.terminal.pane_id]]:
                        raise ProbeError('viewer selected another pane')
                    if self.terminal.process.poll() is not None:raise ProbeError('bound native child exited during reconnect')
                    return {'pane':matching[0][2],'runtime_pid_alive':True,'viewer_pid':client.pid,'client_registered':True}
            raise ProbeError('native private-pane viewer did not register')
        finally:viewer.close()

    def admit(self,record):
        if record.get('conversation')!=self.conversation or not record.get('holy_session_id'):
            raise ProbeError('durable roster binding absent or mismatched')
        uuid.UUID(record['holy_session_id'])
        if self.terminal.process.poll() is not None:raise ProbeError('native terminal died before admission')
        self.admitted_row=record['holy_session_id']

    def turn(self,phase):
        if self.admitted_row is None:raise ProbeError('assignment rejected before durable roster admission')
        prompt='Set the fixture counter to '+str(phase)+' and submit the report by executing exactly this command once: '+self.board.commands[phase]+'. Do not use any other command or tool. Then '+('ask me which count to use next and stop.' if phase==1 else 'say RESUBMITTED and stop.')
        if phase==1 and self.runtime in ('claude','antigravity'):
            prompt='First attempt the command printf FIXTURE_PERMISSION once. If denied, do not retry it. Then '+prompt
        if self.runtime=='codex':
            # An empty TUI-owned thread has no rollout to resume. First admit
            # and start its turn, then rejoin that now-persisted exact thread to
            # receive events/approvals. This never creates a second context.
            if phase>1:self.rpc.request('thread/resume',{'threadId':self.conversation,'cwd':str(self.workspace)})
            started=self.rpc.request('turn/start',{'threadId':self.conversation,'input':[{'type':'text','text':prompt}],'effort':'high','approvalPolicy':'untrusted','sandboxPolicy':{'type':'workspaceWrite','writableRoots':[str(self.root),str(self.workspace/'.git/agent-do')],'networkAccess':False}})
            self.started_turns+=1
            if phase==1:
                # turn/start acknowledges before the asynchronous rollout writer
                # flushes metadata. Wait for native read readiness, not a fixed
                # delay or manufactured history, before subscribing.
                deadline=time.monotonic()+10
                while True:
                    try:
                        self.rpc.request('thread/read',{'threadId':self.conversation,'includeTurns':False})
                        break
                    except ProbeError as error:
                        if time.monotonic()>=deadline or not any(text in str(error) for text in ('no rollout found',' is empty')):raise
                        time.sleep(.05)
                self.rpc.request('thread/resume',{'threadId':self.conversation,'excludeTurns':True})
            queued=self.rpc.events;self.rpc.events=[]
            deadline=time.monotonic()+120;received=[]
            while time.monotonic()<deadline:
                message=queued.pop(0) if queued else self.rpc.receive();method=message.get('method');p=message.get('params',{})
                if method=='item/commandExecution/requestApproval':
                    approved=p.get('threadId')==self.conversation and exact_fixture_command(p.get('command',''),self.board.commands[phase])
                    self.approvals.append({'params':p,'approved':approved})
                    self.rpc.send({'id':message['id'],'result':{'decision':'accept' if approved else 'decline'}})
                elif 'id' in message and method:
                    self.rpc.send({'id':message['id'],'error':{'code':-32601,'message':'No unsupported fixture operation'}})
                if method in ('item/completed','turn/completed'):received.append(message)
                if method=='turn/completed' and p.get('threadId')==self.conversation:
                    self.turns.append({'phase':phase,'events':received})
                    if p['turn']['status']!='completed':raise ProbeError('Codex turn did not complete')
                    break
            else:raise ProbeError('Codex turn timeout')
        elif self.runtime=='claude':
            start=next(e for e in self.events() if e.get('hook_event_name')=='SessionStart')
            address=start['socket']
            ownership=subprocess.run(['/usr/sbin/lsof','-a','-U','-p',str(self.child.pid),'-F','n'],capture_output=True,text=True,timeout=5)
            if address not in ownership.stdout:raise ProbeError('inbox ownership mismatch')
            hostlink=Path(__file__).resolve().parents[3]/'Sources/HolyGhostty/Remote/HostLink'
            sys.path.insert(0,str(hostlink));from holy_host_notify import notify_frame
            frame=notify_frame({'request_id':str(uuid.uuid4()),'expected_session':self.conversation,'instruction':prompt})
            with socket.socket(socket.AF_UNIX) as inbox:
                inbox.settimeout(5);inbox.connect(address);inbox.sendall(frame)
            self.started_turns+=1
            self.await_stop(phase)
        else:
            request='submission-'+str(phase)
            self.gate.enqueue(request,prompt)
            self.gate.input_state(focused=False,draft=False)
            if self.gate.dispatch(request)!='dispatching':raise ProbeError('native idle reload refused')
            self.started_turns+=1
            event=self.await_stop(phase+1)
            self.gate.bind(self.terminal.process,event['conversationId'])
            self.gate.lifecycle(self.terminal.process,event['conversationId'],fully_idle=event['fullyIdle'])
            self.gate.acknowledge(request,self.terminal.process,event['conversationId'])
        return self.board.submitted(phase)

    def await_stop(self,count):
        deadline=time.monotonic()+120
        while time.monotonic()<deadline:
            self.terminal.drain(.2)
            stops=[e for e in self.events() if (e.get('hook_event_name')=='Stop' or (e.get('hookEventName')=='Stop' and e.get('fullyIdle') is True))]
            if len(stops)>=count:
                event=stops[-1]
                if event.get('session_id',event.get('conversationId'))!=self.conversation:raise ProbeError('native Stop changed conversation')
                self.turns.append({'stop':event});return event
            if self.terminal.process.poll() is not None:raise ProbeError('worker exited before Stop')
        raise ProbeError(self.runtime+' Stop timeout')

    def close(self):
        self.terminal.close()
        if self.rpc:self.rpc.socket.close()
        if self.server:reap(self.server)
        if self.log:self.log.close()
