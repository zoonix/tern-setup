import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import sessions


class SessionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.root = self.base / 'repo'
        self.root.mkdir()
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        self.store = self.base / 'sessions'
        self.bucket = self.store / "a project's sessions"
        self.bucket.mkdir(parents=True)

    def journal(self, name, cwd, title=None):
        path = self.bucket / (name + '.jsonl')
        records = [dict(type='session', id=name, cwd=str(cwd)),
                   dict(type='message', message=dict(role='user', content=[dict(type='text', text='Start here')])),
                   dict(type='message', message=dict(role='assistant', content='not a title'))]
        if title:
            records.insert(0, dict(type='title', title=title))
        path.write_text(''.join(json.dumps(row) + '\n' for row in records))
        return path

    def rows(self):
        return list(sessions.conversations(self.root, [self.store]))

    def test_project_search_excludes_nested_repos_and_links(self):
        folder = self.root / 'client'
        folder.mkdir()
        nested = self.root / 'vendor'
        subprocess.run(['git', 'init', '-q', str(nested)], check=True)
        old = self.journal('old', self.root)
        os.utime(old, (1, 1))
        new = self.journal('recent', folder, 'Review')
        self.journal('other', self.base)
        self.journal('nested', nested)
        (self.bucket / 'link.jsonl').symlink_to(old)
        (self.bucket / 'bad.jsonl').write_text('{')
        result = sessions.listing(self.root, self.rows(), {str(new): 9})
        self.assertEqual([r['label'] for r in result['items']], ['Review · Start here · client', 'Start here'])
        self.assertIn('Open', result['items'][0]['detail'])
        self.assertNotIn('not a title', json.dumps(result))

    def test_recheck_identity_and_live_pane(self):
        path = self.journal('one', self.root)
        key = self.rows()[0]['key']
        with path.open('a') as stream:
            stream.write('{')
        snapshot = {'panes': [dict(pane=9, omp_session_file=str(path)),
                              dict(pane=10, omp_session_file=str(path), exited=0),
                              dict(pane=11, omp_session_file=str(path), identity={'hops': [{'method': 'ssh'}]})]}
        with patch.dict(os.environ, OMP_AGENT_DIR=str(self.base)), patch.object(sessions, 'tern_cli', return_value=snapshot):
            self.assertEqual(sessions.main(self.root, key), {'pane': 9})
            path.rename(self.base / 'previous')
            self.journal('one', self.root)
            self.assertIn('error', sessions.main(self.root, key))
            path.unlink()
            self.assertIn('error', sessions.main(self.root, key))

    def test_fork_uses_verified_source_and_separate_identity(self):
        path = self.journal('fork this; $(echo bad)', self.root)
        key = self.rows()[0]['key']
        with patch.dict(os.environ, OMP_AGENT_DIR=str(self.base)):
            launch = sessions.main(self.root, key, 'fork')
            self.assertEqual(shlex.split(launch['command'])[1:], ['--fork', str(path)])
            self.assertEqual(launch['cwd'], str(self.root))
            path.rename(self.base / 'previous')
            self.journal(path.stem, self.root)
            self.assertIn('error', sessions.main(self.root, key, 'fork'))

    def test_lease_and_literal_resume_path(self):
        path = self.journal('one; $(echo bad)', self.root)
        row = self.rows()[0]
        with patch.object(sessions.subprocess, 'run') as run:
            for lease in [{'held': ['one'], 'unknown': []}, {'held': [], 'unknown': ['one']}, {}]:
                run.return_value.stdout = json.dumps(lease)
                self.assertIn('error', sessions.resume(row, {}))
            run.return_value.stdout = '{"held":[],"unknown":[]}'
            launch = sessions.resume(row, {})
            self.assertEqual(launch['cwd'], str(self.root))
            self.assertEqual(shlex.split(launch['command'])[1:], ['--resume', str(path)])
