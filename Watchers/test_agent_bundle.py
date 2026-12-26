"""Run the actual signed entry point in a disposable HOME, never against real preferences."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'dist/Hylium Nocturn.app/Contents/MacOS/AgentDashboardBlood'
KIT=APP.parents[1]/'Resources/Integrations'


def check(home):
    env={'HOME':str(home),'PATH':'/usr/bin:/bin:/opt/homebrew/bin'}
    def invoke(args,raw):
        proc=subprocess.run([APP,'--agent',*args],cwd=home,env=env,input=raw,capture_output=True,timeout=15)
        assert not proc.stderr and b'CANARY_TEXT' not in proc.stdout, (args,proc.returncode)
        return proc
    def run(*args,body=None,ok=True):
        proc=invoke(args,json.dumps(body).encode())
        out=json.loads(proc.stdout)
        assert out['ok']==ok and (proc.returncode==0)==ok, (args,out)
        return out
    def apply(req):
        preview=run('plan',body=req)
        assert preview['changed']
        run('apply','0'*64,body=req,ok=False)
        result=run('apply',preview['digest'],body=req)
        assert result['verified']
        return result
    for file in ['editor_config.py','pulse.py','nocturn.py','nocturn_store.py','nocturn_mcp.py','AGENT_SETUP.md']:
        assert (KIT/file).read_bytes()==(ROOT/'Watchers'/file).read_bytes()
    info=run('help')
    assert info['name']=='Hylium Nocturn'
    for source in info['sources']:
        assert run('guide',source)['next']
    assert not list(home.iterdir())
    run('plan',body={'settings':{'privacy':True}},ok=False)
    for source,relative,event,field in [('claude','.claude/settings.json','UserPromptSubmit','session_id'),('cursor','.cursor/hooks.json','beforeSubmitPrompt','conversation_id')]:
        file=home/relative;file.parent.mkdir()
        before=b'{"unrelated":"CANARY_TEXT"}\n';file.write_bytes(before)
        req=run('guide',source)['request']
        rollback=apply(req)['rollback']
        assert not run('plan',body=req)['changed']
        entry=json.loads(file.read_bytes())['hooks'][event][0]
        if source=='claude':entry=entry['hooks'][0]
        args=shlex.split(entry['command'])
        assert args[-2:]==[str(KIT/'hooks.py'),source]
        subprocess.run(args,cwd=home,env=env,input=json.dumps({'hook_event_name':event,field:'test-agent','prompt':'CANARY_TEXT'}).encode(),timeout=5,check=True)
        health=run('doctor')
        assert health['editors'][source]=='installed' and health['observed']['sources'][source]['working']==1,health
        apply(rollback); assert file.read_bytes()==before
    for sdk in ('node','crewai'):
        rollback=apply({'sdk':sdk})['rollback']
        assert run('doctor')['reporters'][rollback['undo']]=='installed'
        apply(rollback)
    beat=run('guide','custom')['example']; beat['tokens']=0
    assert not run('pulse',body=beat)['published']
    assert 'custom' not in run('doctor')['observed']['sources']
    assert run('pulse','--confirm',body=beat)['published']
    assert run('doctor')['observed']['sources']['custom']['zero']==1
    config=run('mcp-config')['mcpServers']['hylium-nocturn']
    assert config=={'command':str(APP),'args':['--agent','mcp']}
    for writable in (False,True):
        payload={'name':'pulse','arguments':{'request':dict(beat,status='finished')}}
        calls=[('initialize',{'protocolVersion':'2025-06-18'}),('notifications/initialized',{}),('tools/list',{}),('tools/call',{'name':'doctor'}),('tools/call',payload),('ping',{})]
        records=[dict(jsonrpc='2.0',method=m,params=params,**({} if i==1 else {'id':i})) for i,(m,params) in enumerate(calls)]
        raw=b''.join(json.dumps(rec).encode()+b'\n' for rec in records)
        proc=invoke(['mcp','--allow-writes'] if writable else ['mcp'],raw)
        init,listing,status,response,ping=map(json.loads,proc.stdout.splitlines())
        assert not proc.returncode and init['result']['protocolVersion']=='2025-06-18' and ping['result']=={}
        assert ('apply' in {i['name'] for i in listing['result']['tools']})==writable
        assert not status['result']['isError']
        if writable: assert not response['result']['isError']
        else: assert 'error' in response
        assert run('doctor')['observed']['sources']['custom']['working']==int(not writable)
    print('Packaged CLI + MCP: guides, hooks, native discovery, reporters, pulse, privacy, default deny and rollback OK')


if __name__=='__main__':
    with tempfile.TemporaryDirectory() as root:
        check(Path(root).resolve())
