import json
from pathlib import Path
import runpy
import unittest


history = runpy.run_path(str(Path(__file__).with_name('prompt-times.py')))


class PromptTimesTests(unittest.TestCase):
    def test_repeated_prompts_follow_active_branch_only(self):
        entries = [dict(type='message', id=str(i), parentId=parent,
                        message=dict(role='user', content='repeat', timestamp=i * 60000))
                   for i, parent in enumerate([None, '0', '0'])]
        digest, _ = history['prompt'](entries[0])
        lines = [json.dumps(entry) for entry in entries] + ['{"partial":']
        self.assertEqual(history['find_times'](lines, [digest, digest]),
                         ['1970-01-01 00:02 UTC', '1970-01-01 00:00 UTC'])
        self.assertEqual(history['find_times'](lines, ['unsaved', digest]), [None, None])
