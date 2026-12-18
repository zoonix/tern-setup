import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import workspace


class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name).resolve()
        self.root = base / 'project'
        self.web = self.root / 'web'
        self.web.mkdir(parents=True)
        subprocess.run(['git', 'init', '-q', self.root], check=True)
        self.path = base / 'sessions' / 'test' / 'one.jsonl'
        self.path.parent.mkdir(parents=True)
        self.path.write_text(json.dumps(dict(type='session', id='one', cwd=str(self.root))) + '\n')
        self.live = {'panes': [dict(pane=4, omp_session_file=str(self.path))]}
        for mock in (patch.dict(os.environ, OMP_AGENT_DIR=str(base)), patch.object(workspace, 'tern_cli', return_value=self.live)):
            mock.start()
            self.addCleanup(mock.stop)
        self.shell = dict(agent=False, pane=3, cwd=str(self.web))
        agent = dict(agent=True, pane=4, cwd=str(self.root))
        self.data = dict(origin=str(self.root), root=str(self.root), scripts={}, runs=[], busy={},
                         tabs=[dict(name='Develop', tree=dict(split='right', ratio=0.3, left=self.shell, right=agent))])

    def save(self):
        return workspace.main(self.root, self.data)['snapshot']

    def restore(self, snapshot, **kwargs):
        return workspace.main(self.root, dict(self.data, snapshot=snapshot, **kwargs))

    def test_reopen_only_missing_panes_and_recheck_session_lease(self):
        snapshot = self.save()
        self.assertNotIn(str(self.path), json.dumps(snapshot))
        self.assertEqual(self.restore(snapshot)['tabs'], [])
        self.live['panes'].clear()
        self.data['tabs'] = []
        real = subprocess.run
        def lease(args, **opts):
            if 'lease' in args:
                return subprocess.CompletedProcess(args, 0, b'{"held":[],"unknown":[]}')
            return real(args, **opts)

        def held(args, **opts):
            if 'lease' in args:
                return subprocess.CompletedProcess(args, 0, b'{"held":["another"],"unknown":[]}')
            return real(args, **opts)

        with patch.object(subprocess, 'run', side_effect=held):
            result = self.restore(snapshot)
            self.assertEqual(result['skipped'], 1)
            self.assertEqual(result['tabs'][0]['tree'], {'cwd': str(self.web)})
        with patch.object(subprocess, 'run', side_effect=lease):
            tab, = self.restore(snapshot)['tabs']
        self.assertEqual(tab['name'], 'Develop')
        self.assertEqual(tab['tree']['ratio'], 0.3)
        self.assertEqual(tab['tree']['left'], {'cwd': str(self.web)})
        self.assertIn('--resume', tab['tree']['right']['command'])
        self.path.rename(self.path.with_suffix('.old'))
        self.path.write_text(self.path.with_suffix('.old').read_text())
        result = self.restore(snapshot)
        self.assertEqual(result['tabs'][0]['tree'], {'cwd': str(self.web)})
        self.assertEqual(result['skipped'], 1)

    def test_preserve_shell_multiplicity_and_exclude_nested_checkout(self):
        nested = self.root / 'nested'
        subprocess.run(['git', 'init', '-q', nested], check=True)
        self.data['tabs'].extend([dict(name='', tree=self.shell), dict(name='', tree=dict(self.shell, cwd=str(nested)))])
        snapshot = self.save()
        self.assertEqual(snapshot['shells'], 2)
        self.data['tabs'] = self.data['tabs'][:1]
        self.assertEqual(self.restore(snapshot)['tabs'], [dict(name='', tree={'cwd': str(self.web)})])
        self.web.rmdir()
        self.web.symlink_to(nested)
        self.assertEqual(self.restore(snapshot)['tabs'], [])

    def test_servers_require_selection_and_unchanged_manifest(self):
        manifest = self.root / 'package.json'
        manifest.write_text('{"scripts":{"dev":"echo initial"}}')
        script, = workspace.scripts(self.root)
        self.data.update(scripts={script['id']: True}, runs=[dict(id='config', name='Web')])
        snapshot = self.save()
        self.assertNotIn('echo initial', json.dumps(snapshot))
        self.assertEqual(self.restore(snapshot, selected={})['scripts'], [])
        selected = {script['id']: True, 'config': True}
        config = dict(name='Web', command='echo', args='"hello world"', env='', cwd='web')
        prepared = self.restore(snapshot, selected=selected, configs={'config': config})
        self.assertEqual(prepared['scripts'][0]['name'], 'dev')
        self.assertEqual(prepared['runs'][0]['cwd'], str(self.web))
        duplicate = self.restore(snapshot, selected=selected, configs={'config': config}, busy={'config': True})
        self.assertEqual(duplicate['runs'], [])
        manifest.write_text('{"scripts":{"dev":"echo different"}}')
        stale = self.restore(snapshot, selected=selected, configs={})
        self.assertEqual((stale['runs'], stale['scripts'], stale['skipped']), ([], [], 2))
