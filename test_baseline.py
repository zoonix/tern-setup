from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from baseline import snapshot


class BaselineTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.git('init', '-q')

    def git(self, *args, data=None):
        return subprocess.check_output(['/usr/bin/git', '-C', self.root, *args], input=data).strip().decode()

    def test_submodule_without_commits_does_not_break_snapshot(self):
        self.git('init', '-q', 'sub')
        tree = self.git('-C', 'sub', 'mktree', data=b'')
        commit = self.git('-C', 'sub', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                          'commit-tree', tree, '-m', 'one')
        self.git('update-index', '--add', '--cacheinfo', '160000', commit, 'sub')
        (self.root / 'sub' / 'draft').write_text('x')  # Untracked content marks the gitlink dirty.
        before = snapshot(self.root)['files']
        self.git('-C', 'sub', 'update-ref', 'HEAD', commit)
        self.assertNotEqual(before['sub'], snapshot(self.root, before)['files']['sub'])

    def test_submodule_moves_between_two_non_index_commits(self):
        self.git('init', '-q', 'sub')
        tree = self.git('-C', 'sub', 'mktree', data=b'')
        first, second, third = [self.git('-C', 'sub', '-c', 'user.name=Test', '-c',
                                         'user.email=test@example.invalid', 'commit-tree', tree, '-m', name)
                                for name in ('one', 'two', 'three')]
        self.git('update-index', '--add', '--cacheinfo', '160000', first, 'sub')
        self.git('-C', 'sub', 'update-ref', 'HEAD', second)
        before = snapshot(self.root)['files']
        self.git('-C', 'sub', 'update-ref', 'HEAD', third)
        self.assertNotEqual(before['sub'], snapshot(self.root, before)['files']['sub'])

    def test_worktree(self):
        sub = self.root / 'nested'
        sub.mkdir()
        self.assertEqual(snapshot(sub), {'root': str(self.root), 'files': {}})
        file = sub / 'a b\nc'
        file.write_bytes(b'first\0')
        link = sub / 'link'
        link.symlink_to(file)
        before = snapshot(sub)['files']
        file.write_bytes(b'other\0')
        after = snapshot(self.root)['files']
        self.assertNotEqual(before['nested/a b\nc'], after['nested/a b\nc'])
        self.assertEqual(before['nested/link'], after['nested/link'])
        file.unlink()
        self.assertEqual(snapshot(sub)['files'], {'nested/link': before['nested/link']})

    def test_comparison_does_not_open_new_files(self):
        old = self.root / 'existing\nfile'
        old.write_text('before')
        before = snapshot(self.root)['files']
        old.write_text('after')
        new = self.root / 'generated'
        new.touch()
        with patch('baseline.open', wraps=open) as opened:
            after = snapshot(self.root, before)['files']
        self.assertNotEqual(before[old.name], after[old.name])
        self.assertEqual([call.args[0] for call in opened.call_args_list], [old])
        self.assertNotIn(new.name, after)

    def test_staged_and_unstaged_changes_are_independent(self):
        file = self.root / 'tracked'
        file.write_text('unchanged worktree')
        def stage(data):
            blob = self.git('hash-object', '-w', '--stdin', data=data)
            self.git('update-index', '--add', '--cacheinfo', '100644', blob, file.name)
            return snapshot(self.root)['files']['tracked']

        first = stage(b'one')
        second = stage(b'two')
        self.assertNotEqual(first, second)
        file.write_text('different worktree')
        index = self.root / '.git' / 'index'
        original = index.read_bytes()
        third = snapshot(self.root)['files']['tracked']
        self.assertNotEqual(second, third)
        file.unlink()
        self.assertNotEqual(third, snapshot(self.root)['files']['tracked'])
        self.assertEqual(original, index.read_bytes())
