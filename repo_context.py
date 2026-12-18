"""Git worktrees and the current branch's GitHub pull request."""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
from urllib.parse import urlsplit


PULL_QUERY = '''query($id: ID!) {
  node(id: $id) {
    ... on PullRequest {
      id number url title headRefOid state isDraft reviewDecision
      statusCheckRollup {
        contexts(first: 100) {
          totalCount nodes {
            ... on CheckRun { name status conclusion }
            ... on StatusContext { context state }
          }
        }
      }
      latestReviews(first: 100) { totalCount nodes { id submittedAt } }
      reviewThreads(last: 100) {
        totalCount nodes {
          id path line isResolved
          first: comments(first: 1) { nodes { id state updatedAt body } }
          last: comments(last: 1) { nodes { id state updatedAt } }
        }
      }
    }
  }
}'''

CHECK_STATES = {
    'SUCCESS': 'pass', 'SKIPPED': 'skip', 'NEUTRAL': 'skip',
    'EXPECTED': 'pending', 'PENDING': 'pending', 'QUEUED': 'pending',
    'IN_PROGRESS': 'pending', 'REQUESTED': 'pending', 'WAITING': 'pending',
    'FAILURE': 'fail', 'ERROR': 'fail', 'ACTION_REQUIRED': 'fail', 'CANCELLED': 'fail',
    'STALE': 'fail', 'STARTUP_FAILURE': 'fail', 'TIMED_OUT': 'fail',
}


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


def _summary(pr):
    review = pr['reviewDecision'] or ''
    if not (type(pr['number']) is int and isinstance(review, str) and len(review) <= 64 and
            all(isinstance(pr[key], str) and 0 < len(pr[key]) <= 2048
                for key in ('id', 'url', 'title', 'headRefOid', 'state'))):
        raise ValueError('Invalid pull request')
    state = 'Draft' if pr['state'] == 'OPEN' and pr['isDraft'] else pr['state'].capitalize()
    label = [f"PR #{pr['number']}", state, review.replace('_', ' ').capitalize(), pr['title'][:160]]
    return {
        'pr': ' · '.join(filter(None, label)),
        'pull': {
            'id': pr['id'], 'number': pr['number'], 'url': pr['url'], 'title': pr['title'],
            'head': pr['headRefOid'], 'state': pr['state'], 'review': review, 'reviews': '',
            'checks': [], 'threads': [], 'complete': False,
        },
    }


def _details(pull, pr):
    complete = True

    def page(connection):
        nonlocal complete
        if not connection:
            complete = False
            return []
        nodes = connection['nodes']
        if not isinstance(nodes, list):
            raise ValueError('Invalid connection')
        if len(nodes) != connection['totalCount'] or len(nodes) > 100:
            complete = False
            return nodes[:100]
        return nodes

    def clip(text, limit):
        nonlocal complete
        if not isinstance(text, str):
            raise ValueError('Invalid pull request text')
        if len(text) <= limit:
            return text
        complete = False
        return text[:limit] + '…'

    rollup = pr['statusCheckRollup']
    if rollup is not None:
        for check in page(rollup['contexts']):
            if 'context' in check:
                name, status = check['context'], check['state']
            else:
                name, status = check['name'], check['status']
                if status == 'COMPLETED':
                    status = check['conclusion']
            pull['checks'].append({'name': clip(name, 256), 'status': CHECK_STATES[status]})

    # latestReviews excludes pending reviews. Ordering can change between polls.
    reviews = sorted(r['id'] for r in page(pr['latestReviews']) if r['submittedAt'])
    if reviews:
        pull['reviews'] = hashlib.sha256('\n'.join(reviews).encode()).hexdigest()

    for thread in page(pr['reviewThreads']):
        if thread['isResolved']:
            continue
        first = thread['first']['nodes'][0]
        if first['state'] != 'SUBMITTED':
            continue
        last = thread['last']['nodes'][0]
        if last['state'] != 'SUBMITTED':
            last = first
        line = thread['line']
        updated = last['id'] + ':' + last['updatedAt']
        if (line is not None and type(line) is not int) or not isinstance(thread['id'], str) or len(thread['id']) > 256 or len(updated) > 512:
            raise ValueError('Invalid review thread')
        pull['threads'].append({
            'id': thread['id'], 'path': clip(thread['path'], 1024), 'line': line,
            'body': clip(first['body'], 2000), 'updated': updated,
        })
    return complete


def pull_request(root):
    gh = shutil.which('gh', path=os.environ.get('PATH', '') + ':/opt/homebrew/bin:/usr/local/bin')
    if not gh:
        return {'pr': 'PR unavailable · install GitHub CLI (gh)'}
    env = {**os.environ, 'GH_PROMPT_DISABLED': '1', 'GH_NO_UPDATE_NOTIFIER': '1'}
    deadline = time.monotonic() + 4  # Sidebar.local_helper allows five seconds in total.

    def run(*args):
        return subprocess.run([gh, *args], cwd=root, env=env, capture_output=True,
                              timeout=deadline - time.monotonic())

    result = {'pr': 'PR lookup failed · retry later'}
    try:
        # Let gh resolve forks, tracking branches and refs/pull/* before asking for threads.
        lookup = run('pr', 'view', '--json', 'id,number,url,title,headRefOid,state,isDraft,reviewDecision')
        if lookup.returncode:
            if b'no pull requests found for branch' in lookup.stderr:
                return {'pr': 'No PR for this branch'}
            return {'pr': 'PR unavailable · check GitHub remote and gh auth status'}
        result = _summary(json.loads(lookup.stdout))
        pull = result['pull']
        reply = run('api', 'graphql', '--hostname', urlsplit(pull['url']).hostname,
                    '-f', 'id=' + pull['id'], '-f', 'query=' + PULL_QUERY)
        payload = json.loads(reply.stdout)
        pr = payload['data']['node']
        if pr['id'] == pull['id']:
            # The head might have moved since lookup. Use one response for all watched fields.
            result = _summary(pr)
            complete = _details(result['pull'], pr)
            result['pull']['complete'] = complete and not reply.returncode and not payload.get('errors')
    except (OSError, subprocess.TimeoutExpired, ValueError, TypeError, KeyError, IndexError):
        # A failed detail query still leaves the branch summary and local worktrees usable.
        pass
    return result


def snapshot(root):
    root = os.path.realpath(root)
    listing = subprocess.check_output(['/usr/bin/git', '-C', root, 'worktree', 'list', '--porcelain', '-z'])
    rows = worktrees(root, listing.decode(errors='replace'))
    if not rows or not rows[0]['current']:
        raise ValueError('Worktree changed')
    pr = pull_request(root) if rows[0]['branch'] else {'pr': 'Detached HEAD · no branch PR'}
    return {'trees': rows[:5], 'total': len(rows), **pr}


if __name__ == '__main__':
    print(json.dumps(snapshot(sys.argv[1])))
