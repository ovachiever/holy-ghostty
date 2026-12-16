"""Real disposable Manna/Coord operations for the bounded native return journey."""
import json
import os
from pathlib import Path
import secrets
import shlex
import shutil
import subprocess
import sys
from native_runtime_probe import ProbeError


class NativeBoard:
    def __init__(self, root, workspace, environment, runtime):
        self.root,self.workspace=Path(root),Path(workspace)
        self.binary=shutil.which('agent-do')
        self.worker=dict(environment,MANNA_SESSION_ID='fixture-'+runtime+'-'+secrets.token_hex(6),MANNA_SESSION_TOKEN=secrets.token_hex(32))
        self.lead=dict(environment,MANNA_SESSION_ID='fixture-lead-'+secrets.token_hex(6),MANNA_SESSION_TOKEN=secrets.token_hex(32))
        self.events=[]
        self.command(['/usr/bin/git','init','-q'],self.worker)
        self.command([self.binary,'manna','init'],self.worker)
        created=self.do('worker','manna','create','Native fixture counter','Submit count 1, then apply the lead correction to count 2. Disposable proof only.')
        self.issue=created['issue']['id']
        self.command([self.binary,'manna','claim',self.issue],self.worker)
        if self.do('worker','manna','show',self.issue)['issue']['claimed_by']!=self.worker['MANNA_SESSION_ID']:
            raise ProbeError('disposable claim identity mismatch')
        self.worker_agent=self.do('worker','coord','touch')['agent']['agent_id']
        self.lead_agent=self.do('lead','coord','touch')['agent']['agent_id']
        self.action=self.root/'board_action.py'
        self.action.write_text('''import json,os,subprocess,sys
from pathlib import Path
phase=int(sys.argv[1])
if phase not in (1,2):raise SystemExit(2)
settings=json.loads(Path(__file__).with_name("board.json").read_text())
workspace=Path(settings["workspace"])
report=workspace/("report-"+str(phase)+".md")
(workspace/"counter.txt").write_text(str(phase)+"\\n")
report.write_text("# Native worker report\\n\\nCounter: "+str(phase)+"\\n")
actor=subprocess.run([settings["binary"],"coord","touch","--json"],cwd=workspace,capture_output=True,text=True,timeout=20)
if actor.returncode:print(actor.stderr);print(actor.stdout);raise SystemExit(actor.returncode)
(workspace/("coord-"+str(phase)+".json")).write_text(actor.stdout)
args=[settings["binary"],"manna","submit",settings["issue"],"--report",str(report),"--json"]
p=subprocess.run(args,cwd=workspace,capture_output=True,text=True,timeout=20)
if p.returncode:print(p.stderr);print(p.stdout);raise SystemExit(p.returncode)
d=json.loads(p.stdout)
(workspace/("submission-"+str(phase)+".json")).write_text(json.dumps(d))
if phase==2:
 subprocess.run([settings["binary"],"coord","drop","add",str(report),"--for",settings["lead"],"--action","--note","Revised count 2 submitted; resume review.","--json"],cwd=workspace,capture_output=True,timeout=20,check=True)
 if settings.get("correction"):
  subprocess.run([settings["binary"],"coord","drop","ack",settings["correction"],"--json"],cwd=workspace,capture_output=True,timeout=20,check=True)
print("Native Manna submission recorded, count",phase)
''')
        (self.root/'board.json').write_text(json.dumps({'workspace':str(workspace),'binary':self.binary,'issue':self.issue,'lead':self.lead_agent}))
        self.commands={phase:shlex.join([sys.executable,str(self.action),str(phase)]) for phase in (1,2)}

    def command(self,argv,environment):
        p=subprocess.run(argv,cwd=self.workspace,env=environment,capture_output=True,text=True,timeout=25)
        if p.returncode:raise ProbeError('isolated command failed: '+str(argv[1:4])+': '+p.stdout[:500]+p.stderr[:500])
        return p.stdout

    def do(self,role,*args):
        value=json.loads(self.command([self.binary,*args,'--json'],getattr(self,role)))
        if value.get('success') is False:raise ProbeError('isolated operation refused')
        self.events.append({'role':role,'command':list(args),'result':value})
        return value

    def submitted(self,phase):
        path=self.workspace/('submission-'+str(phase)+'.json')
        if not path.exists():raise ProbeError('native worker did not execute manna submit')
        if (self.workspace/'counter.txt').read_text().strip()!=str(phase):raise ProbeError('worker revision missing')
        actor=json.loads((self.workspace/('coord-'+str(phase)+'.json')).read_text())['agent']['agent_id']
        if phase==2 and actor!=self.worker_agent:raise ProbeError('native Coord worker identity changed across correction')
        self.worker_agent=actor
        return json.loads(path.read_text())

    def review(self,phase):
        self.submitted(phase)
        return self.do('lead','manna','show',self.issue,'--report')

    def correction(self):
        path=self.workspace/'correction.md'
        path.write_text('Lead review: change counter to 2 and resubmit.\n')
        drop=self.do('lead','coord','drop','add',str(path),'--for',self.worker_agent,'--action','--note','Change count to 2 and resubmit.')
        settings_path=self.root/'board.json'
        settings=json.loads(settings_path.read_text());settings['correction']=drop['drop']['id']
        settings_path.write_text(json.dumps(settings))
        return drop['drop']['id']

    def receipt(self):
        return {'issue':self.issue,'worker_agent':self.worker_agent,'lead_agent':self.lead_agent,
                'submissions':[self.submitted(p) for p in (1,2)],'events':self.events}
