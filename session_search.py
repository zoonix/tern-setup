"""Search saved OMP messages on demand, without keeping a transcript index."""
import heapq
import json
from pathlib import Path
import re
import subprocess
import sys

import sessions


LIMIT = 100
MAX_OUTPUT = 16 * 1024 * 1024  # Tern's captured stdout limit.


def entries(stream, linked=False):
    for line in stream:
        # Only the selected journal needs links through tool and metadata entries.
        if not linked and b'"user"' not in line and b'"assistant"' not in line and b'\\u00' not in line:
            continue
        try:
            entry = json.loads(line)
        except (ValueError, RecursionError):
            continue
        if not isinstance(entry, dict):
            continue
        message = entry.get('message') if entry.get('type') == 'message' else None
        if not isinstance(message, dict) or message.get('role') not in ('user', 'assistant'):
            if linked:
                yield entry, {}, ''
            continue
        text = message.get('content')
        if isinstance(text, list):
            text = ' '.join(part['text'] for part in text if isinstance(part, dict)
                            and part.get('type') == 'text' and isinstance(part.get('text'), str))
        yield entry, message, text if isinstance(text, str) else ''


def match(stream, query):
    needle = re.compile(re.escape(query), re.IGNORECASE)
    for _, message, text in entries(stream):
        hit = needle.search(text)
        if hit:
            author = 'You: ' if message['role'] == 'user' else 'Assistant: '
            width = 120 - len(author) - 4
            start = max(0, hit.start() - min(40, max(0, width - len(query))))
            end = start + width
            excerpt = text[start:hit.start()] + '【' + text[hit.start():min(hit.end(), end)] + '】' + text[hit.end():end]
            return author + ('…' if start else '') + ' '.join(excerpt.split()) + ('…' if end < len(text) else '')
    return None


def exchange(stream, query):
    needle = re.compile(re.escape(query), re.IGNORECASE)
    prompts = {}
    prompt = selected = result = None
    for entry, message, text in entries(stream, linked=True):
        ident, parent = entry.get('id'), entry.get('parentId')
        if 'parentId' in entry or ident:
            prompt = prompts.get(parent) if isinstance(parent, str) else None
        role = message.get('role')
        if role == 'user':
            prompt = (text,)  # Identity distinguishes repeated prompts on separate branches.
        if isinstance(ident, str):
            prompts[ident] = prompt
        if not text:
            continue
        if result is None and needle.search(text):
            result = {'role': role}
            if prompt and prompt[0]:
                result['prompt'] = prompt[0]
            if role == 'assistant':
                result['reply'] = text
                return result
            selected = prompt
        elif result and role == 'assistant' and prompt is selected:
            content = message.get('content')
            if message.get('stopReason') in ('toolUse', 'error', 'aborted') or (
                    isinstance(content, list) and any(isinstance(p, dict) and p.get('type') == 'toolCall' for p in content)):
                continue
            result['reply'] = text
            if message.get('stopReason') == 'stop':
                break
    return result


def main(cwd, query, key=None, mode=None):
    if not query.strip():
        return {'error': 'Enter text to search for.'}
    root = sessions.project_root(Path(cwd).resolve(strict=True))
    if key is not None:
        if mode != 'exchange':
            return {'error': 'Unknown search action.'}
        rows = sessions.conversations(root, sessions.stores(), lambda stream: '')
        row = next((r for r in rows if r['key'] == key), None)
        if row:
            # Verify the key on the same open file that supplied the messages.
            found = None

            def resolve(stream):
                nonlocal found
                found = exchange(stream, query)
                return ''

            current = sessions.conversation(Path(row['path']), root, {root: root}, resolve)
            if current and current['key'] == key and found:
                return dict(root=str(root), cwd=current['cwd'], **found)
        return {'error': 'Match changed or disappeared. Search saved conversations again.'}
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
        output = json.dumps(main(sys.argv[1], sys.stdin.read(), *sys.argv[2:]))
        if len(output) > MAX_OUTPUT:
            output = json.dumps({'error': 'Exchange too large to display. Open the saved conversation instead.'})
        sys.stdout.write(output)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
        json.dump({'error': 'Could not search saved OMP conversations.'}, sys.stdout)
