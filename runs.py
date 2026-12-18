"""Validate a saved run for Tern's shell-command Launch API. Never execute it here."""
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys

from servers import project_root


def prepare(root, config, launch):
    for field in ('name', 'command', 'cwd', 'args', 'env'):
        text = config.get(field)
        if not isinstance(text, str) or re.search(r'[\x00-\x1f\x7f]', text):
            return {'error': 'Use single-line values without control characters.'}
    if not config['name'].strip():
        return {'error': 'Enter a configuration name.'}
    command = config['command']
    # env would treat these as its own options or more assignments.
    if not command.strip() or command.startswith('-') or '=' in command:
        return {'error': 'Enter an executable, not an option or assignment.'}
    try:
        args = shlex.split(config['args'])
        env = shlex.split(config['env'])
    except ValueError:
        return {'error': 'Check quotes and escapes in arguments and environment.'}
    names = set()
    for item in env:
        name, separator, _ = item.partition('=')
        if not separator or not re.fullmatch('[A-Za-z_][A-Za-z0-9_]*', name) or name in names:
            return {'error': 'Use distinct NAME=value pairs separated by spaces.'}
        names.add(name)

    relative = Path(config['cwd'])
    if relative.is_absolute() or '..' in relative.parts:
        return {'error': 'Use a project-relative directory without ..'}
    try:
        cwd = (root / relative).resolve(strict=True)
        if not cwd.is_relative_to(root) or not cwd.is_dir():
            return {'error': 'Choose a directory inside the project.'}
    except (OSError, RuntimeError):
        return {'error': 'Could not open the working directory.'}

    if not launch:
        return {}

    def quote(word):
        # zsh expands leading '='; fish treats backslashes specially even in single quotes.
        return "'" + re.sub(r"['\\]", lambda m: "'\\" + m[0] + "'", word) + "'"

    return {'cwd': str(cwd), 'command': '/usr/bin/env ' + ' '.join(map(quote, (*env, command, *args)))}


def main(cwd, expected, action):
    root = project_root(Path(cwd).resolve(strict=True))
    if str(root) != expected:
        return {'error': 'Project changed. Refresh Servers and try again.'}
    # Deletion must still work if the configured directory has disappeared.
    result = {} if action == 'delete' else prepare(root, json.load(sys.stdin), action == 'run')
    return {'root': str(root), **result}


if __name__ == '__main__':
    try:
        json.dump(main(*sys.argv[1:]), sys.stdout)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
        json.dump({'error': 'Could not verify the local project.'}, sys.stdout)
