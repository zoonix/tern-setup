from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest

import runs


class RunTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve() / 'project'
        self.root.mkdir()
        self.config = dict(name='Example', command='echo', cwd='.', args='', env='')

    def test_launch_keeps_arguments_and_environment_literal(self):
        cwd = self.root / "app's folder"
        cwd.mkdir()
        (cwd / "test 'tool").symlink_to('/bin/sh')
        args = ['-c', 'printf "%s\\n" "$TITLE" "$EMPTY" "$@"', 'test',
                '$(echo expanded)', "a'b; exit 1", '', '*', '=ls', 'two words', '$HOME', "a\\'b", 'c\\']
        config = dict(self.config, cwd=cwd.name, command="./test 'tool",
                      env='TITLE="two words=$HOME" EMPTY=', args=shlex.join(args))
        self.assertEqual(runs.prepare(self.root, config, launch=False), {})
        result = runs.prepare(self.root, config, launch=True)
        self.assertEqual(result['cwd'], str(cwd))
        output = subprocess.check_output(['/bin/sh', '-c', result['command']], cwd=cwd, text=True)
        self.assertEqual(output.splitlines(), ['two words=$HOME', '', *args[3:]])

    def test_invalid_settings_do_not_become_env_options_or_commands(self):
        for field, value in [('command', '-S'), ('command', 'X=yes'), ('command', ' '),
                             ('env', '-i'), ('env', '1BAD=value'), ('env', 'NOT-VALID=value'),
                             ('env', 'A=1 A=2'), ('env', 'A=value other'), ('env', 'A="secret'),
                             ('args', "unterminated'"), ('args', 'a\x00b'), ('args', 'a\nb')]:
            with self.subTest(field=field, value=value):
                result = runs.prepare(self.root, {**self.config, field: value}, launch=True)
                self.assertIn('error', result)
                self.assertNotIn('secret', result['error'])
                self.assertNotIn('command', result)

    def test_cwd_must_still_be_inside_project_at_launch(self):
        folder = self.root / 'sub'
        folder.mkdir()
        link = self.root / 'link'
        link.symlink_to(folder)
        self.assertEqual(runs.prepare(self.root, dict(self.config, cwd='link'), launch=True)['cwd'], str(folder))
        link.unlink()
        link.symlink_to(self.root.parent)
        (self.root / 'file').touch()
        for cwd in ('link', '..', '../project', 'missing', 'file', str(folder)):
            with self.subTest(cwd=cwd):
                self.assertIn('error', runs.prepare(self.root, dict(self.config, cwd=cwd), launch=True))

    def test_reject_changed_project_before_preparing_command(self):
        self.assertIn('error', runs.main(str(self.root), str(self.root.parent), 'run'))
