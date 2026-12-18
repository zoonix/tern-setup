import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import session_search
import sessions


def turn(role, content, **metadata):
    return dict(type='message', message=dict(role=role, content=content, **metadata))


def records(*entries):
    return b''.join(json.dumps(entry).encode() + b'\n' for entry in entries)


class MatchTests(unittest.TestCase):
    def test_visible_text_only(self):
        data = records(dict(type='title', title='hidden'),
                       dict(type='custom', message=dict(role='user', content='hidden')),
                       turn('toolResult', 'hidden', name='user'), turn('system', 'hidden'),
                       turn('user', 'first', secrets={'token': 'hidden'}),
                       turn('assistant', [dict(type='thinking', text='hidden'),
                                          dict(type='toolCall', arguments={'text': 'hidden'}),
                                          dict(type='text', text='Second'), None,
                                          dict(type='text', text='part')]))
        self.assertIsNone(session_search.match(io.BytesIO(data), 'hidden'))
        self.assertEqual(session_search.match(io.BytesIO(data), 'second part'), 'Second part')

    def test_late_literal_hit_across_broken_turns(self):
        data = records(turn('user', 'abc'), turn('toolResult', 'x' * 100000))
        data += b'{"message":{"role":"user"\n'
        data += records(turn('user', [dict(type='text', text=5)]),
                        turn('assistant', 'x' * 300 + ' A.C[2] ' + 'y' * 300))
        data += b'{"type":"message","message":{"role":"user","content":"pending'
        excerpt = session_search.match(io.BytesIO(data), 'a.c[2]')
        self.assertIn('A.C[2]', excerpt)
        self.assertLessEqual(len(excerpt), 120)
        self.assertIsNone(session_search.match(io.BytesIO(data), 'pending'))


class SearchTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.root = self.base / 'repo'
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        self.bucket = self.base / 'sessions' / 'bucket'
        self.bucket.mkdir(parents=True)

    def journal(self, name, timestamp, cwd=None):
        path = self.bucket / (name + '.jsonl')
        path.write_bytes(records(dict(type='title', title=name),
                                 dict(type='session', id=name, cwd=str(cwd or self.root)),
                                 turn('user', 'unrelated opening'),
                                 turn('user', [dict(type='text', text='Try $(example)')]),
                                 turn('assistant', 'another $(example)')))
        os.utime(path, (timestamp, timestamp))
        return path

    def test_cli_scopes_hits_and_preserves_resume_key(self):
        path = self.journal('Review', 1)
        self.journal('Outside', 2, self.base)
        result = subprocess.run([sys.executable, '-B', session_search.__file__, str(self.root)],
                                env={**os.environ, 'OMP_AGENT_DIR': str(self.base)},
                                input='$(example)', text=True, capture_output=True, check=True)
        self.assertEqual(result.stderr, '')
        listing = json.loads(result.stdout)
        self.assertEqual(listing['root'], str(self.root))
        self.assertFalse(listing['truncated'])
        item, = listing['items']
        self.assertEqual(item['label'], 'Review · Try $(example)')
        self.assertEqual(item['key'], sessions.conversation(path, self.root, {self.root: self.root})['key'])

    def test_newest_matches_and_exact_limit(self):
        self.journal('old', 1)
        self.journal('new', 3)
        with patch.dict(os.environ, OMP_AGENT_DIR=str(self.base)), patch.object(session_search, 'LIMIT', 2):
            self.assertFalse(session_search.main(self.root, 'example')['truncated'])
            self.journal('middle', 2)
            listing = session_search.main(self.root, 'example')
        self.assertTrue(listing['truncated'])
        self.assertEqual([item['label'] for item in listing['items']],
                         ['new · Try $(example)', 'middle · Try $(example)'])
