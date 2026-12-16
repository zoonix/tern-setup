"""Fingerprint dirty paths without writing the index or retaining file contents."""
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys


def snapshot(cwd, paths=None):
    def git(*args):
        return subprocess.check_output(['/usr/bin/git', '--no-optional-locks', '-C', cwd, *args])

    root = Path(git('rev-parse', '--show-toplevel')[:-1].decode())
    # Disabling rename detection gives each side a stable path even as similarity changes.
    records = git('status', '--porcelain=v2', '-z', '--no-renames', '--untracked-files=all')
    files = {}
    for record in records.split(b'\0'):
        if not record:
            continue
        # Ordinary and unmerged entries include modes and the index object IDs.
        fields = record.split(b' ', {b'1': 8, b'u': 10, b'?': 1}[record[:1]])
        name = fields[-1].decode()
        if paths is not None and name not in paths:
            continue
        digest = hashlib.sha256(record)
        if record.startswith(b'?') or fields[1][1:] not in (b'.', b'D'):
            path = root / name
            try:
                mode = path.lstat().st_mode
            except FileNotFoundError:
                # A delete conflict may have no worktree file.
                mode = 0
            digest.update(str(stat.S_IFMT(mode) | (mode & 0o111)).encode())
            if stat.S_ISLNK(mode):
                digest.update(os.fsencode(os.readlink(path)))
            elif stat.S_ISDIR(mode) and record[:1] != b'?' and fields[2].startswith(b'S') and (path / '.git').exists():
                # Porcelain flags a changed gitlink but omits the checked-out commit.
                try:
                    digest.update(git('-C', str(path), 'rev-parse', '--verify', 'HEAD'))
                except subprocess.CalledProcessError:
                    digest.update(b'unborn')  # A submodule on a branch with no commits has no HEAD.
            elif stat.S_ISREG(mode):
                with open(path, 'rb', opener=lambda p, flags: os.open(p, flags | os.O_NOFOLLOW | os.O_NONBLOCK)) as stream:
                    for chunk in iter(lambda: stream.read(131072), b''):
                        digest.update(chunk)
        files[name] = digest.hexdigest()
    return {'root': str(root), 'files': files}


if __name__ == '__main__':
    # Empty stdin captures all dirty paths. Git filenames cannot contain NUL.
    names = sys.stdin.buffer.read()
    print(json.dumps(snapshot(sys.argv[1], set(names.decode().split('\0')) if names else None)))
