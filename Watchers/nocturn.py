"""Hylium Nocturn • local setup protocol v1. No server, shell or network calls."""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

KIT = Path(__file__).resolve().parent
if __name__ == '__main__':
    sys.path.insert(0, str(KIT))  # -I excludes the caller's directory, PYTHONPATH and user site
from nocturn_store import Problem, read, locked, replace

# A portable kit must never execute a coincidentally named file above its directory.
APP = KIT.parent.parent / 'MacOS/AgentDashboardBlood'
BUNDLED = (KIT.name=='Integrations' and KIT.parent.name=='Resources' and
           KIT.parent.parent.name=='Contents' and KIT.parents[2].suffix=='.app' and
           not APP.is_symlink() and APP.is_file())
EDITORS = {'claude':'.claude/settings.json', 'cursor':'.cursor/hooks.json'}
SDKS = {'python':'hylium.py','node':'hylium.cjs'}
FRAMEWORKS = ('crewai','langgraph','autogen')
THEMES = ('nocturne','aurora','nebula','moonlight')
SOURCES = ('hermes','codex','openclaw',*EDITORS,*FRAMEWORKS,*SDKS,'custom','server','openrouter','preferences')


def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


def decode(raw):
    if len(raw)>16384:
        raise Problem('input_too_large')
    data=json.loads(raw.decode('utf-8'),object_pairs_hook=unique)
    if type(data) is not dict:
        raise Problem('expected_object')
    return data


def pack(obj):
    return json.dumps(obj,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def fingerprint(data):
    return sha(data) if data is not None else 'absent'


def native(flag,request=None):
    if not BUNDLED:
        raise Problem('use_packaged_app')
    if flag!='--integrations' and Path.home().resolve()!=Path(__import__('pwd').getpwuid(os.getuid()).pw_dir).resolve():
        raise Problem('preferences_require_login_home')
    job=subprocess.run([APP,flag],input=pack(request or {}),capture_output=True,timeout=12,
                       env={'HOME':str(Path.home()),'PATH':'/usr/bin:/bin'})
    if job.returncode==3:
        raise Problem('changed_since_preview')
    if job.returncode and not (flag=='--check' and job.returncode==1):
        raise Problem('native_check_failed')
    return job.stdout


def preferences(request):
    return decode(native('--agent-preferences',request))


def template(editor):
    # Same relocatable fragments as the UI. Follow the actual interpreter on a VPS.
    path=KIT/(editor+'.json')
    if BUNDLED:
        text=path.read_text(encoding='utf8')
        escaped=json.dumps(shlex.quote(str(KIT/'hooks.py')))[1:-1]
        return json.loads(text.replace('__HYLIUM_HOOK__',escaped))
    import hooks
    return hooks.configuration(editor)


def validate(spec):
    if type(spec) is not dict:
        raise Problem('invalid_request')
    keys=set(spec)
    if keys=={'settings'}:
        patch=spec['settings']
        if (type(patch) is dict and patch and set(patch)<={'theme','privacy'} and
                type(patch.get('privacy',False)) is bool and patch.get('theme','nocturne') in THEMES):
            return 'preferences'
    elif keys=={'server','enabled'} and type(spec['enabled']) is bool:
        name=spec['server']
        if (isinstance(name,str) and re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,62}',name)
                and not re.search(r'(?i)sk-|gh[pousr]_|AKIA|[a-z0-9_-]{32,}',name)):
            return 'preferences'
    elif keys=={'editor','enabled'} and type(spec['enabled']) is bool and spec['editor'] in tuple(EDITORS):
        return spec['editor']
    elif keys=={'sdk'} and spec['sdk'] in (*SDKS,*FRAMEWORKS):
        return 'node' if spec['sdk']=='node' else 'python'
    elif keys=={'undo'} and spec['undo'] in (*EDITORS,*SDKS,'preferences'):
        return spec['undo']
    raise Problem('invalid_request')


def preferences_after(before,spec):
    if 'settings' in spec:
        return {**before,**spec['settings']}
    name=spec['server']
    servers=before['servers'].copy()
    prior=next((s for s in servers if s.lower()==name.lower()),None)
    if spec['enabled'] and prior is None:
        if len(servers)>=8:
            raise Problem('server_limit')
        servers.append(name)
    elif not spec['enabled'] and prior is not None:
        servers.remove(prior)
    return dict(before,servers=servers)


class Setup:
    def __init__(self,home,cwd,prefs=preferences):
        self.home,self.cwd,self.prefs=home,cwd,prefs

    def _resolve(self,spec):
        target=validate(spec)
        path=None
        if target in EDITORS:
            path=self.home/EDITORS[target]
        elif target in SDKS:
            path=self.cwd/SDKS[target]
            if any(p.endswith('.app') for p in path.parts):
                raise Problem('choose_project_directory')
        ident=str(path) if path else 'preferences'
        backup=self.home/'.local/state/hylium/undo'/(sha(ident.encode())+'.bak')
        before=read(path) if path else pack(self.prefs({}))
        undo='undo' in spec
        if undo:
            snapshot=read(backup)
            if not snapshot:
                raise Problem('no_rollback')
            header,sep,data=snapshot.partition(b'\n')
            if not sep or len(header)>256:
                raise Problem('invalid_backup')
            meta=decode(header)
            if meta.get('after')!=fingerprint(before):
                raise Problem('changed_since_setup')
            after=None if meta.get('before')=='absent' else data
            if target in SDKS and (after is not None or before!=(KIT/SDKS[target]).read_bytes()):
                raise Problem('project_file_conflict')
            if meta.get('before')!=fingerprint(after) or (not path and after is None):
                raise Problem('invalid_backup')
        elif target in EDITORS:
            import editor_config
            try:
                fragment=template(target)
                after=editor_config.configure(target,before,fragment,spec['enabled'])
                if spec['enabled'] and editor_config.status(target,after,fragment)!='installed':
                    raise Problem('editor_config_conflict')
            except (ValueError,TypeError,RecursionError):
                raise Problem('editor_config_conflict') from None
        elif target in SDKS:
            after=(KIT/SDKS[target]).read_bytes()
            if before is not None and before!=after:
                raise Problem('project_file_conflict')
        else:
            after=pack(preferences_after(json.loads(before),spec))
        if any(v is not None and len(v)>1048064 for v in [before,after]):
            raise Problem('file_too_large')
        info={'target':target,'changed':before!=after,'operation':'undo' if undo else 'configure',
              'digest':sha(pack([1,ident,spec,fingerprint(before),fingerprint(after)]))}
        if target in EDITORS:
            info.update(file='~/'+EDITORS[target],restart=target,
                        effect='Restore previous editor settings' if undo else
                        ('Enable lifecycle hooks' if spec['enabled'] else 'Remove Nocturn hooks'))
            if not undo and before is not None and before!=after:
                info['backup']='One private local copy of the complete settings file (0600)'
        elif target in SDKS:
            info.update(file='./'+SDKS[target],effect='Remove copied reporter' if undo else 'Copy reporter; wrap the existing call once')
        else:
            a,b=json.loads(before),json.loads(after)
            info.update(effect='Restore previous preferences' if undo else 'Update dashboard preferences',
                        restart='Hylium Nocturn',theme=b['theme'],privacy=b['privacy'],serverCount=len(b['servers']))
            if a['servers']!=b['servers']:
                info['effect']='Change trusted SSH watchers; next normal launch can contact servers'
        if not info['changed']:
            info.pop('restart',None)
            info['effect']='Already configured; no changes'
        return info,path,backup,before,after

    def plan(self,spec):
        return self._resolve(spec)[0]

    def apply(self,spec,digest):
        with locked(self.home):
            info,path,backup,before,after=self._resolve(spec)
            if info['digest']!=digest:
                raise Problem('changed_since_preview')
            if not info['changed']:
                return dict(info,verified=True)
            old=read(backup)
            undo='undo' in spec
            if not undo:
                header=pack({'after':fingerprint(after),'before':fingerprint(before)})
                replace(backup,old,header+b'\n'+(before or b''),self.home)
            try:
                if path:
                    replace(path,before,after,self.home if info['target'] in EDITORS else None)
                    observed=read(path)
                else:
                    self.prefs({'expected':json.loads(before),'desired':json.loads(after)})
                    observed=pack(self.prefs({}))
            except Exception:
                # A refused write must not consume the last usable recovery point.
                if not undo:
                    current=read(path) if path else pack(self.prefs({}))
                    if before==current:
                        replace(backup,header+b'\n'+(before or b''),old)
                raise
            if after!=observed:
                raise Problem('verification_failed')
            if undo:
                replace(backup,old,None)
            else:
                info['rollback']={'undo':info['target']}
            return dict(info,verified=True)


def doctor(setup):
    import editor_config
    health = {'editors':{}, 'settings':None, 'observed':None, 'local':{}, 'openrouter':None,
              'reporters':{}, 'issues':[]}
    for editor, relative in EDITORS.items():
        try:
            health['editors'][editor] = editor_config.status(editor,read(setup.home/relative),template(editor))
        except (Problem, ValueError, OSError, RecursionError):
            health['editors'][editor] = 'conflict'
    for source, filename in SDKS.items():
        try:
            current = read(setup.cwd/filename)
            health['reporters'][source] = ('absent' if current is None else
                'installed' if current==(KIT/filename).read_bytes() else 'different')
        except Problem:
            health['reporters'][source] = 'inaccessible'
    if not BUNDLED:
        health['issues'].append('portable_kit_no_mac_dashboard')
        return health
    try:
        health['observed'] = decode(native('--integrations'))
    except (Problem, OSError, subprocess.SubprocessError, ValueError):
        health['issues'].append('discovery_unavailable')
    for flag in ('--agent-preferences','--check','--providers'):
        try:
            if flag=='--agent-preferences':
                prefs=setup.prefs({})
                health['settings']=dict(theme=prefs['theme'],privacy=prefs['privacy'],serverCount=len(prefs['servers']))
            elif flag=='--check':
                text=native(flag).decode('utf8')
                for name, count in re.findall(r'^(Hermes|Codex) sessions=(-?\d+)',text,re.M):
                    health['local'][name.lower()] = int(count) if int(count)>=0 else None
                match=re.search(r'^profiles=(\d+) warnings=(\d+)',text,re.M)
                if match:
                    health['local'].update(profiles=int(match[1]),warnings=int(match[2]))
            else:
                health['openrouter']=re.search(rb' key=(not-synced|invalid|stale|synced)\n',native(flag))[1].decode()
        except (Problem,OSError,subprocess.SubprocessError,ValueError,TypeError,KeyError):
            health['issues'].append(flag[2:]+'_unavailable')
    return health


def guide(source):
    if source not in SOURCES:
        raise Problem('unknown_source')
    if source in (*SDKS,*FRAMEWORKS):
        return {'request':{'sdk':source},'next':'Run in the approved project directory. Wrap the existing call once, then run its offline tests and check doctor. A copied module alone does not instrument code.',
                'example':json.loads((KIT/'examples.json').read_bytes())[source]}
    if source in EDITORS:
        return {'request':{'editor':source,'enabled':True},'next':'Enable only with approval. Restart the editor, run a normal task, check doctor. Set enabled=false to remove only these hooks. Re-plan after moving the app.'}
    if source=='server':
        return {'request':{'server':'trusted-alias','enabled':True},'next':'Use only an existing trusted SSH alias with a verified host key, noninteractive access and Python 3.9+. Obtain permission for ongoing SSH reads. Restart and verify in Agent hub. No SSH connection is made by setup.'}
    if source=='preferences':
        return {'request':{'settings':{'theme':'nocturne','privacy':True}},'themes':THEMES,'next':'Include only requested keys. Quit and reopen the dashboard to load changed preferences.'}
    if source=='openrouter':
        helper = (KIT.parent if BUNDLED else KIT)/'openrouter_sync.py'
        return {'next':'Only after approval, run the helper with OPENROUTER_API_KEY supplied by your secret manager to that process only. Check doctor after syncing. Never pass a key to setup or put it in the command.',
                'command':shlex.join(['python3','-I','-B',str(helper)]) if helper.is_file() else None}
    if source=='custom':
        return {'example':{'id':'indexer','name':'Indexer','status':'working'},'next':'Send JSON to pulse for preview; pulse --confirm publishes. Reuse the id and refresh every minute while active, then finish. Omit unknown tokens. Never include sensitive labels.', 'status':['working','idle','blocked','error','finished'],'optional':['project','model','task','tokens']}
    return {'next':{'hermes':'Automatic from local Hermes and OMH profiles. Check local.hermes in doctor.',
                    'codex':'Automatic from local Codex stores. Check local.codex. Plan readings need the signed-in client; no credentials go here.',
                    'openclaw':'Automatic from default OpenClaw session indexes. Check observed.sources.openclaw after normal activity.'}[source]}


def describe():
    return {'name':'Hylium Nocturn','sources':SOURCES,'commands':{
        'doctor':'Read local aggregate counts and setup state. Null means unknown. No server or provider calls.',
        'guide SOURCE':'Get a request or integration example for a source.',
        'plan':'Read one JSON request on stdin. Preview only. Review effect and ask permission.',
        'apply DIGEST':'Same JSON and directory as plan. Only after explicit approval. Returns verification and rollback request.',
        'pulse':'Preview a custom agent heartbeat on stdin. Add --confirm to publish after approval.',
        'mcp-config':'Return stdio client config, read-only by default. Add --allow-writes to mcp only with permission.'},
        'examples':[{'editor':'cursor','enabled':True},{'sdk':'node'},{'settings':{'privacy':True}},
                    {'server':'trusted-alias','enabled':True},{'undo':'cursor'}],
        'undoTargets':[*EDITORS,*SDKS,'preferences'], 'limits':'One rollback per target, shared for app preferences and SSH aliases. Never send secrets or private messages.'}


def execute(setup,args,data=None):
    if not args or args in (['help'],['describe'],['--help']):
        return describe()
    if args==['doctor']:
        return doctor(setup)
    if len(args)==2 and args[0]=='guide':
        return guide(args[1])
    if args==['mcp-config']:
        command=[str(APP),'--agent'] if BUNDLED else [sys.executable,'-I','-B',str(KIT/'nocturn.py')]
        return {'mcpServers':{'hylium-nocturn':{'command':command[0],'args':command[1:]+['mcp']}}}
    if args==['plan']:
        return setup.plan(data)
    if len(args)==2 and args[0]=='apply' and re.fullmatch('[0-9a-f]{64}',args[1]):
        return setup.apply(data,args[1])
    if args in (['pulse'],['pulse','--confirm']):
        from pulse import publish
        return publish(setup.home,data,confirm=len(args)==2)
    raise Problem('usage_see_help')


def result(setup,args,data=None,stdin=False):
    try:
        if stdin and args and args[0] in ('apply','plan','pulse'):
            data=decode(sys.stdin.buffer.read(16385))
        return {'ok':True,'version':1,**execute(setup,args,data)}
    except Problem as issue:
        code=str(issue)
    except (TypeError,ValueError,RecursionError):
        code='invalid_input'
    except Exception:
        code='operation_failed'
    return {'ok':False,'version':1,'error':code}


if __name__=='__main__':
    setup=Setup(Path.home(),Path.cwd())
    args=sys.argv[1:]
    if args in (['mcp'],['mcp','--allow-writes']):
        from nocturn_mcp import serve
        serve(lambda a,d:result(setup,a,d),decode,len(args)==2)
    else:
        response=result(setup,args,stdin=True)
        print(json.dumps(response,ensure_ascii=True,allow_nan=False))
        sys.exit(0 if response.get('ok') else 2)
