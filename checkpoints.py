"""Resolve bookmarks against local OMP journals without storing conversation text."""
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

import sessions
from servers import project_root, tern_cli


def locate(root, pane, role, digest):
    live = sessions.live_panes(tern_cli('inspect'))
    path = next((Path(p) for p, owner in live.items() if owner == pane), None)
    if not path or path.parent.parent not in sessions.stores() or path.suffix != '.jsonl':
        return {'error': 'Wait for OMP to save this conversation in the local session store.'}
    row = sessions.conversation(path, root, {root: root})
    if not row:
        return {'error': 'The conversation is no longer in this project.'}
    found = None
    for token, _, text in messages(path, (role,)):
        if hashlib.sha256(text.rstrip().encode()).hexdigest() == digest:
            if found:
                return {'error': 'This message occurs more than once. Bookmark a unique message nearby.'}
            found = token
    if not found:
        return {'error': 'No matching saved message. Try again after the turn finishes.'}
    return {'session': row['key'], 'token': found, 'role': role}


def messages(path, roles, output=None):
    # Hash the immutable prefix, not OMP's editable first-line title slot.
    prefix = hashlib.sha256()
    with open(path, 'rb') as stream:
        for index, line in enumerate(stream):
            if not line.endswith(b'\n'):
                break
            if output is not None:
                output.write(line)
            if index == 0 and json.loads(line).get('type') == 'title':
                continue
            prefix.update(line)
            message = sessions.visible_message(line, roles)
            if message:
                yield prefix.hexdigest(), message[0], message[1]


def resolve(row, key, role, token, output=None):
    if row and row['key'] == key:
        for actual, _, text in messages(row['path'], (role,), output):
            if actual == token:
                return text
    raise ValueError('Checkpoint changed or disappeared')


def launch(cwd, path, key, role, token):
    # An unlinked journal can't leak a transcript if Tern kills the pane mid-fork.
    with tempfile.TemporaryFile() as source:
        root = project_root(Path(cwd).resolve(strict=True))
        row = sessions.conversation(Path(path).resolve(strict=True), root, {root: root})
        resolve(row, key, role, token, source)
        source.seek(0)
        omp = shutil.which('omp') or str(Path.home() / 'Library/Application Support/Tern/omp/bin/omp')
        os.set_inheritable(source.fileno(), True)
        os.execv(omp, [omp, '--fork', f'/dev/fd/{source.fileno()}'])


def main(cwd, action, *args):
    root = project_root(Path(cwd).resolve(strict=True))
    if action == 'mark':
        pane, role, digest = args
        return dict(root=str(root), **locate(root, int(pane), role, digest))
    row = next((r for r in sessions.conversations(root, sessions.stores()) if r['key'] == args[0]), None)
    text = resolve(row, *args)
    if action == 'read':
        return {'root': str(root), 'text': text}
    command = shlex.join([sys.executable, '-B', '-Es', str(Path(__file__).resolve()), 'launch', row['cwd'], row['path'], *args])
    return {'root': str(root), 'cwd': row['cwd'], 'command': command}


if __name__ == '__main__':
    try:
        if sys.argv[1] == 'launch':
            sys.exit(launch(*sys.argv[2:]))
        json.dump(main(*sys.argv[1:]), sys.stdout)
    except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError):
        if sys.argv[1] == 'launch':
            sys.exit('Could not fork this checkpoint. Check the original journal.')
        json.dump({'error': 'Checkpoint unavailable. Check the original journal and project.'}, sys.stdout)
