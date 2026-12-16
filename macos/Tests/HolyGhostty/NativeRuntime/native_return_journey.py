#!/usr/bin/env python3
"""Explicit bounded 3-worker/1-lead native fixture, at most two turns per context."""
import argparse
import contextlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
from native_worker_fixture import NativeWorker
from native_runtime_probe import ProbeError, optional_binary
from signed_native_fixture import signed_fixture


def lead_turn(rpc,thread,workers,phase,evidence):
    prompt=('Review the submitted fixture counter reports using fixture_review. Each count must be 2. If the reports show 1, request corrections using fixture_corrections and stop.' if phase==1 else 'The workers have resubmitted. Read the reports again using fixture_review and state whether every counter is now 2. Do not request another correction.')
    rpc.request('turn/start',{'threadId':thread,'input':[{'type':'text','text':prompt}],'effort':'high'})
    turn={'phase':phase,'callbacks':[]};evidence.setdefault('lead_turns',[]).append(turn)
    deadline=time.monotonic()+120
    while time.monotonic()<deadline:
        message=rpc.receive();method=message.get('method');params=message.get('params',{})
        if method=='item/tool/call':
            if params.get('threadId')!=thread:raise ProbeError('lead callback identity mismatch')
            name=params['tool']
            if name=='fixture_review':
                data=[]
                for worker in workers:
                    review=worker.board.review(phase)
                    data.append({'runtime':worker.runtime,'counter':int((worker.workspace/'counter.txt').read_text()),'report':(worker.workspace/('report-'+str(phase)+'.md')).read_text(),'canonical_report':review})
            elif name=='fixture_corrections' and phase==1:
                data=[{'runtime':w.runtime,'drop':w.board.correction()} for w in workers]
                evidence['corrections']=data
            else:raise ProbeError('unsupported lead operation')
            turn['callbacks'].append({'tool':name,'result':data})
            rpc.send({'id':message['id'],'result':{'success':True,'contentItems':[{'type':'inputText','text':json.dumps(data)}]}})
        elif 'id' in message and method:
            rpc.send({'id':message['id'],'error':{'code':-32601,'message':'Only fixture review tools are allowed'}})
        if method=='item/completed' and params.get('item',{}).get('type')=='agentMessage':turn.setdefault('messages',[]).append(params['item'])
        if method=='turn/completed' and params.get('threadId')==thread:
            turn['status']=params['turn']['status']
            if turn['status']!='completed':raise ProbeError('lead review did not complete')
            return
    raise ProbeError('lead review timeout')


def run(repository,quiet_output):
    evidence={'managed_conversation_acceptance':False,'workers':[]}
    if not optional_binary('agy'):
        return dict(evidence, skipped='optional agy binary unavailable', model_turns_started=0)
    workers=[];roots=[]
    with tempfile.TemporaryDirectory(prefix='holy-native-admission-') as folder:
        control=Path(folder).resolve()
        with contextlib.ExitStack() as stack:
            try:
                for runtime in ('codex','claude','antigravity'):
                    root,env=stack.enter_context(signed_fixture(runtime,Path.home()));roots.append(root)
                    worker=NativeWorker(runtime,root,env);workers.append(worker);stack.callback(worker.close)
                    worker.start()
                manifest=control/'bindings.json'
                manifest.write_text(json.dumps([w.binding() for w in workers]))
                evidence['bindings_before_assignment']=json.loads(manifest.read_text())
                environment=dict(os.environ,HOLY_NATIVE_ROSTER_MANIFEST=str(manifest),TEST_RUNNER_HOLY_NATIVE_ROSTER_MANIFEST=str(manifest))
                command=['python3','scripts/test-holy-quiet-host.py','--output',quiet_output,'--derived-data','.dev/mn-523f53/DerivedData','--','-testPlan','HolyQuiet','-only-testing:GhosttyTests/HolyNativeRuntimeProbeTests','-only-testing:GhosttyTests/HolyNativeRosterBindingTests']
                log=(repository/quiet_output).with_suffix('.driver.log')
                with log.open('w') as stream:
                    result=subprocess.run(command,cwd=repository,env=environment,stdout=stream,stderr=subprocess.STDOUT,timeout=600)
                evidence['quiet']={'command':command,'exit_code':result.returncode,'log':str(log)}
                if result.returncode:raise ProbeError('quiet native roster validation failed; no assignments admitted')
                admitted=json.loads((control/'admitted.json').read_text())
                evidence['durable_admission']=admitted
                for worker in sorted(workers,key=lambda item: item.runtime!='antigravity'):
                    if admitted.get(worker.runtime,{}).get('conversation')!=worker.conversation:raise ProbeError('durable roster binding absent')
                    try:
                        worker.turn(1)
                    except ProbeError as error:
                        if 'before durable roster admission' not in str(error):raise
                        evidence.setdefault('unbound_assignment_rejections',[]).append(worker.runtime)
                    else:raise ProbeError('unbound provider thread accepted an assignment')
                    worker.admit(admitted[worker.runtime])
                    worker.viewer_receipt=worker.reconnect_viewer()
                    worker.turn(1)
                rpc=workers[0].rpc
                specs=[{'type':'function','name':name,'description':description,'inputSchema':{'type':'object','properties':{},'additionalProperties':False}} for name,description in [('fixture_review','Read the actual canonical Manna worker reports and counter files.'),('fixture_corrections','Create one real Coord correction action for each worker to revise to counter 2.')]]
                lead=rpc.request('thread/start',{'model':'gpt-6-astra','cwd':str(workers[0].workspace),'sandbox':'read-only','approvalPolicy':'on-request','dynamicTools':specs,'developerInstructions':'Review only these disposable fixture reports. Use only the provided fixture tools. Keep prose brief.','config':{'model_reasoning_effort':'high'}})['thread']['id']
                evidence['lead_thread']=lead
                lead_turn(rpc,lead,workers,1,evidence)
                if len(evidence.get('corrections',[]))!=3:raise ProbeError('lead did not request corrections')
                for worker in workers:
                    drop=next(d['drop'] for d in evidence['corrections'] if d['runtime']==worker.runtime)
                    reservation=worker.board.do('lead','coord','drop','wake',drop)
                    request=reservation.get('request',{}).get('id') or reservation.get('wake',{}).get('request_id')
                    if not request:
                        evidence['unexpected_reservation']=reservation
                        raise ProbeError('wake reservation schema not understood')
                    for reason in ('simulated focused terminal','simulated user draft present'):
                        worker.board.do('lead','coord','drop','wake',drop,'--request',request,'--waiting',reason)
                    # A fresh read after the monitor boundary recovers the durable
                    # request. Neither a pending reservation nor a draft sends input.
                    recovered=worker.board.do('lead','coord','drops','--wake')
                    evidence.setdefault('recovered_pending',[]).append(recovered)
                    worker.board.do('lead','coord','drop','wake',drop,'--request',request,'--dispatching','Exact owned native conversation '+worker.conversation+' verified idle; simulated focus and draft cleared')
                    worker.turn(2)
                    result=worker.board.do('lead','coord','drop','wake',drop,'--request',request,'--outcome','submitted','--evidence','Native same-conversation Stop and second canonical Manna report verified')
                    replay=worker.board.do('lead','coord','drop','wake',drop,'--request',request,'--outcome','submitted','--evidence','Replay of verified native receipt; no second delivery')
                    if replay.get('duplicate') is not True:raise ProbeError('completed delivery replay was not idempotent')
                    evidence.setdefault('delivery_replays',[]).append({'runtime':worker.runtime,'result':result,'replay':replay})
                evidence['lead_review_wakes']=[w.board.do('lead','coord','drops','--for-me') for w in workers]
                lead_turn(rpc,lead,workers,2,evidence)
                evidence['return_journey_completed']=True
            except Exception as error:evidence['failure']=str(error)
            finally:
                for worker in workers:
                    receipt={'runtime':worker.runtime,'conversation':worker.conversation,'turns_started':worker.started_turns,'turns':worker.turns,'approvals':worker.approvals,'hooks':worker.events(),'viewer':getattr(worker,'viewer_receipt',None),'no_mcp':getattr(worker,'no_mcp',None),'board_events':worker.board.events}
                    receipt['submissions']=[json.loads(p.read_text()) for p in sorted(worker.workspace.glob('submission-*.json'))]
                    receipt['coord_actors']=[json.loads(p.read_text()) for p in sorted(worker.workspace.glob('coord-*.json'))]
                    transcripts={e.get('transcriptPath',e.get('transcript_path')) for e in worker.events()}
                    receipt['native_transcripts']=[]
                    for name in sorted(path for path in transcripts if path):
                        path=Path(name).resolve()
                        if path.is_relative_to(worker.root) and path.is_file() and path.stat().st_size<=2_000_000:
                            receipt['native_transcripts'].append({'path':name,'content':path.read_text()})
                    if (worker.root/'pending.json').exists():receipt['reload_journal']=json.loads((worker.root/'pending.json').read_text())
                    if worker.terminal.server.poll() is None:receipt['terminal_output']=worker.terminal.drain(.1).decode(errors='replace')[-12000:]
                    evidence['workers'].append(receipt)
        for worker,receipt in zip(workers,evidence['workers']):
            receipt['owned_children']=[{'pid':p.pid,'exit_code':p.returncode} for p in worker.terminal.children]
            receipt['owned_server_exit']=worker.terminal.server.returncode
            receipt['owned_socket_removed']=not worker.terminal.socket.exists()
            receipt['provider_server_exit']=worker.server.returncode if worker.server else None
    evidence['temporary_state_removed']=all(not root.exists() for root in roots) and not control.exists()
    return evidence


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',required=True,type=Path)
    parser.add_argument('--quiet-output',default='.dev/mn-523f53/quiet-03')
    args=parser.parse_args()
    repository=Path(__file__).resolve().parents[4]
    with args.output.open('x') as stream:
        result=run(repository,args.quiet_output);json.dump(result,stream,indent=2);stream.write('\n')
    raise SystemExit(int('failure' in result))
