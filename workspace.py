"""Plan additive Tern workspace restores. Never replay an observed shell command."""
from collections import Counter
import hashlib
import json
from pathlib import Path
import subprocess
import sys

import runs
import sessions
from servers import project_root, scripts, tern_cli


def project_folder(root, cwd, known):
    if cwd not in known:
        known[cwd] = None
        try:
            folder = Path(cwd).resolve(strict=True)
            if folder.is_relative_to(root) and folder.is_dir() and project_root(folder) == root:
                known[cwd] = str(folder)
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
            pass  # A closed folder or unavailable checkout is not a restore target.
    return known[cwd]


def transform(node, leaf):
    if 'split' not in node:
        return leaf(node)
    left = transform(node['left'], leaf)
    right = transform(node['right'], leaf)
    if not left or not right:
        return left or right
    return dict(split=node['split'], ratio=node['ratio'], left=left, right=right)


def map_tabs(tabs, leaf):
    result = []
    for tab in tabs:
        tree = transform(tab['tree'], leaf)
        if tree:
            result.append(dict(name=tab['name'], tree=tree))
    return result


def services(root, ids):
    if not ids:
        return {}
    result = {}
    versions = {}
    for script in scripts(root):
        if script['id'] not in ids:
            continue
        # The launch command can stay identical while the script it runs changes.
        package = 'composer.json' if script['command'].startswith('composer ') else 'package.json'
        manifest = root / script['path'] / package
        if manifest not in versions:
            versions[manifest] = hashlib.sha256(manifest.read_bytes()).hexdigest()
        result[script['id']] = dict(script, version=versions[manifest])
    return result


def capture(root, data, live):
    paths = {pane: Path(path) for path, pane in live.items()}
    stores = sessions.stores()
    roots, known = {root: root}, {}
    counts = Counter()

    def save(pane):
        cwd = project_folder(root, pane['cwd'], known)
        if not cwd:
            return None
        if not pane['agent']:
            counts['shells'] += 1
            return {'cwd': cwd}
        path = paths.get(pane['pane'])
        if path and path.suffix == '.jsonl' and path.parent.parent in stores:
            try:
                row = sessions.conversation(path, root, roots, lambda _: '')
                if row:
                    counts['agents'] += 1
                    return {'cwd': cwd, 'session': row['key']}
            except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError):
                pass
        counts['skipped'] += 1
        return None

    tabs = map_tabs(data['tabs'], save)
    options = [dict(name=s['name'], id=s['id'], version=s['version'])
               for s in services(root, data['scripts']).values()]
    options.extend(data['runs'])
    if not tabs and not options:
        return {'error': 'No project terminals, saved OMP sessions or servers to save.'}
    snapshot = dict(tabs=tabs, options=options, agents=counts['agents'], shells=counts['shells'])
    snapshot['version'] = hashlib.sha256(json.dumps(snapshot, sort_keys=True).encode()).hexdigest()
    return dict(snapshot=snapshot, skipped=counts['skipped'])


def restore(root, data, live):
    snapshot = data['snapshot']
    existing = Counter()
    known = {}
    skipped = 0

    def count(pane):
        if not pane['agent']:
            existing[project_folder(root, pane['cwd'], known)] += 1

    map_tabs(data['tabs'], count)
    rows = {}
    if snapshot['agents']:
        rows = {row['key']: row for row in sessions.conversations(root, sessions.stores(), lambda _: '')}

    def launch(item):
        nonlocal skipped
        cwd = project_folder(root, item['cwd'], known)
        if not cwd or cwd != item['cwd']:
            skipped += 1
            return None
        if 'session' not in item:
            if existing[cwd]:
                existing[cwd] -= 1
                return None
            return {'cwd': cwd}
        row = rows.pop(item['session'], None)
        if row and row['path'] in live:
            return None
        try:
            result = sessions.resume(row, live)
            if 'command' in result:
                return dict(cwd=cwd, command=result['command'])
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
        skipped += 1
        return None

    tabs = map_tabs(snapshot['tabs'], launch)
    chosen = [item for item in snapshot['options'] if item['id'] in data['selected']]
    catalog = services(root, {item['id'] for item in chosen if 'version' in item})
    managed, configs = [], []
    for item in chosen:
        key = item['id']
        if 'version' in item:
            script = catalog.get(key)
            if script and script['version'] == item['version']:
                managed.append(script)
                continue
        elif key in data['busy']:
            continue
        elif key in data['configs']:
            result = runs.prepare(root, data['configs'][key], True)
            if 'command' in result:
                configs.append(dict(result, id=key))
                continue
        skipped += 1
    return dict(tabs=tabs, scripts=managed, runs=configs, skipped=skipped)


def main(cwd, data):
    root = Path(data['root']).resolve(strict=True)
    if str(root) != data['root'] or project_root(root) != root or str(project_root(Path(cwd).resolve(strict=True))) != data['origin']:
        return {'error': 'Project changed. Open workspaces again.'}
    live = sessions.live_panes(tern_cli('inspect'))
    if 'snapshot' in data:
        return restore(root, data, live)
    return capture(root, data, live)


if __name__ == '__main__':
    try:
        json.dump(main(sys.argv[1], json.load(sys.stdin)), sys.stdout)
    except (OSError, RuntimeError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        json.dump({'error': 'Could not verify the workspace. Check Tern and the project folder.'}, sys.stdout)
