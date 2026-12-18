"""Search saved OMP messages on demand, without keeping a transcript index."""
import heapq
import json
from pathlib import Path
import re
import subprocess
import sys

import sessions


LIMIT = 100


def match(stream, query):
    needle = re.compile(re.escape(query), re.IGNORECASE)
    for line in stream:
        # Avoid decoding large tool results. Always verify the actual role below.
        if b'"user"' not in line and b'"assistant"' not in line and b'\\u00' not in line:
            continue
        text = sessions.message_text(line, ('user', 'assistant'))
        if not text:
            continue
        hit = needle.search(text)
        if hit:
            start = max(0, hit.start() - min(40, max(0, 118 - len(query))))
            end = start + 118
            excerpt = ' '.join(text[start:end].split())
            return ('…' if start else '') + excerpt + ('…' if end < len(text) else '')
    return None


def main(cwd, query):
    if not query.strip():
        return {'error': 'Enter text to search for.'}
    root = sessions.project_root(Path(cwd).resolve(strict=True))
    matches = sessions.conversations(root, sessions.stores(), lambda stream: match(stream, query))
    rows = heapq.nlargest(LIMIT + 1, matches, key=lambda row: row['updated'])
    truncated = len(rows) > LIMIT
    if truncated:
        rows.pop()
    result = sessions.listing(root, rows, {})
    result['truncated'] = truncated
    return result


if __name__ == '__main__':
    try:
        json.dump(main(sys.argv[1], sys.stdin.read()), sys.stdout)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
        json.dump({'error': 'Could not search saved OMP conversations.'}, sys.stdout)
