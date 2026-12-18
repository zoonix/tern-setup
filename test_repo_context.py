import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import repo_context


def page(*nodes):
    return dict(totalCount=len(nodes), nodes=list(nodes))


def branch():
    return dict(id='PR_1', number=42, title='Fix', url='https://github.example/org/repo/pull/42',
                headRefOid='abc', state='OPEN', isDraft=True, reviewDecision='REVIEW_REQUIRED')


def thread():
    return dict(id='thread', isResolved=False, path='src/main.py', line=15,
                first=page(dict(id='comment', state='SUBMITTED', updatedAt='01', body='Fix the race')),
                last=page(dict(id='reply', state='SUBMITTED', updatedAt='02')))


def poll(errors=None, **fields):
    node = dict(branch(), statusCheckRollup=None, latestReviews=page(), reviewThreads=page())
    node.update(fields)
    with patch('repo_context.shutil.which', return_value='/bin/gh'), patch('repo_context.subprocess.run') as run:
        run.side_effect = [
            subprocess.CompletedProcess([], 0, json.dumps(branch())),
            subprocess.CompletedProcess([], 0, json.dumps({'data': {'node': node}, 'errors': errors})),
        ]
        return repo_context.pull_request('/project')['pull']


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
        reply.stdout = json.dumps(branch())
        self.assertEqual(repo_context.pull_request('/project')['pr'], 'PR #42 · Draft · Review required · Fix')
        reply.returncode = 1
        reply.stderr = b'no pull requests found for branch "topic"'
        self.assertEqual(repo_context.pull_request('/project'), {'pr': 'No PR for this branch'})
        reply.stderr = b'authentication failed'
        self.assertIn('gh auth status', repo_context.pull_request('/project')['pr'])

    def test_head_checks_and_unresolved_feedback(self):
        contexts = page(dict(name='CI', status='COMPLETED', conclusion='SUCCESS'),
                        dict(name='unit', status='IN_PROGRESS', conclusion=None),
                        dict(name='docs', status='COMPLETED', conclusion='SKIPPED'),
                        dict(context='lint', state='ERROR'))
        pending = thread()
        pending['first']['nodes'][0]['state'] = 'PENDING'
        pull = poll(headRefOid='new', reviewDecision=None, statusCheckRollup=dict(contexts=contexts),
                    reviewThreads=page(thread(), dict(isResolved=True), pending))
        self.assertTrue(pull['complete'])
        self.assertEqual(pull['head'], 'new')
        self.assertEqual(pull['review'], '')
        self.assertEqual(pull['checks'], [dict(name='CI', status='pass'), dict(name='unit', status='pending'),
                                          dict(name='docs', status='skip'), dict(name='lint', status='fail')])
        self.assertEqual(pull['threads'], [dict(id='thread', path='src/main.py', line=15,
                                                body='Fix the race', updated='reply:02')])

    def test_only_new_submitted_reviews_change_fingerprint(self):
        first, second = dict(id='one', submittedAt='01'), dict(id='two', submittedAt='02')
        before = poll(latestReviews=page(first, second))
        after = poll(latestReviews=page(second, first, dict(id='draft', submittedAt=None)))
        self.assertEqual(before['reviews'], after['reviews'])
        self.assertNotEqual(before['reviews'], poll(latestReviews=page(first, dict(id='new', submittedAt='03')))['reviews'])

    def test_truncated_or_partial_data_cannot_report_completion(self):
        self.assertFalse(poll(errors=[{'message': 'Not authorized'}])['complete'])
        self.assertFalse(poll(reviewThreads=page(dict(thread(), line='unknown')))['complete'])
        self.assertFalse(poll(latestReviews=None)['complete'])
        self.assertFalse(poll(reviewThreads=dict(totalCount=1, nodes=[]))['complete'])
        self.assertFalse(poll(statusCheckRollup=dict(contexts=dict(totalCount=1, nodes=[])))['complete'])
        long = thread()
        long['first']['nodes'][0]['body'] = 'a' * 10000
        pull = poll(reviewThreads=page(long))
        self.assertFalse(pull['complete'])
        self.assertTrue(pull['threads'][0]['body'].endswith('…'))

    @patch('repo_context.shutil.which', return_value='/bin/gh')
    @patch('repo_context.subprocess.run')
    def test_failed_github_response_keeps_worktrees(self, run, _):
        listing = b'worktree /project\0branch refs/heads/topic\0\0'
        with patch('repo_context.subprocess.check_output', return_value=listing):
            run.side_effect = [subprocess.CompletedProcess([], 0, json.dumps(branch())),
                               subprocess.TimeoutExpired('gh', 4)]
            result = repo_context.snapshot('/project')
            self.assertFalse(result['pull']['complete'])
            self.assertEqual(result['trees'][0]['branch'], 'topic')
            self.assertIn('PR #42', result['pr'])
            run.side_effect = [subprocess.CompletedProcess([], 0, '{')]
            result = repo_context.snapshot('/project')
            self.assertNotIn('pull', result)
            self.assertEqual(result['total'], 1)
