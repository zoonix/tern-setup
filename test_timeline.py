import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import timeline


class TimelineTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name) / 'local checkout'
        self.root.mkdir()
        git = ['/usr/bin/git', '-C', self.root]
        subprocess.check_call([*git, 'init', '-q'])
        subprocess.check_call([*git, '-c', 'user.name=Local', '-c', 'user.email=test@example.org',
                               'commit', '-qm', 'Fix\tparser café\n\nprivate body', '--allow-empty', '--no-gpg-sign'],
                              env=dict(os.environ, GIT_COMMITTER_DATE='2025-01-01T00:00:00Z'))

    @patch('timeline.shutil.which', return_value=None)
    def test_local_history_without_gh(self, _):
        result = timeline.snapshot(self.root)
        self.assertFalse(result['ci'])
        commit, = result['rows']
        self.assertEqual(commit['at'], 1735689600)
        self.assertRegex(commit['label'], r'^Commit · [a-f0-9]+ · Fix parser café$')
        self.assertIsNone(timeline.snapshot(self.root.parent))

    @patch.dict(os.environ, GH_REPO='other/project', GIT_DIR='/elsewhere')
    def test_repository_runs_have_real_status_and_update_time(self):
        run = dict(workflowName='Build', number=15, status='completed', conclusion='failure',
                   headBranch='topic', updatedAt='2025-01-01T01:10:00+01:00')
        runs = [run, dict(run, number=16, status='in_progress', conclusion='', updatedAt='2025-01-01T00:30:00Z')]
        gh = self.root / 'gh'
        gh.write_text('#!/bin/sh\n[ -e .git ] && [ -z "$GH_REPO" ] && [ "$1 $2" = "run list" ] || exit 1\n'
                      f"echo '{json.dumps(runs)}'\n")
        gh.chmod(0o700)
        with patch('timeline.shutil.which', return_value=str(gh)):
            result = timeline.snapshot(self.root)
        self.assertTrue(result['ci'])
        _, failed, running = result['rows']
        self.assertEqual(failed, {'at': 1735690200, 'label': 'CI · failure · Build #15 · topic'})
        self.assertEqual(running, {'at': 1735691400, 'label': 'CI · in_progress · Build #16 · topic'})

    def test_bad_github_response_keeps_commits(self):
        for gh in ('/usr/bin/false', '/bin/echo'):
            with patch('timeline.shutil.which', return_value=gh):
                result = timeline.snapshot(self.root)
            self.assertFalse(result['ci'])
            self.assertIn('Fix parser', result['rows'][0]['label'])
