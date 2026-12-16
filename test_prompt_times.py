import io
import json
import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch


history = runpy.run_path(str(Path(__file__).with_name('prompt-times.py')))


class PromptTimesTests(unittest.TestCase):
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
