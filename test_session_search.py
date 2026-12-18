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
        self.assertEqual(session_search.match(io.BytesIO(data), 'second part'), 'Assistant: 【Second part】')
        self.assertIsNone(session_search.exchange(io.BytesIO(data), 'hidden'))

    def test_exchange_follows_ancestry_through_tools_and_skips_siblings(self):
        data = records(
            dict(turn('user', 'First prompt'), id='a', parentId=None),
            dict(turn('assistant', [dict(type='text', text='Checking'),
                                    dict(type='toolCall', arguments='secret')]), id='b', parentId='a'),
            dict(turn('toolResult', 'secret'), id='c', parentId='b'),
            dict(turn('user', 'Other prompt'), id='d', parentId=None),
            dict(turn('assistant', 'Other answer', stopReason='stop'), id='e', parentId='d'),
            dict(turn('assistant', 'Final\nanswer'), id='f', parentId='c'))
        pair = dict(prompt='First prompt', reply='Final\nanswer')
        self.assertEqual(session_search.exchange(io.BytesIO(data), 'prompt'), dict(role='user', **pair))
        self.assertEqual(session_search.exchange(io.BytesIO(data), 'FINAL'), dict(role='assistant', **pair))
        self.assertIsNone(session_search.exchange(io.BytesIO(data), 'secret'))

    def test_unpaired_messages_do_not_borrow_adjacent_text(self):
        data = records(turn('user', 'Pending'), turn('assistant', 'Checking', stopReason='toolUse'),
                       dict(turn('assistant', 'Orphan'), id='a', parentId='missing'))
        self.assertEqual(session_search.exchange(io.BytesIO(data), 'pending'), dict(role='user', prompt='Pending'))
        self.assertEqual(session_search.exchange(io.BytesIO(data), 'orphan'), dict(role='assistant', reply='Orphan'))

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
        self.assertEqual(item['label'], 'Review · You: Try 【$(example)】')
        self.assertEqual(item['key'], sessions.conversation(path, self.root, {self.root: self.root})['key'])

    def test_cli_exchange_rechecks_key_and_match(self):
        path = self.journal('Review', 1)
        key = sessions.conversation(path, self.root, {self.root: self.root})['key']

        def lookup(query):
            result = subprocess.run([sys.executable, '-B', session_search.__file__, str(self.root), key, 'exchange'],
                                    env={**os.environ, 'OMP_AGENT_DIR': str(self.base)},
                                    input=query, text=True, capture_output=True, check=True)
            return json.loads(result.stdout)

        self.assertEqual(lookup('$(example)'), dict(root=str(self.root), cwd=str(self.root), role='user',
                                                   prompt='Try $(example)', reply='another $(example)'))
        self.assertIn('error', lookup('gone'))
        path.rename(path.with_suffix('.old'))
        self.journal('Review', 2)
        self.assertIn('error', lookup('$(example)'))

    def test_newest_matches_and_exact_limit(self):
        self.journal('old', 1)
        self.journal('new', 3)
        with patch.dict(os.environ, OMP_AGENT_DIR=str(self.base)), patch.object(session_search, 'LIMIT', 2):
            self.assertFalse(session_search.main(self.root, 'example')['truncated'])
            self.journal('middle', 2)
            listing = session_search.main(self.root, 'example')
        self.assertTrue(listing['truncated'])
        self.assertEqual([item['label'] for item in listing['items']],
                         ['new · You: Try $(【example】)', 'middle · You: Try $(【example】)'])
