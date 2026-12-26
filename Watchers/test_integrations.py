"""Exercise the exact stdin collector in a fake home. Never contact a host."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest


class Integrations(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.now = int(time.time())

    def store(self, name, data, age=0):
        path = self.home / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data))
        os.utime(path, (self.now-age, self.now-age))
        return path

    def collect(self):
        script = Path(__file__).with_name('collect.py').read_bytes()
        result = subprocess.run([sys.executable, '-I', '-B', '-'], input=script,
                                env={'HOME':str(self.home)}, capture_output=True, timeout=6, check=True)
        self.assertFalse(result.stderr)
        self.assertNotIn(b'private', result.stdout)
        data = json.loads(result.stdout)
        self.assertEqual(len(data['agents']), len({a['id'] for a in data['agents']}))
        return data

    def test_many_agent_directories(self):
        root = self.home / '.openclaw/agents'
        for index in range(300):
            (root / f'worker{index}').mkdir(parents=True)
        self.store('.openclaw/agents/main/sessions/sessions.json', {'private':dict(
            sessionId='private-a', updatedAt=self.now*1000, status='idle')})
        result = self.collect()
        self.assertEqual(result['warnings'],0)
        self.assertEqual([a['status'] for a in result['agents']],['idle'])

    def test_discovery(self):
        self.store('.openclaw/agents/private/sessions/sessions.json', {'private':dict(
            sessionId='private-a', updatedAt=self.now*1000, status='running', totalTokens=0,
            totalTokensFresh=True, model='model', title='private')})
        self.store('.claude/projects/private/private-b.jsonl', 'private')
        self.store('.cursor/projects/private/agent-transcripts/private-c/private-c.jsonl', 'private')
        self.store('.cursor/chats/private/private-c/store.db', 'private')
        self.store('.cursor/projects/private/agent-transcripts/private-d.txt', 'private', 8*86400)
        data = self.collect()
        self.assertEqual(data['warnings'], 0)
        self.assertCountEqual([a['source'] for a in data['agents']], ['openclaw','claude','cursor'])
        self.assertEqual([(a['status'],a['tokens']) for a in data['agents']],
                         [('working',0),('unknown',None),('unknown',None)])
        for src, ident in [('claude','private-b'),('cursor','private-c')]:
            key = hashlib.sha256(ident.encode()).hexdigest()
            self.store(f'.local/state/hylium/agents/{src}-{key}.json',
                       dict(source=src,status='idle',task='private',updated=self.now))
        self.assertCountEqual([a['status'] for a in self.collect()['agents']],['working','idle','idle'])

    def test_workers(self):
        sources = ['crewai','langgraph','autogen','python','node','custom']
        for src in sources:
            self.store(f'.local/state/hylium/agents/{src}.json',dict(source=src, updated=self.now-660,
                       status='working', task='Index catalog', tokens=0))
        rows = self.collect()['agents']
        self.assertCountEqual([a['source'] for a in rows],sources)
        self.assertTrue(all(a['status']=='stale' and a['tokens']==0 and a['task']=='Index catalog' for a in rows))

    def test_missing_or_malformed(self):
        self.store('.openclaw/agents/a/sessions/sessions.json', {'private':dict(
            sessionId='private', updatedAt=self.now*1000, totalTokensFresh=False, totalTokens=30)})
        self.store('.openclaw/agents/b/sessions/sessions.json', {'bad': True})
        bad = self.store('outside', 'private')
        path = self.home / '.claude/projects/private'
        path.mkdir(parents=True)
        (path / 'private.jsonl').symlink_to(bad)
        data = self.collect()
        self.assertGreater(data['warnings'],0)
        self.assertEqual(len(data['agents']),1)
        self.assertIsNone(data['agents'][0]['tokens'])
        self.assertEqual(data['agents'][0]['status'],'unknown')

if __name__ == '__main__':
    unittest.main()