import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import tempfile
import time
import unittest
from unittest.mock import patch

import checkpoints
import sessions


history = runpy.run_path(str(Path(__file__).with_name('prompt-times.py')))


class PromptTimesTests(unittest.TestCase):
    def test_local_calendar_days_across_utc_midnight(self):
        self.addCleanup(time.tzset)
        with patch.dict(os.environ, TZ='EST5'):
            time.tzset()
            today = datetime.date(2026, 1, 1)
            local = history['local_time']
            self.assertEqual(local('2026-01-01 05:03 UTC', today), dict(day='Today', time='00:03'))
            self.assertEqual(local('2026-01-01 04:59 UTC', today), dict(day='Yesterday', time='23:59'))
            self.assertEqual(local('2025-12-31 04:59 UTC', today), dict(day='2025-12-30', time='23:59'))

    def test_output_matches_saved_session_in_worktree_subfolder(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            (root / '.git').touch()
            cwd = root / 'sub'
            cwd.mkdir()
            path = root / 'journal.jsonl'
            entry = dict(type='message', id='a', message=dict(role='user', content='hello', timestamp=0))
            records = [dict(type='title', title='Example'), dict(type='session', id='s', cwd=str(cwd)), entry]
            path.write_text(''.join(json.dumps(row) + '\n' for row in records))
            expected = sessions.conversation(path, root, {cwd: root})['key']
            snapshot = dict(panes=[dict(pane=1, omp_session_file=str(path))])
            wanted = [history['prompt'](entry)[0], 'unsaved']
            with patch('sys.argv', ['prompt-times.py', '1', folder]), \
                    patch('sys.stdin', io.StringIO(json.dumps(dict(hashes=wanted, tokens={'other': {'x': 'user'}})))), \
                    patch('checkpoints.messages', side_effect=AssertionError('unexpected scan')), \
                    patch('subprocess.check_output', return_value=json.dumps(snapshot)), \
                    patch('subprocess.run', side_effect=AssertionError('unexpected shell call')):
                result = history['main']()
            local = datetime.datetime.fromtimestamp(0)
            self.assertEqual(result, dict(session=expected, marks={}, times=[
                dict(day=local.date().isoformat(), time=local.strftime('%H:%M')), None]))
            self.assertIn('1970-01-01 00:00 UTC', (root / 'prompt-times.json').read_text())

    def test_only_requested_checkpoints_with_matching_role_and_prefix(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'journal.jsonl'
            header = dict(type='session', cwd=folder, id='s')
            entries = [dict(type='message', id=str(i), message=dict(role=role, content=text))
                       for i, (role, text) in enumerate([('user', 'first  '), ('assistant', 'reply\n'),
                                                         ('user', 'second'), ('user', 'third')])]
            path.write_text(''.join(json.dumps(row) + '\n' for row in [header, *entries]))
            with path.resolve().open('rb') as lines:
                key = history['session_key'](lines)
            first, reply, second, _ = (token for token, _, _ in checkpoints.messages(path, ('user', 'assistant')))
            tokens = {first: 'user', reply: 'assistant', second: 'assistant', 'absent': 'user'}
            snapshot = dict(panes=[dict(pane=1, omp_session_file=str(path))])
            with patch('sys.argv', ['prompt-times.py', '1', folder]), \
                    patch('sys.stdin', io.StringIO(json.dumps(dict(hashes=[], tokens={key: tokens})))), \
                    patch('checkpoints.messages', wraps=checkpoints.messages) as scan, \
                    patch('subprocess.check_output', return_value=json.dumps(snapshot)):
                result = history['main']()
            scan.assert_called_once()
            self.assertEqual(result['marks'], {first: hashlib.sha256(b'first').hexdigest(),
                                               reply: hashlib.sha256(b'reply').hexdigest()})
            with path.open('a') as journal:
                for text in ('first', 'reply'):
                    journal.write(json.dumps(dict(type='message', message=dict(role='user', content=text))) + '\n')
            self.assertEqual(history['checkpoint_marks'](path, tokens), {reply: hashlib.sha256(b'reply').hexdigest()})

    def test_missing_pane_returns_empty_object(self):
        with patch('sys.stdin', io.StringIO('{"hashes":[],"tokens":{}}')), \
                patch('subprocess.check_output', return_value='{"panes":[]}'):
            self.assertEqual(history['main'](), {})

    def test_shared_ancestry_and_cycles(self):
        class Entries(dict):
            reads = 0

            def __getitem__(self, key):
                if isinstance(key, int):
                    self.reads += 1
                return super().__getitem__(key)

        entries = Entries({i: (i - 1, None) for i in range(100)})
        entries.update({str(i): (99, ('repeat', 'wrong')) for i in range(20)})
        entries.update({'loop': ('loop', None), 'bad': ('loop', ('repeat', 'wrong')),
                        'old': (None, ('first', 'earlier')), 'new': ('old', ('repeat', 'later'))})
        find = history['find_times']
        with patch.dict(find.__globals__, journal=lambda *_: entries):
            self.assertEqual(find([], ['repeat', 'first'], 'cache'), ['later', 'earlier'])
        self.assertLessEqual(entries.reads, 100)

    def test_identical_visible_branches_have_no_reliable_timestamp(self):
        entries = [dict(type='message', id=str(i), parentId=parent,
                        message=dict(role='user', content='repeat', timestamp=i * 60000))
                   for i, parent in enumerate([None, '0', '0'])]
        digest, _ = history['prompt'](entries[0])
        lines = [json.dumps(entry) for entry in entries] + ['{"partial":']
        self.assertEqual(history['find_times'](lines, [digest, digest]), [None, None])
        self.assertEqual(history['find_times'](lines, ['unsaved', digest]), [None, None])

    def test_earlier_branch_disambiguates_repeated_prompt(self):
        entries = [dict(type='message', id=str(i), parentId=parent,
                        message=dict(role='user', content=text, timestamp=i * 60000))
                   for i, (text, parent) in enumerate([('first', None), ('repeat', '0'),
                                                       ('other', '0'), ('repeat', '2')])]
        wanted = [history['prompt'](entries[i])[0] for i in (1, 0)]
        self.assertEqual(history['find_times'](map(json.dumps, entries), wanted),
                         ['1970-01-01 00:01 UTC', '1970-01-01 00:00 UTC'])

    def test_cached_append_retries_partial_line_and_rejects_rewrites(self):
        class Journal(io.BufferedReader):
            def __iter__(self):
                starts.append(self.tell())
                return super().__iter__()

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'journal.jsonl'
            cache = Path(folder) / 'cache.json'
            starts = []

            def lookup(*wanted):
                with Journal(io.FileIO(path)) as lines:
                    return history['find_times'](lines, list(wanted), cache)

            first = dict(type='message', id='a', message=dict(role='user', content='private', timestamp=60000))
            second = dict(type='message', id='b', parentId='a',
                          message=dict(role='user', content='another', timestamp=120000))
            a, b = (history['prompt'](entry)[0] for entry in (first, second))
            head, tail = ((json.dumps(entry) + '\n').encode() for entry in (first, second))
            path.write_bytes(head + tail[:12])
            self.assertEqual(lookup(a), ['1970-01-01 00:01 UTC'])
            self.assertNotIn('private', cache.read_text())
            self.assertEqual(lookup(b), [None])
            with path.open('ab') as file:
                file.write(tail[12:])
            self.assertEqual(lookup(b, a), ['1970-01-01 00:02 UTC', '1970-01-01 00:01 UTC'])
            self.assertEqual(starts, [0, len(head)])
            path.write_bytes(head.replace(b'60000', b'180000') + tail)
            self.assertEqual(lookup(a), ['1970-01-01 00:03 UTC'])
            path.write_bytes(head.replace(b'60000', b'240000') + tail)
            os.utime(path, (1, 1))
            self.assertEqual(lookup(a), ['1970-01-01 00:04 UTC'])
            replacement = Path(folder) / 'replacement'
            replacement.write_bytes(head + tail)
            replacement.replace(path)
            self.assertEqual(lookup(a), ['1970-01-01 00:01 UTC'])
