import hashlib
import json
import os
import shlex
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import checkpoints


class CheckpointTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.path = self.root / 'sessions' / 'project' / 'session.jsonl'
        self.path.parent.mkdir(parents=True)
        self.rows = [dict(type='title', title='Original'),
                     dict(type='session', id='session', cwd=str(self.root)),
                     dict(type='message', id='first', message=dict(role='user', content='Plan')),
                     dict(type='message', id='second', message=dict(role='assistant', content=[
                         dict(type='thinking', text='private'), dict(type='text', text='Result')]))]
        self.save()
        snapshot = {'panes': [dict(pane=5, omp_session_file=str(self.path))]}
        for mock in [patch.dict(os.environ, OMP_AGENT_DIR=str(self.root)),
                     patch.object(checkpoints, 'tern_cli', return_value=snapshot)]:
            mock.start()
            self.addCleanup(mock.stop)

    def save(self):
        self.path.write_text(''.join(json.dumps(row) + '\n' for row in self.rows))

    def mark(self, text='Result', role='assistant'):
        return checkpoints.main(self.root, 'mark', '5', role, hashlib.sha256(text.encode()).hexdigest())

    def test_fork_stops_at_verified_message_after_append_and_retitle(self):
        mark = self.mark()
        self.assertNotIn('Result', json.dumps(mark))
        args = mark['session'], mark['role'], mark['token']
        self.rows[0]['title'] = 'Updated'
        self.rows.append(dict(type='message', id='later', message=dict(role='user', content='More')))
        self.save()
        original = self.path.read_bytes()
        self.assertEqual(checkpoints.main(self.root, 'read', *args)['text'], 'Result')
        with patch.object(checkpoints.os, 'execv') as launch:
            def fork(omp, command):
                self.assertEqual(command[:2], [omp, '--fork'])
                fd = int(Path(command[2]).name)
                self.assertTrue(os.get_inheritable(fd))
                self.assertEqual(os.fstat(fd).st_nlink, 0)
                self.assertEqual([json.loads(line) for line in Path(command[2]).read_bytes().splitlines()], self.rows[:-1])

            launch.side_effect = fork
            command = checkpoints.main(self.root, 'fork', *args)['command']
            checkpoints.launch(*shlex.split(command)[5:])
            launch.assert_called_once()
        self.assertEqual(self.path.read_bytes(), original)
        self.rows[2]['message']['content'] = 'Changed history'
        self.save()
        with self.assertRaises(ValueError):
            checkpoints.main(self.root, 'fork', *args)

    def test_reject_ambiguous_hidden_and_replaced_messages(self):
        self.assertIn('error', self.mark('private'))
        mark = self.mark('Plan', 'user')
        self.rows.append(dict(type='message', id='another', message=dict(role='user', content='Plan')))
        self.save()
        self.assertIn('error', self.mark('Plan', 'user'))
        self.path.rename(self.path.with_suffix('.old'))
        self.save()
        with self.assertRaises(ValueError):
            checkpoints.main(self.root, 'read', mark['session'], 'user', mark['token'])
