"""Resolve local project journals. Only explicit content searches read past the opening prompt."""
import datetime
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys

from servers import project_root, tern_cli


def stores():
    configured = os.environ.get('OMP_AGENT_DIR')
    agents = [Path(configured).expanduser()] if configured else [
        Path.home() / '.omp/agent', Path.home() / '.pi/agent']
    return {path.resolve() for agent in agents if agent.is_absolute()
            for path in [agent / 'sessions'] if path.is_dir()}


def visible_message(line, roles):
    try:
        entry = json.loads(line)
    except (ValueError, RecursionError):
        return None
    if not isinstance(entry, dict) or entry.get('type') != 'message':
        return None
    message = entry.get('message')
    if not isinstance(message, dict) or message.get('role') not in roles:
        return None
    text = message.get('content')
    if isinstance(text, list):
        text = ' '.join(part['text'] for part in text if isinstance(part, dict)
                        and part.get('type') == 'text' and isinstance(part.get('text'), str))
    return (message['role'], text) if isinstance(text, str) and text else None


def opening(stream):
    remaining = 65536
    while remaining:
        line = stream.readline(remaining)
        remaining -= len(line)
        if not line.endswith(b'\n'):
            break
        message = visible_message(line, ('user',))
        if message:
            return ' '.join(message[1].split())[:120]
    return ''


def conversation(path, root, roots, excerpt_for=opening):
    with path.open('rb') as stream:
        first = json.loads(stream.readline(16384))
        title = first.get('title') if first.get('type') == 'title' else None
        header = json.loads(stream.readline(16384)) if first.get('type') == 'title' else first
        if header.get('type') != 'session':
            return None
        sid, folder = header['id'], header['cwd']
        if not isinstance(sid, str) or not sid or not isinstance(folder, str) or not os.path.isabs(folder):
            return None
        cwd = Path(folder).resolve(strict=True)
        if not cwd.is_relative_to(root) or not cwd.is_dir():
            return None
        if cwd not in roots:
            roots[cwd] = project_root(cwd)
        if roots[cwd] != root:
            return None
        stat = os.fstat(stream.fileno())
        # Appending turns does not change the conversation; replacing the file does.
        identity = [str(root), str(path), sid, str(cwd), stat.st_dev, stat.st_ino]
        key = hashlib.sha256(json.dumps(identity).encode()).hexdigest()
        excerpt = excerpt_for(stream)
        if excerpt is None:
            return None
        name = ' '.join(title.split())[:120] if isinstance(title, str) else ''
        return dict(key=key, path=str(path), cwd=str(cwd), id=sid, updated=stat.st_mtime,
                    title=name or excerpt or 'Untitled', excerpt=excerpt if name and name != excerpt else '')


def conversations(root, directories, excerpt_for=opening):
    roots = {root: root}
    for directory in directories:
        for bucket in directory.iterdir():
            if bucket.is_symlink() or not bucket.is_dir():
                continue
            for path in bucket.glob('*.jsonl'):
                if path.is_symlink() or not path.is_file():
                    continue
                try:
                    row = conversation(path, root, roots, excerpt_for)
                except (OSError, RuntimeError, ValueError, TypeError, KeyError, AttributeError, RecursionError):
                    continue  # One removed or incomplete journal must not hide the others.
                if row:
                    yield row


def live_panes(snapshot):
    result = {}
    for pane in snapshot['panes']:
        path = pane.get('omp_session_file')
        hops = (pane.get('identity') or {}).get('hops') or []
        if path and pane.get('exited') is None and all(h.get('method') == 'local' for h in hops):
            result[str(Path(path).resolve())] = pane['pane']
    return result


def listing(root, rows, live):
    items = []
    for row in sorted(rows, key=lambda r: r['updated'], reverse=True):
        folder = Path(row['cwd']).relative_to(root)
        stamp = datetime.datetime.fromtimestamp(row['updated'], datetime.timezone.utc).strftime('%Y-%m-%d %H:%M UTC')
        label = row['title'] + (' · ' + row['excerpt'] if row['excerpt'] else '')
        detail = ('Open · ' if row['path'] in live else '') + stamp + ' · ' + row['id'][:8]
        if folder.parts:
            label += ' · ' + str(folder)[:120]
        items.append(dict(label=label, detail=detail, key=row['key']))
    return dict(root=str(root), items=items)


def resume(row, live, fork=False):
    if not row:
        return {'error': 'Conversation changed or disappeared. Open Project sessions again.'}
    omp = shutil.which('omp') or str(Path.home() / 'Library/Application Support/Tern/omp/bin/omp')
    if fork:
        # OMP copies the journal and artifacts to a new identity; never resume the source.
        return {'cwd': row['cwd'], 'command': shlex.join([omp, '--fork', row['path']])}
    pane = live.get(row['path'])
    if pane is not None:
        return {'pane': pane}
    result = subprocess.run([omp, 'session', 'lease', '--json', '--', row['id']],
                            capture_output=True, timeout=2, check=True)
    lease = json.loads(result.stdout)
    if lease.get('held'):
        return {'error': 'This conversation is open elsewhere.'}
    if lease.get('held') != [] or lease.get('unknown') != []:
        return {'error': 'Could not verify conversation ownership.'}
    return {'cwd': row['cwd'], 'command': shlex.join([omp, '--resume', row['path']])}


def main(cwd, key=None, mode=None):
    root = project_root(Path(cwd).resolve(strict=True))
    rows = conversations(root, stores())
    if not key:
        return listing(root, rows, live_panes(tern_cli('inspect')))
    row = next((r for r in rows if r['key'] == key), None)
    if mode == 'fork':
        return resume(row, {}, fork=True)
    return resume(row, live_panes(tern_cli('inspect')))


if __name__ == '__main__':
    try:
        json.dump(main(*sys.argv[1:]), sys.stdout)
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError):
        json.dump({'error': 'Could not verify local OMP sessions. Check Tern and OMP availability.'}, sys.stdout)
