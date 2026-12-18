"""Display-safe prompt-cache figures for the last saved request of a local OMP pane."""
from datetime import datetime
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import time

from servers import tern_cli
from sessions import live_panes


TAIL = 1024 * 1024


def latest(stream):
    size = stream.seek(0, 2)
    stream.seek(max(0, size - TAIL))
    data = stream.read(TAIL)
    end = data.rfind(b'\n')  # Ignore a partial append and a possibly truncated first line.
    while end > 0:
        start = data.rfind(b'\n', 0, end) + 1
        if not start and size > TAIL:
            break
        if data.find(b'"assistant"', start, end) >= 0:
            try:
                entry = json.loads(data[start:end])
            except (ValueError, RecursionError):
                return None
            if isinstance(entry, dict) and entry.get('type') == 'message':
                message = entry.get('message')
                if isinstance(message, dict) and message.get('role') == 'assistant':
                    return message
        end = start - 1


def positive(value):
    return type(value) in (int, float) and value > 0 and math.isfinite(value)


def savings(usage):
    # Compare with ordinary input on this very request, including any write premium.
    cost = usage.get('cost')
    if not isinstance(cost, dict) or not usage['input'] or not positive(cost.get('input')):
        return 'Input rate unavailable'
    rate = cost['input'] / usage['input']
    saved = 0
    for key in ('cacheRead', 'cacheWrite'):
        if usage[key]:
            if not positive(cost.get(key)):
                return 'Cache rate unavailable'
            saved += rate * usage[key] - cost[key]
    if not math.isfinite(saved):
        return 'Cost unavailable'
    if not saved:
        return 'No difference'
    amount = '<$0.0001' if abs(saved) < .0001 else f'${abs(saved):,.4f}'
    return amount + (' saved' if saved > 0 else ' extra') + ' vs. uncached input'


def retention(message, usage):
    # Mixed Anthropic writes: warn about the first segment that could lapse.
    ttl = usage.get('cttl')
    if isinstance(ttl, dict):
        if positive(ttl.get('ephemeral5m')):
            return 300, '5m write'
        if positive(ttl.get('ephemeral1h')):
            return 3600, '1h write'
    provider = message.get('provider')
    if provider == 'anthropic':
        return 300, 'assuming 5m, not 1h'
    if provider == 'openai':
        # GPT-5.5 typically retains for 30m; 5.6+ defaults to a 30m minimum.
        model = message.get('model')
        match = isinstance(model, str) and re.match(r'gpt-(\d+)\.(\d+)(?:-|$)', model)
        if match and tuple(map(int, match.groups())) >= (5, 5):
            return 1800, 'assuming 30m'
    if provider == 'openai-codex':
        return None, 'No fixed expiry on direct Codex'
    return None, 'Retention not reported'


def summary(message, now):
    usage = message.get('usage') if message else None
    if not isinstance(usage, dict) or usage.get('tokensMissing'):
        return {}
    new, read, write = (usage.get(key) for key in ('input', 'cacheRead', 'cacheWrite'))
    if not all(type(value) is int and 0 <= value < 2**53 for value in (new, read, write)):
        return {}
    total = new + read + write
    if not total:
        return {}
    fraction = read / total
    percent = '<1' if 0 < fraction < .01 else '>99' if .99 < fraction < 1 else str(round(100 * fraction))
    rows = [dict(label='Reused', text=f'{read:,} of {total:,} input tokens ({percent}%)'),
            dict(label='Other input', text=f'{new:,} new · {write:,} written to cache')]
    result = dict(fraction=fraction, text=percent + '% cached', rows=rows)
    if not read and not write:
        return result
    rows.append(dict(label='OMP estimate', text=savings(usage)))
    seconds, basis = retention(message, usage)
    stamp = message.get('timestamp')
    if not seconds:
        expiry = basis
    elif not positive(stamp) or stamp / 1000 > now:
        expiry = 'Request time unavailable'
    else:
        deadline = stamp / 1000 + seconds
        expiry = f'{datetime.fromtimestamp(deadline):%b %d %H:%M} local · {basis} · may be extended'
        if deadline <= now + 60:
            result['warning'] = 'May have expired' if deadline <= now else 'May expire soon'
            expiry = result['warning'] + ' · ' + expiry
    rows.append(dict(label='Est. expiry', text=expiry))
    return result


def main(pane):
    live = live_panes(tern_cli('inspect', timeout=1.5))
    path = next((Path(name) for name, owner in live.items() if owner == pane), None)
    if not path or path.suffix != '.jsonl' or not path.is_file():
        return {}
    with path.open('rb') as stream:
        return summary(latest(stream), time.time())


if __name__ == '__main__':
    try:
        json.dump(main(int(sys.argv[1])), sys.stdout)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError, OverflowError, subprocess.SubprocessError):
        sys.exit(1)
