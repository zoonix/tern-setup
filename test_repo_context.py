import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import repo_context


class ContextTests(unittest.TestCase):
    def test_current_first_and_literal_paths(self):
        root = str(Path('/tmp/feature tree').resolve())
        rows = repo_context.worktrees(root, 'worktree /other\nfolder\0HEAD 123456789\0detached\0locked reason\0\0'
                                     f'worktree {root}\0branch refs/heads/topic/test\0\0')
        self.assertEqual(rows[0]['name'], 'topic/test')
        self.assertTrue(rows[0]['current'])
        self.assertEqual(rows[1]['path'], '/other\nfolder')
        self.assertEqual(rows[1]['name'], 'Detached 12345678 · locked')

    @patch('repo_context.shutil.which', return_value=None)
    def test_no_gh_keeps_local_info(self, _):
        with tempfile.TemporaryDirectory() as root:
            subprocess.check_call(['/usr/bin/git', 'init', '-q', '-b', 'topic', root])
            result = repo_context.snapshot(root)
            self.assertEqual(result['trees'][0]['name'], 'topic')
            self.assertIn('install GitHub CLI', result['pr'])

    @patch('repo_context.shutil.which', return_value='/bin/gh')
    @patch('repo_context.subprocess.run')
    def test_branch_pr(self, run, _):
        reply = run.return_value
        reply.returncode = 0
        reply.stdout = json.dumps(dict(number=42, title='Fix', state='OPEN', isDraft=True, reviewDecision='REVIEW_REQUIRED'))
        self.assertEqual(repo_context.pull_request('/project'), 'PR #42 · Draft · Review required · Fix')
        reply.returncode = 1
        reply.stderr = b'no pull requests found for branch "topic"'
        self.assertEqual(repo_context.pull_request('/project'), 'No PR for this branch')
        reply.stderr = b'authentication failed'
        self.assertIn('gh auth status', repo_context.pull_request('/project'))
