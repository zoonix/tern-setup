"""On-demand Git worktrees and the current branch's GitHub pull request."""
import json
import os
import shutil
import subprocess
import sys


def worktrees(root, listing):
    rows = []
    for record in listing.rstrip('\0').split('\0\0'):
        fields = dict(field.partition(' ')[::2] for field in record.split('\0'))
        path = fields['worktree']
        if 'bare' in fields:
            continue
        current = os.path.realpath(path) == root
        branch = fields.get('branch', '').removeprefix('refs/heads/')
        name = branch or 'Detached ' + fields.get('HEAD', '')[:8]
        if 'prunable' in fields:
            name += ' · missing'
        elif 'locked' in fields:
            name += ' · locked'
        rows.append({'path': path, 'name': name, 'current': current, 'branch': branch})
    rows.sort(key=lambda row: not row['current'])
    return rows


def pull_request(root):
    gh = shutil.which('gh', path=os.environ.get('PATH', '') + ':/opt/homebrew/bin:/usr/local/bin')
    if not gh:
        return 'PR unavailable · install GitHub CLI (gh)'
    try:
        result = subprocess.run([gh, 'pr', 'view', '--json', 'number,title,state,isDraft,reviewDecision'],
                                cwd=root, env={**os.environ, 'GH_PROMPT_DISABLED': '1', 'GH_NO_UPDATE_NOTIFIER': '1'},
                                capture_output=True, timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        return 'PR lookup failed · retry later'
    if result.returncode:
        if b'no pull requests found for branch' in result.stderr:
            return 'No PR for this branch'
        return 'PR unavailable · check GitHub remote and gh auth status'
    pr = json.loads(result.stdout)
    state = 'Draft' if pr['state'] == 'OPEN' and pr['isDraft'] else pr['state'].capitalize()
    review = (pr.get('reviewDecision') or '').replace('_', ' ').capitalize()
    return ' · '.join(filter(None, [f"PR #{pr['number']}", state, review, pr['title'][:160]]))


def snapshot(root):
    root = os.path.realpath(root)
    listing = subprocess.check_output(['/usr/bin/git', '-C', root, 'worktree', 'list', '--porcelain', '-z'])
    rows = worktrees(root, listing.decode(errors='replace'))
    if not rows or not rows[0]['current']:
        raise ValueError('Worktree changed')
    detached = not rows[0]['branch']
    return {'trees': rows[:5], 'total': len(rows), 'pr': 'Detached HEAD · no branch PR' if detached else pull_request(root)}


if __name__ == '__main__':
    print(json.dumps(snapshot(sys.argv[1])))
