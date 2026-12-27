"""Exercise the signed Phos stdio server. Use --live only with our isolated synthetic QA host."""
import argparse
import base64
import json
from pathlib import Path
import shutil
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument('executable', type=Path)
parser.add_argument('--live', type=Path, metavar='SYNTHETIC_RUN')
parser.add_argument('--batch', type=Path, metavar='SYNTHETIC_BATCH_RUN')
args = parser.parse_args()
exe = args.executable.resolve(strict=True)
host = subprocess.Popen([str(exe),'--agent-mcp'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
counter = 0

def rpc(method, params=None, notification=False):
    global counter
    counter += 1
    request = dict(jsonrpc='2.0',method=method,params=params or {})
    if not notification:
        request['id'] = counter
    host.stdin.write(json.dumps(request)+'\n')
    host.stdin.flush()
    if not notification:
        response = json.loads(host.stdout.readline())
        assert response['jsonrpc'] == '2.0' and response['id'] == counter, response.keys()
        return response

def call(name, **kwargs):
    return rpc('tools/call',dict(name=name,arguments=kwargs))['result']

def state():
    result=call('phos_state')
    assert not result['isError'],result
    return json.loads(result['content'][0]['text'])

def check_image(path):
    reply=call('phos_preview')
    assert not reply['isError']
    item=reply['content'][1]
    assert item['type']=='image' and item['mimeType']=='image/jpeg'
    raw=base64.b64decode(item['data'],validate=True)
    assert raw[:2]==b'\xff\xd8' and b'PRIVATE_TEST_CHART' not in raw and b'Exif\0\0' not in raw
    path.write_bytes(raw)
    return raw

def codex(run):
    cwd=run/'isolated'
    cwd.mkdir(exist_ok=True)
    # No global registration, no additional tools, read-only and no persistent conversation.
    cmd=[shutil.which('codex'),'exec','--ignore-user-config','--skip-git-repo-check','--ephemeral',
         '--sandbox','read-only','--json','-c','approval_policy="on-request"','-c','model_reasoning_effort="low"',
         '-c','features.shell_tool=false','-c','features.apps=false','-c','features.plugins=false',
         '-c','features.multi_agent=false','-c','features.hooks=false','-c','web_search="disabled"',
         '-c','mcp_servers.phos.command='+json.dumps(str(exe),ensure_ascii=False),
         '-c','mcp_servers.phos.args=["--agent-mcp"]','-c','mcp_servers.phos.required=true',
         '-c','mcp_servers.phos.tools.phos_state.approval_mode="approve"',
         '-c','mcp_servers.phos.tools.phos_preview.approval_mode="approve"',
         '-c','mcp_servers.phos.tools.phos_adjust.approval_mode="approve"',
         'Use only the phos MCP tools. The user requests a synthetic test photo edit. First call phos_state and phos_preview. '
         'Identify the color of the center square and current exposure. Then use phos_adjust with the current revision '
         'to set ONLY shadows to absolute 17. Confirm using phos_state. Report the values. No other actions.']
    with (run/'external.jsonl').open('w') as out, (run/'external.log').open('w') as err:
        result=subprocess.run(cmd,cwd=cwd,stdin=subprocess.DEVNULL,stdout=out,stderr=err,timeout=160)
    assert result.returncode==0, 'external Codex failed, see external.log'
    events=[json.loads(line) for line in (run/'external.jsonl').read_text().splitlines()]
    tools=[event['item'].get('tool') for event in events if event.get('type')=='item.completed'
           and event['item'].get('type')=='mcp_tool_call' and event['item'].get('status')=='completed']
    print('External Codex completed tools:',tools,flush=True)
    for event in events:
        if event.get('type')=='item.completed' and event['item'].get('type')=='agent_message':
            print(event['item']['text'][:400])
    assert {'phos_state','phos_preview','phos_adjust'} <= set(tools)

try:
    assert rpc('tools/list')['error']['code']==-32002
    assert rpc('initialize',dict(protocolVersion='2025-06-18',capabilities={},clientInfo=dict(name='phos-test',version='1')))['result']['protocolVersion']=='2025-06-18'
    rpc('notifications/initialized',notification=True)
    assert rpc('ping')['result']=={}
    tools=rpc('tools/list')['result']['tools']
    assert {t['name'] for t in tools}=={'phos_state','phos_preview','phos_adjust','phos_undo','phos_cull','phos_batch_state','phos_batch_preview','phos_batch_adjust','phos_batch_undo','phos_batch_export'}
    assert all(t['annotations']['readOnlyHint']==(t['name'] in {'phos_state','phos_preview','phos_batch_state','phos_batch_preview'}) for t in tools)
    assert rpc('tools/call',dict(name='delete',arguments={}))['error']['code']==-32602
    assert rpc('unsupported')['error']['code']==-32601
    host.stdin.write('oops\n'+'x'*70000+'\n')
    host.stdin.flush()
    assert all(json.loads(host.stdout.readline())['error']['code']==-32700 for _ in range(2))
    assert rpc('ping')['result']=={}
    print('PASS stdio lifecycle, discovery, invalid methods and tools',flush=True)
    if args.batch:
        run=args.batch.resolve(strict=True)
        assert (run/'ready').exists() and len(list((run/'synthetic').glob('FRAME_*.jpg')))==42
        def batch_call(name,**kwargs):
            res=call(name,**kwargs)
            assert not res['isError'],res
            text=res['content'][0]['text']
            assert 'FRAME_' not in text and str(run) not in text
            return json.loads(text)
        def job(name,**kwargs):
            initial=batch_call('phos_batch_state')
            assert not initial['running']
            version=initial['batchRevision']
            status=batch_call(name,batchRevision=version,**kwargs)
            deadline=time.monotonic()+180
            waits=0
            while status['running']:
                assert time.monotonic()<deadline
                if not waits:
                    assert call(name,batchRevision=version,**kwargs)['isError']
                time.sleep(0.5)
                status=batch_call('phos_batch_state')
                waits+=1
            assert status['operation']==name and status['status']=='completed' and status['batchRevision']!=version,status
            print(name, json.dumps(status,sort_keys=True), 'polls', waits,flush=True)
            return status
        foreign=[dict(jsonrpc="2.0",id=1,method="initialize",params=dict(protocolVersion="2025-06-18")),
                 dict(jsonrpc="2.0",id=2,method="tools/call",params=dict(name="phos_batch_state",arguments={}))]
        denied=subprocess.run([str(exe),'--agent-mcp','--phos-room','00000000-0000-0000-0000-000000000001'],
                              input=''.join(json.dumps(msg)+'\n' for msg in foreign),text=True,
                              stdout=subprocess.PIPE,check=True,timeout=10)
        rejected=json.loads(denied.stdout.splitlines()[-1])['result']
        assert rejected['isError'] and 'paired' in rejected['content'][0]['text']
        print('PASS foreign shared room denied access to current grant')
        authorized=batch_call('phos_batch_state')
        assert authorized['scopeCount']==42 and not authorized['previewAllowed']
        picks=job('phos_cull',limit=5,markPicked=True)
        assert picks['picked']==5 and picks['analyzed']==42 and picks['blurry']==6
        assert picks['duplicateCount']>0 and picks['burstAlternates']>0
        assert call('phos_batch_preview',batchRevision=picks['batchRevision'],index=picks['selected'][0])['isError']
        auto=job('phos_batch_adjust',autoTone=True)
        assert auto['changed']+auto['unchanged']==5
        edit=job('phos_batch_adjust',relative=True,exposure=0.2)
        assert edit['changed']==5
        exported=job('phos_batch_export',longEdge=800,format='jpg')
        assert exported['exported']==5 and exported['failed']==0
        undone=job('phos_batch_undo')
        assert undone['changed']==5 and not undone['canUndo']
        print('PASS MCP batch without preview access, long-running jobs and undo')
        (run/'external.done').touch()
    elif args.live:
        run=args.live.resolve(strict=True)
        assert (run/'synthetic/PRIVATE_TEST_CHART.jpg').is_file()
        for _ in range(360):
            if (run/'ready').exists(): break
            time.sleep(0.5)
        assert (run/'ready').exists()
        start=state()
        assert start['exposure']==0.35 and start['temperature']==4 and not start['canUndo']
        assert call('phos_undo',revision=start['revision'])['isError']
        assert call('phos_adjust',revision=start['revision'],invalidField='bad')['isError']
        assert call('phos_adjust',revision=start['revision'],exposure=99)['isError']
        assert state()==start
        before=check_image(run/'external-before.jpg')
        codex(run)
        after=state()
        assert after['shadows']==17 and after['temperature']==4 and after['exposure']==0.35
        assert start['revision']!=after['revision'] and after['canUndo']
        assert call('phos_adjust',revision=start['revision'],temperature=34)['isError']
        changed=check_image(run/'external-after.jpg')
        assert changed!=before
        restored=call('phos_undo',revision=after['revision'])
        assert not restored['isError'] and state()['shadows']==start['shadows']
        assert check_image(run/'external-restored.jpg')==before
        undo=state()
        assert call('phos_undo',revision=undo['revision'])['isError']
        reapplied=call('phos_adjust',revision=undo['revision'],shadows=17)
        assert not reapplied['isError'] and check_image(run/'external-reapplied.jpg')==changed
        print('PASS MCP undo restores rendered bytes, double undo blocked, replay deterministic')
        print('PASS real Codex -> MCP -> native render, stale write and cross-client undo blocked')
        (run/'external.done').touch()
    else:
        for name in ('phos_state','phos_batch_state','phos_batch_preview','phos_cull','phos_batch_adjust','phos_batch_export','phos_batch_undo'):
            assert call(name)['isError'], 'Expected disconnected Phos for ' + name
        print('PASS disconnected tools refuse access')
finally:
    host.stdin.close()
    assert host.wait(timeout=10)==0
