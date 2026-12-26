"""Isolated tests: never read or modify real editor files or app preferences."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import nocturn as api


class Setup(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.claude = self.home / '.claude/settings.json'
        self.cursor = self.home / '.cursor/hooks.json'
        self.prefs = dict(theme='moonlight', privacy=False, servers=['canary-host-8732'])
        def prefs(request):
            if request:
                self.assertEqual(request['expected'], self.prefs)
                self.prefs = request['desired']
            return self.prefs.copy()
        self.app = api.Setup(self.home, self.home, prefs)

    def change(self, spec):
        plan = self.app.plan(spec)
        self.assertNotIn('CANARY_private_9274', json.dumps(plan))
        self.assertNotIn('canary-host-8732', json.dumps(plan))
        result = self.app.apply(spec, plan['digest'])
        self.assertTrue(result['verified'])
        return result

    def test_editor_undo_exact_and_disabled(self):
        self.claude.parent.mkdir()
        before = b'{ "env":{"UNRELATED":"CANARY_private_9274"}, "hooks":{"Stop":[{"hooks":[{"type":"command","command":"other"}]}]} }\n'
        self.claude.write_bytes(before)
        spec = {'editor':'claude','enabled':True}
        self.assertTrue(self.app.plan(spec)['changed'])
        self.assertEqual(self.claude.read_bytes(),before)
        self.assertEqual(list(self.home.iterdir()),[self.claude.parent])
        self.change(spec)
        self.assertEqual(self.claude.stat().st_mode & 0o777,0o600)
        self.assertEqual(json.loads(self.claude.read_bytes())['env']['UNRELATED'],'CANARY_private_9274')
        self.assertFalse(self.change(spec)['changed'])
        self.change({'undo':'claude'})
        self.assertEqual(self.claude.read_bytes(),before)
        self.change(spec)
        self.change(dict(spec,enabled=False))
        self.assertEqual(json.loads(self.claude.read_bytes()),json.loads(before))

    def test_stale_plans_and_external_edits(self):
        spec={'editor':'cursor','enabled':True}
        old=self.app.plan(spec)
        self.cursor.parent.mkdir()
        self.cursor.write_text('{}')
        with self.assertRaises(api.Problem): self.app.apply(spec,old['digest'])
        self.change(spec)
        self.cursor.write_text('{"other":1}')
        with self.assertRaises(api.Problem): self.app.plan({'undo':'cursor'})
        self.assertEqual(self.cursor.read_text(),'{"other":1}')

    def test_new_config_and_paths(self):
        spec={'editor':'cursor','enabled':True}
        self.change(spec)
        self.change({'undo':'cursor'})
        self.assertFalse(self.cursor.exists())
        real=self.home/'real';real.write_text('{}')
        self.cursor.symlink_to(real)
        with self.assertRaises(api.Problem): self.app.plan(spec)
        self.cursor.unlink();os.link(real,self.cursor)
        with self.assertRaises(api.Problem): self.app.plan(spec)
        self.claude.parent.symlink_to(self.cursor.parent)
        with self.assertRaises(api.Problem): self.app.plan(dict(spec,editor='claude'))
        self.assertEqual(real.read_text(),'{}')

    def test_exact_scope(self):
        for spec in [{},{'settings':{}},{'settings':{'privacy':1}}, {'settings':{'theme':0}},
                     {'server':'-F','enabled':True},{'server':'x y','enabled':True},
                     {'editor':'claude','enabled':1}, {'editor':'cursor','enabled':False,'extra':1},
                     {'sdk':'../escape'},{'undo':'../file'}, {'settings':{'privacy':True,'apiKey':'CANARY_private_9274'}}]:
            with self.subTest(spec=spec),self.assertRaises(api.Problem):self.app.plan(spec)
        self.assertFalse(list(self.home.iterdir()))

    def test_settings_and_servers(self):
        self.change({'settings':{'theme':'nocturne','privacy':True}})
        self.assertTrue(self.prefs['privacy'])
        self.change({'undo':'preferences'})
        self.assertEqual(self.prefs['theme'],'moonlight')
        spec={'server':'my-vps','enabled':True}
        self.change(spec)
        self.assertEqual(self.prefs['servers'],['canary-host-8732','my-vps'])
        self.assertFalse(self.app.plan(dict(spec,server='MY-VPS'))['changed'])
        self.change(dict(spec,enabled=False))
        self.assertEqual(self.prefs['servers'],['canary-host-8732'])

    def test_sdk_never_overwrites(self):
        for source,name in [('node','hylium.cjs'),('crewai','hylium.py')]:
            self.change({'sdk':source})
            self.assertEqual((self.home/name).read_bytes(),(api.KIT/name).read_bytes())
            self.assertFalse(self.app.plan({'sdk':source})['changed'])
            self.change({'undo':'node' if source=='node' else 'python'})
            self.assertFalse((self.home/name).exists())
            (self.home/name).write_text('CANARY_private_9274')
            with self.assertRaises(api.Problem): self.app.plan({'sdk':source})

    def test_portable_kit_ignores_nearby_executable(self):
        import shutil
        kit=self.home/'portable'/'Integrations'; kit.mkdir(parents=True)
        for filename in ('nocturn.py','nocturn_store.py','editor_config.py','hooks.py'):
            shutil.copyfile(api.KIT/filename,kit/filename)
        decoy=self.home/'MacOS'/'AgentDashboardBlood';decoy.parent.mkdir()
        decoy.write_text('#!/bin/sh\nexit 1\n');decoy.chmod(0o700)
        proc=subprocess.run([sys.executable,'-I','-B',str(kit/'nocturn.py'),'doctor'],cwd=self.home,
                            env={'HOME':str(self.home)},capture_output=True,check=True,timeout=5)
        self.assertEqual(json.loads(proc.stdout)['issues'],['portable_kit_no_mac_dashboard'])

    def test_refused_preference_write_keeps_undo(self):
        self.change({'settings':{'privacy':True}})
        spec={'settings':{'theme':'nebula'}}
        plan=self.app.plan(spec)
        def refuse(request):
            if request: raise api.Problem('storage_failed')
            return self.prefs.copy()
        prior=self.app.prefs
        self.app.prefs=refuse
        with self.assertRaises(api.Problem):self.app.apply(spec,plan['digest'])
        self.app.prefs=prior
        self.change({'undo':'preferences'})
        self.assertFalse(self.prefs['privacy'])

    def test_bad_json_cli(self):
        for raw in [b'{"sdk":"node","sdk":"python"}', b'[]', b'not-json-CANARY_private_9274',b'x'*17000]:
            result=subprocess.run([sys.executable,'-I','-B',str(api.KIT/'nocturn.py'),'plan'],input=raw,
                                   cwd=self.home,env={'HOME':str(self.home)},capture_output=True,timeout=5)
            self.assertNotEqual(result.returncode,0)
            self.assertFalse(json.loads(result.stdout)['ok'])
            self.assertNotIn(b'CANARY_private_9274',result.stdout)
            self.assertFalse(result.stderr)


if __name__=='__main__':unittest.main()