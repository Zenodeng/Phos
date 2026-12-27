"""Run the real WorkBuddy MCP client against Phos, using a local scripted model.

Same isolation pattern as Nexus Code's qa/check_clients.py. There is no cloud
inference or login, and no access to user conversations or personal photos.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time

exe, host, root = (Path(v).resolve(strict=True) for v in sys.argv[1:4])
app = sys.argv[4]
assert app in ('WorkBuddy', 'WorkBuddy AI')
profile = '.workbuddy' if app == 'WorkBuddy' else '.workbuddy-ai'
cli = Path('/Applications') / (app + '.app') / 'Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs'
nodes = sorted((Path.home() / profile / 'binaries/node/versions').glob('*/bin/node'))
node = str(nodes[-1]) if nodes else shutil.which('node')
assert node and cli.is_file(), 'WorkBuddy and Node are required for this optional integration suite'
assert not (root / 'relay.json').exists() and os.getenv('PHOS_WORKFLOW_TEST') in ('buddy','direct')
direct = os.getenv('PHOS_WORKFLOW_TEST') == 'direct'
assert not (Path('/private/tmp') / ('phos-agent-' + str(os.getuid())) / 'session.sock').exists(), 'Disconnect other sessions first'
names = ['phos_chat_read','phos_chat_reply','phos_batch_state','phos_cull','phos_batch_adjust','phos_batch_export']
qualified = ['mcp__phos__' + name for name in names]


def wait_for(name):
    until = time.monotonic() + 45
    while not (root / name).exists():
        assert phos.poll() is None and time.monotonic() < until, 'QA host failed to create ' + name
        time.sleep(0.1)


def single(name, args, error=False):
    done = subprocess.run([str(exe), '--agent-call', name], input=json.dumps(args) + '\n',
                          text=True, capture_output=True, timeout=10)
    value = json.loads(done.stdout)
    assert bool(done.returncode) == error and value.get('isError', False) == error
    return value


def invoke(tool, **args):
    args['shareID'] = share
    return single(tool,args)['content'][0]['text']


def protocol():
    # Verify the exact menu config, without depending on the user's installed path.
    config = json.loads(session['config'])['mcpServers']['phos']
    assert config == dict(type='stdio', command=str(host), args=['--agent-mcp','--phos-chat'])
    config['command'] = str(exe)
    example = json.loads((Path(__file__).resolve().parents[1] / 'Docs/Phos-MCP.json').read_text())['mcpServers']['phos']
    assert example == dict(config,command='/Applications/Phos.app/Contents/MacOS/Phos')
    scoped = single('tools/list', {})['tools']
    assert len(scoped) == 12 and all('shareID' in t['inputSchema']['required'] for t in scoped)
    assert all(t['inputSchema']['additionalProperties'] is False for t in scoped)
    for mode in ([], ['--phos-chat']):
        requests = [dict(jsonrpc='2.0', id=1, method='initialize', params=dict(protocolVersion='2025-06-18')),
                    dict(jsonrpc='2.0', id=2, method='tools/list'),
                    dict(jsonrpc='2.0', id=3, method='tools/call', params=dict(name='phos_chat_read', arguments={})),
                    dict(jsonrpc='2.0', id=4, method='tools/call', params=dict(name='phos_state',arguments={}))]
        output = subprocess.run([str(exe),'--agent-mcp'] + mode,
                                input=''.join(json.dumps(msg)+'\n' for msg in requests),text=True,
                                capture_output=True,check=True,timeout=10)
        rows = [json.loads(line) for line in output.stdout.splitlines()]
        catalog = rows[1]['result']['tools']
        assert len(catalog) == (12 if mode else 10)
        if mode:
            assert [x['name'] for x in catalog] == [x['name'] for x in scoped]
            assert rows[2]['result']['isError'] and catalog[0]['annotations']['readOnlyHint']
        else:
            assert rows[2]['error']['code'] == -32602
        assert rows[3]['result']['isError']
    print('PASS separate MCP catalogs and missing shareID denied')
    for invalid in ({'shareID':session['old']},{'shareID':'x'},{'shareID':share,'waitSeconds':21},
                    {'shareID':share,'waitSeconds':True},{'shareID':share,'other':1}):
        single('phos_chat_read',invalid,True)
    single('phos_state',dict(shareID=share),True)
    single('phos_batch_state',dict(shareID=share),True)
    single('phos_chat_reply',dict(shareID=share,chatRevision='invalid',answer='invalid'),True)
    initial = json.loads(invoke('phos_chat_read'))
    single('phos_chat_reply',dict(shareID=share,chatRevision=initial['chatRevision'],answer='invalid',userText='replace'),True)
    assert json.loads(invoke('phos_chat_read')) == initial
    print('PASS expired room, malformed requests and text-only photo access denied')
    return json.dumps({'mcpServers':{'phos':config}})


class LocalModel(BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if self.path != '/chat/completions' or 'messages' not in req:
            self.send_error(404)
            return
        try:
            tools = {t['function']['name'] for t in req['tools']}
            assert tools == {'ToolSearch','DeferExecuteTool'},tools
            results = [m['content'] for m in req['messages'] if m['role']=='tool']
            if direct and not results:
                ids = re.findall(r'shareID=([A-F0-9-]{36})',json.dumps(req['messages']))
                assert len(ids) == 1 and ids[0] not in self.server.previous
                assert 'PRIVATE_' not in json.dumps(req['messages']) and str(root) not in json.dumps(req['messages'])
                self.server.previous.append(ids[0])
                self.server.asked = []
                stage = len(self.server.previous)
                assert stage <= 3
                if stage == 1:
                    self.server.flow = iter_failure()
                else:
                    self.server.flow = flow(stage == 2, fallback=stage == 2)
                print('PASS Phos started an isolated WorkBuddy client, request',stage)
            assert len(results) == len(self.server.asked)
            value = results[-1] if results else None
            if value is not None:
                assert 'PRIVATE_' not in value and 'FRAME_' not in value and str(root) not in value
            action = self.server.flow.send(value)
            if isinstance(action,str):
                delta, code = dict(role='assistant',content=action),'stop'
                self.server.last = action
                if direct:
                    self.server.replies.append(action)
            else:
                name, args = action
                if name == 'ToolSearch':
                    tool, payload = name, dict(tool_names=qualified)
                else:
                    assert name in names
                    self.server.asked.append(name)
                    tool = 'DeferExecuteTool'
                    grant = self.server.previous[-1] if direct else share
                    payload = dict(toolName='mcp__phos__'+name,params=dict(args,shareID=grant))
                if name == 'ToolSearch':
                    self.server.asked.append(name)
                call = dict(index=0,type='function',id='call_'+str(len(self.server.asked)),
                            function=dict(name=tool,arguments=json.dumps(payload)))
                delta, code = dict(role='assistant',tool_calls=[call]),'tool_calls'
        except Exception as error:
            self.server.failure = type(error).__name__ + ' in ' + str(self.server.asked[-1:])
            delta, code = dict(role='assistant',content='FAIL'),'stop'
        self.send_response(200)
        self.send_header('Content-Type','text/event-stream')
        self.end_headers()
        for chunk,reason in [(delta,None),({},code)]:
            event = dict(id='chatcmpl-local',object='chat.completion.chunk',model=req['model'],
                         choices=[dict(index=0,delta=chunk,finish_reason=reason)])
            self.wfile.write(('data: '+json.dumps(event)+'\n\n').encode())
        self.wfile.write(b'data: [DONE]\n\n')


def iter_failure():
    # A final text with no successful read must never be trusted as the reply.
    yield 'NO_PICKUP'


def flow(initial, fallback=False):
    catalog = yield 'ToolSearch', {}
    assert all(t in catalog for t in qualified)
    snapshot = json.loads((yield 'phos_chat_read',{}))
    assert snapshot['photoAccess'] != initial
    if initial:
        assert not snapshot['history'] and '杉影' in snapshot['pending']
        answer = '杉影'
    else:
        assert snapshot['history'][-1]['user'] == '测试温度设为 9。'
        assert snapshot['history'][0]['assistant'] == '杉影'
        assert '五张' in snapshot['pending'] and '已撤回' not in json.dumps(snapshot,ensure_ascii=False)
        state = json.loads((yield 'phos_batch_state',{}))
        assert state['scopeCount'] == 42 and not state['previewAllowed']
        for name,args in [('phos_cull',dict(limit=5,markPicked=True)),
                          ('phos_batch_adjust',dict(temperature=9)),
                          ('phos_batch_export',dict(longEdge=800,format='jpg'))]:
            rev = state['batchRevision']
            state = json.loads((yield name,dict(args,batchRevision=rev)))
            while state['running']:
                time.sleep(0.7)
                state = json.loads((yield 'phos_batch_state',{}))
            assert state['operation'] == name and state['status'] == 'completed' and state['batchRevision'] != rev
            assert len(state['selected']) == 5
            if name == 'phos_cull':
                assert state['analyzed'] == 42 and state['picked'] == 5
            if name == 'phos_batch_adjust':
                assert state['changed'] == 5
            if name == 'phos_batch_export':
                assert state['exported'] == 5 and state['failed'] == 0
            print(name, json.dumps(state,sort_keys=True))
        answer = '杉影，已导出 5 张。'
    if fallback:
        yield answer
        return
    receipt = yield 'phos_chat_reply',dict(chatRevision=snapshot['chatRevision'],answer=answer)
    assert 'Posted to Phos' in receipt
    yield answer


def client(initial,config):
    with tempfile.TemporaryDirectory(dir=root) as tmp, ThreadingHTTPServer(('127.0.0.1',0),LocalModel) as server:
        server.asked, server.last, server.failure, server.flow = [],None,None,flow(initial)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        settings = Path(tmp) / profile
        work = Path(tmp) / 'test'
        settings.mkdir()
        work.mkdir()
        env = {k:v for k,v in os.environ.items() if k in ('PATH','USER','LANG','LOGNAME','SHELL','LC_ALL')}
        env.update(HOME=tmp,TMPDIR=tmp,CODEBUDDY_CONFIG_DIR=str(settings),WORKBUDDY_CONFIG_DIR=str(settings),
                   CODEBUDDY_API_KEY='offline-fixture-123',CODEBUDDY_BASE_URL='http://127.0.0.1:'+str(server.server_port),
                   NO_PROXY='127.0.0.1,localhost',HTTP_PROXY='http://127.0.0.1:1',HTTPS_PROXY='http://127.0.0.1:1')
        cmd = [node,str(cli),'-p','--tools','ToolSearch,DeferExecuteTool','--strict-mcp-config','--setting-sources','user',
               '--settings',json.dumps(dict(disableAllHooks=True,enabledMcpjsonServers=['phos'])),
               '--model','hy4.1-flash','--permission-mode','dontAsk','--max-turns','35','--system-prompt',
               'Phos QA','--output-format','stream-json','--verbose','--no-session-persistence','--mcp-config',config,
               '--allowedTools','ToolSearch','DeferExecuteTool'] + qualified
        try:
            result = subprocess.run(cmd,cwd=work,env=env,input='Local fixture only',capture_output=True,text=True,timeout=110)
        finally:
            server.shutdown()
        assert not server.failure,server.failure
        events = [json.loads(line) for line in result.stdout.splitlines() if line.startswith('{')]
        assert len([t for t in events[0]['tools'] if t.startswith('mcp__phos__')])==12
        final = events[-1]
        assert result.returncode == 0 and final['type']=='result' and not final.get('is_error')
        assert server.last and final['result'].strip() == server.last
        print('PASS',app,'installed client with scripted loopback model',server.asked)


if direct:
    with tempfile.TemporaryDirectory(dir=root) as home, ThreadingHTTPServer(('127.0.0.1',0),LocalModel) as server:
        server.asked, server.previous, server.replies, server.failure = [], [], [], None
        threading.Thread(target=server.serve_forever,daemon=True).start()
        env = dict(os.environ,PHOS_WORKBUDDY_TEST_PORT=str(server.server_port),PHOS_WORKBUDDY_TEST_HOME=home,
                   PHOS_WORKBUDDY_EDITION=app,PHOS_MCP_EXECUTABLE=str(exe))
        try:
            with (root/'app.log').open('w') as out:
                result = subprocess.run([str(host),str(root)],stdout=out,stderr=out,env=env,timeout=240)
        finally:
            server.shutdown()
        assert not server.failure,server.failure
        assert result.returncode == 0, 'See app.log for host checks'
        assert server.replies == ['NO_PICKUP','杉影','杉影，已导出 5 张。']
        for key in server.previous:
            single('phos_chat_read',dict(shareID=key),True)
        print('PASS',app,'direct Phos launch, no pickup, single final reply, tool reply and revoked turn IDs')
    sys.exit()


with (root/'app.log').open('w') as out:
    phos = subprocess.Popen([str(host),str(root)],stdout=out,stderr=out)
    try:
        wait_for('relay.json')
        session = json.loads((root/'relay.json').read_text())
        share = session['shareID']
        config = protocol()
        client(True,config)
        snapshot = json.loads(invoke('phos_chat_read'))
        assert snapshot['pending'] is None
        rev = snapshot['chatRevision']
        single('phos_chat_reply',dict(shareID=share,chatRevision=rev,answer='缺少问题'),True)
        args = dict(chatRevision=rev,userText='测试温度设为 9。',answer='记住了。')
        invoke('phos_chat_reply',**args)
        single('phos_chat_reply',dict(shareID=share,**args),True)
        print('PASS external turn reflected and duplicate reply rejected')
        with ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(invoke,'phos_chat_read',waitSeconds=5)
            time.sleep(0.5)
            assert not future.done()
            (root/'text.done').touch()
            wait_for('ready')
            assert '五张' in json.loads(future.result(timeout=8))['pending']
        print('PASS waiting client picked up the next Phos request')
        single('phos_state',dict(shareID=session['old']),True)
        single('phos_chat_reply',dict(shareID=share,chatRevision=rev,answer='late'),True)
        single('phos_preview',dict(shareID=share),True)
        print('PASS old room cannot read current photo, preview permission enforced')
        client(False,config)
        (root/'external.done').touch()
        assert phos.wait(timeout=30) == 0
        single('phos_chat_read',dict(shareID=share),True)
        print('PASS handoff revoked at end')
    finally:
        if phos.poll() is None:
            phos.terminate()
            phos.wait(timeout=10)
        if (root/'relay.json').exists():
            (root/'relay.json').unlink()
