"""Return only display-safe quota data from the local OMP credential pool."""
from collections import Counter
from datetime import datetime
import json
import math
from pathlib import Path
import re
import shutil
import subprocess
import sys


# Even --redact retains parts of identities. Never forward free-form labels or metadata.
PROVIDERS = {
    'openai-codex': 'Codex', 'anthropic': 'Anthropic', 'github-copilot': 'Copilot',
    'google-ai-ultra': 'Google AI Ultra', 'kimi-code': 'Kimi', 'kimi-code-global': 'Kimi Global',
    'alibaba-token-plan': 'Alibaba', 'factory-droid': 'Droid', 'charm-hyper': 'Charm Hyper',
    'cline-pass': 'Cline Pass', 'commandcode': 'Command Code', 'cursor': 'Cursor', 'devin': 'Devin',
    'kiro': 'Kiro', 'litellm': 'LiteLLM', 'minimax-code': 'MiniMax', 'muse-code': 'Muse',
    'ollama': 'Ollama', 'ollama-cloud': 'Ollama Cloud', 'opencode-go': 'OpenCode Go',
    'stencil': 'OMP Pass', 'synthetic': 'Synthetic', 'umans': 'Umans', 'venice': 'Venice',
    'xai-oauth': 'xAI', 'zai': 'Z.ai',
}


def number(value):
    if type(value) in (int, float) and math.isfinite(value):
        return value


def quota(limit):
    amount = limit['amount']
    unit = amount.get('unit')
    total = number(amount.get('limit'))
    if unit == 'percent' and total is None:
        total = 100
    remaining = number(amount.get('remaining'))
    used = number(amount.get('used'))
    if remaining is None and used is not None and total is not None:
        remaining = max(0, total - used)
    fraction = number(amount.get('remainingFraction'))
    used_fraction = number(amount.get('usedFraction'))
    if limit.get('status') == 'exhausted':
        fraction = 0
        if total is not None or remaining is not None:
            remaining = 0
    elif fraction is None and used_fraction is not None:
        fraction = 1 - used_fraction
    elif fraction is None and remaining is not None and total and total > 0:
        fraction = remaining / total

    parts = []
    if fraction is not None:
        fraction = min(1, max(0, fraction))
        percent = '<1' if 0 < fraction < .01 else int(100 * fraction + .5)
        parts.append(f'{percent}% left')
    if unit != 'percent' or fraction is None:
        suffix = ' ' + unit if unit in ('requests', 'tokens', 'credits', 'minutes', 'bytes', 'usd') else ''
        if remaining is not None:
            maximum = f'/{total:g}' if total is not None else ''
            parts.append(f'{remaining:g}{maximum}{suffix}' + (' left' if fraction is None else ''))
        elif total is not None:
            parts.append(f'limit {total:g}{suffix}')
        elif used is not None:
            parts.append(f'{used:g}{suffix} used')
    if not parts:
        parts.append('Usage unavailable')
    window = limit.get('window', {})
    reset = number(window.get('resetsAt'))
    if reset and 0 < reset < 253402300800000:
        verb = window.get('resetLabel')
        verb = verb if verb in ('tick', 'regen') else 'resets'
        parts.append(f'{verb} {datetime.fromtimestamp(reset / 1000):%b %d %H:%M}')
    return fraction, ' · '.join(parts)


def window_name(limit):
    window = limit.get('window', {})
    name = window.get('id')
    duration = number(window.get('durationMs'))
    if duration and duration > 0:
        for size, suffix in ((86400000, 'd'), (3600000, 'h'), (60000, 'm'), (1000, 's')):
            if duration % size == 0:
                return f'{duration // size:g}{suffix}'
    if isinstance(name, str) and re.fullmatch('[0-9]{1,3}[smhdw]', name):
        return name
    if name in ('monthly', 'weekly', 'daily', 'session', 'primary', 'secondary', 'extra', 'spend-cap'):
        return name
    return ''


def rows(snapshot):
    reports = snapshot['reports']
    if not isinstance(reports, list):
        raise ValueError('Expected quota reports')
    if snapshot.get('accountsWithoutUsage'):
        reports = reports + [dict(provider=account['provider'], limits=[])
                             for account in snapshot['accountsWithoutUsage']]
    providers = [PROVIDERS.get(report['provider'], 'Provider') for report in reports]
    counts, seen = Counter(providers), Counter()
    result = []
    for provider, report in zip(providers, reports):
        seen[provider] += 1
        if counts[provider] > 1:
            provider += f' {seen[provider]}'
        if not report['limits']:
            result.append(dict(label=provider, text='Usage unavailable'))
        for limit in report['limits']:
            tier = limit.get('scope', {}).get('tier')
            tier = tier.title() if tier in ('opus', 'sonnet', 'fable', 'spark', 'credits') else ''
            label = ' · '.join(filter(None, (provider, window_name(limit), tier)))
            fraction, text = quota(limit)
            row = dict(label=label, text=text)
            if fraction is not None:
                row['fraction'] = fraction
            result.append(row)
    result.sort(key=lambda row: row.get('fraction', 2))
    return result


if __name__ == '__main__':
    omp = shutil.which('omp') or str(Path.home() / 'Library/Application Support/Tern/omp/bin/omp')
    try:
        cli = subprocess.run([omp, 'usage', '--json', '--no-extensions'], check=True,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=4)
        json.dump({'rows': rows(json.loads(cli.stdout))}, sys.stdout)
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, AttributeError, OverflowError):
        sys.exit(1)
