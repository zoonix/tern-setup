"""Recent HEAD commits and GitHub Actions runs for a local checkout."""
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys


def concise(value):
    return ' '.join(value[:180].split())


def workflows(root, env):
    gh = shutil.which('gh', path=env.get('PATH', '') + ':/opt/homebrew/bin:/usr/local/bin')
    if not gh:
        return None
    try:
        output = subprocess.check_output(
            [gh, 'run', 'list', '--limit', '20', '--json', 'updatedAt,workflowName,number,status,conclusion,headBranch'],
            cwd=root, env=env, stderr=subprocess.DEVNULL, timeout=3)
        runs = json.loads(output)
        if not isinstance(runs, list):
            return None
        rows = []
        for run in runs[:20]:
            when = datetime.fromisoformat(run['updatedAt'].replace('Z', '+00:00'))
            state = concise(run['conclusion'] or run['status'])
            title = concise(run['workflowName'] or 'Workflow')
            branch = concise(run['headBranch'] or '')
            rows.append({'at': int(when.timestamp()),
                         'label': f"CI · {state} · {title} #{int(run['number'])} · {branch}"})
        return rows
    except (OSError, subprocess.SubprocessError, TypeError, ValueError, KeyError, AttributeError, OverflowError):
        return None


def snapshot(root):
    if not (Path(root) / '.git').exists():
        return None
    env = dict(os.environ, GH_PROMPT_DISABLED='1', GH_NO_UPDATE_NOTIFIER='1')
    for key in ('GH_REPO', 'GIT_DIR', 'GIT_WORK_TREE'):
        env.pop(key, None)
    # Use committer Unix seconds, not a graph's display date, to sort against window events.
    try:
        log = subprocess.check_output(
            ['/usr/bin/git', 'log', '-40', '-z', '--no-show-signature', '--format=%ct%x09%h%x09%s'],
            cwd=root, env=env, stderr=subprocess.DEVNULL, timeout=1)
    except (OSError, subprocess.SubprocessError):
        return None
    rows = []
    for record in log.decode(errors='replace').split('\0'):
        if not record:
            continue
        stamp, sha, subject = record.split('\t', 2)
        rows.append({'at': int(stamp), 'label': f'Commit · {sha} · {concise(subject)}'})
    ci = workflows(root, env)
    if ci:
        rows.extend(ci)
    return {'rows': rows, 'ci': ci is not None}


if __name__ == '__main__':
    print(json.dumps(snapshot(sys.argv[1])))
