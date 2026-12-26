"""Run the shipped reporters through local discovery and stdin collection, no real clients."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
BUNDLE = ROOT / 'dist/Hylium Nocturn.app/Contents'
KIT = BUNDLE / 'Resources/Integrations'
APP = BUNDLE / 'MacOS/AgentDashboardBlood'


def check(home):
    env = dict(HOME=str(home), PATH=os.environ['PATH'])
    def invoke(args, raw=b''):
        out = subprocess.run(args, input=raw, env=env, capture_output=True, timeout=10, check=True, cwd=home)
        assert b'private' not in out.stdout and not out.stderr, 'unexpected output'
        return out.stdout
    def store(file, obj):
        path = home / file
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(obj))
    for file in ('hooks.py','hylium.cjs','hylium.py','examples.json','INTEGRATIONS.md'):
        assert (KIT / file).read_bytes() == (ROOT / 'Watchers' / file).read_bytes()
    now = int(time.time())
    ident = 'deadbeef-feed-4312-a5a5-123456789000'
    store('.openclaw/agents/default/sessions/sessions.json',{'private':dict(sessionId=ident,
          updatedAt=now*1000,status='running',totalTokensFresh=True,totalTokens=8,title='private')})
    store(f'.cursor/projects/default/agent-transcripts/{ident}/{ident}.jsonl', 'private')
    store(f'.claude/projects/default/{ident}.jsonl', 'private')
    for source,event,field in [('claude','UserPromptSubmit','session_id'),('cursor','beforeSubmitPrompt','conversation_id')]:
        config = json.loads((KIT / (source+'.json')).read_text())
        entry = config['hooks'][event][0]
        if source == 'claude':
            entry = entry['hooks'][0]
        args = shlex.split(entry['command'].replace('__HYLIUM_HOOK__',shlex.quote(str(KIT / 'hooks.py'))))
        assert args == ['/usr/bin/env','python3','-I','-B',str(KIT / 'hooks.py'),source]
        assert not invoke(args, json.dumps({'hook_event_name':event,field:ident,'prompt':'private'}).encode())
    invoke([sys.executable,'-I','-B','-c', """
import sys
sys.path.insert(0,sys.argv[1])
from hylium import watch
for src in ('crewai','langgraph','autogen','python'):
    with watch('Test '+src,source=src) as worker:
        worker.update(tokens=0,task='Offline test')
""",str(KIT)])
    invoke(['node','-e',"require(process.argv[1]).watch('Indexer', async a=>a.update({tokens:0}));",str(KIT / 'hylium.cjs')])
    result = json.loads(invoke([sys.executable,'-I','-B','-'],(BUNDLE / 'Resources/collect.py').read_bytes()))
    assert result['warnings']==0 and len(result['agents'])==8, result['warnings']
    expected = {'openclaw','claude','cursor','crewai','langgraph','autogen','python','node'}
    assert {row['source'] for row in result['agents']} == expected
    assert ident not in json.dumps(result)
    store('snapshot.json',result)
    print(invoke([ROOT / '.build/remote-test',home / 'snapshot.json','--kit']).decode().strip())
    counts = json.loads(invoke([APP,'--integrations']))
    assert not counts['warnings'] and set(counts['sources'])==expected, counts
    for row in result['agents']:
        src = row['source']
        assert counts['sources'][src]=={'sessions':1,'working':int(src in ('openclaw','claude','cursor')),
                                       'known':int(src not in ('claude','cursor')),
                                       'zero':int(src not in ('openclaw','claude','cursor'))}, counts
        assert (row['status']=='working') == bool(counts['sources'][src]['working'])
        assert int(row['tokens']==0)==counts['sources'][src]['zero']
    print('Packaged kit: 8 sources, 3 working, 5 explicit zeros, 2 unknown token counts. Local and VPS agree.')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as folder:
        check(Path(folder).resolve())