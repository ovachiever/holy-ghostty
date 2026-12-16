"""Owned private tmux pane for explicit native fixtures. Never uses the holy socket.

A tiny pane wrapper owns/reaps Popen children and accepts lifecycle operations
through private mode-0600 request files. It never writes to the child's stdin.
"""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import time
import uuid
from native_fixture_transport import reap
from native_runtime_probe import ProbeError


class PaneProcess:
    def __init__(self, terminal, pid, argv):
        self.terminal, self.pid, self.args = terminal, pid, argv
        self.returncode = None

    def poll(self):
        if self.returncode is not None:return self.returncode
        self.returncode = self.terminal.call('poll', pid=self.pid)['exit_code']
        return self.returncode

    def terminate(self):
        self.terminal.call('terminate', pid=self.pid)

    def kill(self):
        self.terminal.call('kill', pid=self.pid)

    def wait(self, timeout):
        deadline=time.monotonic()+timeout
        while time.monotonic()<deadline:
            code=self.poll()
            if code is not None:return code
            time.sleep(.02)
        raise subprocess.TimeoutExpired(self.args,timeout)


class PrivateTmuxTerminal:
    def __init__(self, root, environment):
        self.root=Path(root)/('pane-'+uuid.uuid4().hex[:6]);self.root.mkdir(mode=0o700)
        self.environment=environment
        # -S pins the exact private socket; its basename is also a valid Holy -L route.
        socket_directory=Path('/private/tmp')/('tmux-'+str(os.getuid()))
        socket_directory.mkdir(mode=0o700,exist_ok=True)
        self.socket=socket_directory/('holy-native-'+uuid.uuid4().hex[:12])
        self.tmux=shutil.which('tmux')
        self.process=None;self.children=[];self.output=bytearray()
        self.sequence=0
        self.log=(self.root/'server.log').open('wb')
        self.server=subprocess.Popen([self.tmux,'-D','-S',str(self.socket),'-f','/dev/null'],
                                     env=environment,stdout=self.log,stderr=self.log)
        deadline=time.monotonic()+5
        while not self.socket.exists() and time.monotonic()<deadline and self.server.poll() is None:time.sleep(.02)
        self.socket_identity=(self.socket.stat().st_dev,self.socket.stat().st_ino)
        command=shlex.join([sys.executable,'-B',str(Path(__file__).resolve()),'--wrapper',str(self.root)])
        self.run('new-session','-d','-s','fixture','-x','120','-y','40',command)
        identity=self.run('display-message','-p','-t','fixture','#{session_id}\t#{pane_id}\t#{pane_pid}\t#{pane_tty}').strip().split('\t')
        self.session_id,self.pane_id,self.wrapper_pid,self.tty=identity
        self.master=self.pane_id;self.slave=self.tty

    def run(self,*args):
        return subprocess.check_output([self.tmux,'-S',str(self.socket),*args],env=self.environment,text=True,timeout=5)

    def call(self,operation,**values):
        self.sequence+=1
        request=self.root/'request.json';response=self.root/'response.json'
        response.unlink(missing_ok=True)
        temporary=self.root/'request.new'
        with temporary.open('w') as stream:
            os.chmod(temporary,0o600);json.dump(dict(sequence=self.sequence,operation=operation,**values),stream)
        os.replace(temporary,request)
        deadline=time.monotonic()+7
        while time.monotonic()<deadline:
            if response.exists():
                result=json.loads(response.read_text())
                if result.get('sequence')==self.sequence:
                    if 'error' in result:raise ProbeError(result['error'])
                    return result
            if self.server.poll() is not None:raise ProbeError('private tmux exited')
            time.sleep(.02)
        raise ProbeError('private pane wrapper response timeout')

    def start(self,argv,root,environment):
        if self.process and self.process.poll() is None:raise ProbeError('second writer refused')
        response=self.call('start',argv=argv,cwd=str(root),environment=environment)
        self.process=PaneProcess(self,response['pid'],argv);self.children.append(self.process)
        return self.process

    def drain(self,seconds=.1):
        time.sleep(seconds)
        return self.run('capture-pane','-p','-S','-1000','-t',self.pane_id).encode()

    def close(self):
        try:
            for child in self.children:reap(child)
            self.call('close')
        finally:
            if self.server.poll() is None:
                self.run('kill-server')
                self.server.wait(timeout=5)
            self.log.close()
            if self.socket.exists():
                info=self.socket.stat()
                if (info.st_dev,info.st_ino)!=self.socket_identity:
                    raise ProbeError('owned private socket was replaced; cleanup refused')
                self.socket.unlink()


def wrapper(root):
    children={};live=None
    try:
        deadline=time.monotonic()+900
        while time.monotonic()<deadline:
            request=root/'request.json'
            if not request.exists():time.sleep(.02);continue
            value=json.loads(request.read_text());request.unlink()
            response={'sequence':value['sequence']}
            try:
                op=value['operation']
                if op=='start':
                    if live and live.poll() is None:raise ProbeError('second writer refused')
                    env=value['environment'];env.update(TMUX=os.environ['TMUX'],TMUX_PANE=os.environ['TMUX_PANE'])
                    live=subprocess.Popen(value['argv'],cwd=value['cwd'],env=env)
                    children[live.pid]=live;response['pid']=live.pid
                elif op=='close':
                    for child in children.values():reap(child)
                else:
                    child=children[value['pid']]
                    if op=='poll':response['exit_code']=child.poll()
                    elif op=='terminate':child.terminate()
                    elif op=='kill':child.kill()
                    else:raise ProbeError('unsupported wrapper operation')
            except Exception as error:response['error']=str(error)
            tmp=root/'response.new';tmp.write_text(json.dumps(response));os.replace(tmp,root/'response.json')
            if value['operation']=='close':break
    finally:
        for child in children.values():reap(child)


if __name__=='__main__':
    if len(sys.argv)!=3 or sys.argv[1]!='--wrapper':raise SystemExit(2)
    wrapper(Path(sys.argv[2]))
