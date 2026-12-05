import collections
import datetime
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys


def prompt(entry):
    message = entry.get("message", {})
    if entry.get("type") != "message" or message.get("role") != "user":
        return None
    content = message.get("content")
    if isinstance(content, list):
        content = "\n".join(block["text"] for block in content if block.get("type") == "text")
    if not isinstance(content, str):
        return None
    digest = hashlib.sha256(content.rstrip(" \t\r\n\v\f").encode()).hexdigest()
    try:
        sent = message.get("timestamp")
        if isinstance(sent, (int, float)):
            time = datetime.datetime.fromtimestamp(sent / 1000, datetime.timezone.utc)
        else:
            time = datetime.datetime.fromisoformat(entry["timestamp"].replace("Z", "+00:00"))
            if time.tzinfo is None:
                return digest, None
        return digest, time.astimezone(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    except (KeyError, ValueError, OverflowError, OSError):
        return digest, None


def find_times(lines, wanted):
    by_id = {}
    matches = collections.defaultdict(list)
    leaf = None
    for line in lines:
        try:
            entry = json.loads(line)
        except (ValueError, UnicodeError):
            continue  # OMP can be appending the final line as we read it.
        ident = entry.get("id")
        if entry.get("type") == "session" or not ident:
            continue
        item = prompt(entry)
        by_id[ident] = (entry.get("parentId"), item)
        leaf = ident
        if item:
            matches[item[0]].append(item[1])

    branch = []
    while leaf in by_id and len(branch) < len(wanted):
        leaf, item = by_id.pop(leaf)
        if item:
            branch.append(item)
    if [digest for digest, _ in branch] == wanted:
        return [time for _, time in branch]
    # An unsaved prompt or another branch can break alignment. Never guess among duplicates.
    return [matches[digest][0] if len(matches[digest]) == 1 else None for digest in wanted]


def main():
    wanted = json.load(sys.stdin)
    tern = shutil.which("tern") or "/Applications/Tern.app/Contents/MacOS/tern"
    try:
        snapshot = json.loads(subprocess.check_output([tern, "inspect", "--json"], timeout=1.5))
        pane = next(p for p in snapshot["panes"] if p["pane"] == int(sys.argv[1]))
        path = Path(pane.get("omp_session_file") or "")
        if path.is_absolute() and path.suffix == ".jsonl" and path.is_file():
            with path.open("rb") as lines:
                return find_times(lines, wanted)
    except (OSError, ValueError, StopIteration, subprocess.SubprocessError):
        pass
    return []


if __name__ == "__main__":
    json.dump(main(), sys.stdout)
