import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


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


def parse(lines, by_id):
    for line in lines:
        try:
            entry = json.loads(line)
        except (ValueError, UnicodeError):
            if isinstance(line, bytes) and not line.endswith(b"\n"):
                return len(line)  # Re-read an unfinished append next time.
            continue
        ident = entry.get("id")
        if entry.get("type") != "session" and ident:
            by_id[ident] = (entry.get("parentId"), prompt(entry))
    return 0


def boundary(lines, size):
    # OMP appends. Check both ends of the old journal before trusting a growing file.
    lines.seek(0)
    digest = hashlib.sha256(lines.read(min(size, 4096)))
    if size > 4096:
        lines.seek(max(4096, size - 4096))
        digest.update(lines.read(size - lines.tell()))
    return digest.hexdigest()


def journal(lines, cache):
    stat = os.fstat(lines.fileno())
    identity = [stat.st_dev, stat.st_ino]
    version = [stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns]
    by_id = {}
    start = 0
    try:
        with cache.open() as saved:
            data = json.load(saved)
        if data["identity"] == identity:
            if data["version"] == version:
                return data["entries"]
            size = data["version"][0]
            if size < stat.st_size and boundary(lines, size) == data["boundary"]:
                by_id, start = data["entries"], data["offset"]
    except (OSError, ValueError, KeyError, TypeError, IndexError):
        pass  # A missing or unreadable cache must not hide saved timestamps.

    lines.seek(start)
    partial = parse(lines, by_id)
    if lines.tell() != stat.st_size:
        return by_id  # Another write raced this read.
    # Keep one private index, containing only journal links, prompt hashes and UTC times.
    try:
        cache.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        tmp = tempfile.NamedTemporaryFile("w", dir=cache.parent, delete=False)
        try:
            with tmp:
                json.dump(dict(identity=identity, version=version, boundary=boundary(lines, stat.st_size),
                               offset=stat.st_size - partial, entries=by_id), tmp, separators=(",", ":"))
            os.replace(tmp.name, cache)
        finally:
            Path(tmp.name).unlink(missing_ok=True)
    except OSError:
        pass
    return by_id


def find_times(lines, wanted, cache=None):
    if not wanted:
        return []
    if cache is None:
        by_id = {}
        parse(lines, by_id)
    else:
        by_id = journal(lines, cache)
    matches = {digest: [] for digest in wanted}
    for ident, (_, item) in by_id.items():
        if item and item[0] in matches:
            matches[item[0]].append(ident)

    # Sibling branches often share a long chain of non-prompt entries.
    nearest = {}

    def prompt_ancestor(ident):
        skipped = []
        while ident in by_id:
            if ident in nearest:
                ident = nearest[ident]
                break
            parent, item = by_id[ident]
            if item:
                break
            nearest[ident] = None  # Break cycles before walking further.
            skipped.append(ident)
            ident = parent
        for link in skipped:
            nearest[link] = ident
        return ident

    # /resume can select any earlier branch, not necessarily the last journal entry.
    times = None
    for leaf in matches[wanted[0]]:
        branch = []
        seen = set()
        while leaf in by_id and leaf not in seen:
            seen.add(leaf)
            parent, item = by_id[leaf]
            if item[0] != wanted[len(branch)]:
                break
            branch.append(item[1])
            if len(branch) == len(wanted):
                break
            leaf = prompt_ancestor(parent)
        if len(branch) == len(wanted):
            if times is not None:
                return [None] * len(wanted)  # Two branches have identical visible prompts.
            times = branch
    if times is not None:
        return times
    # A prompt may not have been saved yet. Only unambiguous individual matches survive.
    result = []
    for digest in wanted:
        ids = matches[digest]
        result.append(by_id[ids[0]][1][1] if len(ids) == 1 and wanted.count(digest) == 1 else None)
    return result


def session_key(lines):
    header = json.loads(lines.readline(16384))
    if header.get("type") == "title":
        header = json.loads(lines.readline(16384))
    sid = header["id"]
    folder = Path(header["cwd"])
    if header.get("type") != "session" or not isinstance(sid, str) or not sid or not folder.is_absolute():
        raise ValueError("Invalid session header")
    cwd = folder.resolve(strict=True)
    if not cwd.is_dir():
        raise ValueError("Invalid session folder")
    # Match sessions.conversation without launching Git on each refresh.
    root = next((p for p in (cwd, *cwd.parents) if (p / ".git").exists()), cwd)
    stat = os.fstat(lines.fileno())
    identity = [str(root), lines.name, sid, str(cwd), stat.st_dev, stat.st_ino]
    return hashlib.sha256(json.dumps(identity).encode()).hexdigest()


def local_time(stamp, today):
    if stamp is None:
        return None
    utc = datetime.datetime.strptime(stamp, "%Y-%m-%d %H:%M UTC")
    local = utc.replace(tzinfo=datetime.timezone.utc).astimezone()
    day = local.date()
    age = (today - day).days
    label = "Today" if age == 0 else "Yesterday" if age == 1 else day.isoformat()
    return dict(day=label, time=local.strftime("%H:%M"))


def checkpoint_marks(path, tokens):
    if not tokens:
        return {}
    import checkpoints

    roles = set(tokens.values())
    if not roles <= {"user", "assistant"}:
        raise ValueError("Invalid checkpoint role")
    marks = {}
    for token, role, text in checkpoints.messages(path, roles):
        # locate verified uniqueness through the saved prefix. A later copy makes the badge ambiguous.
        if tokens.get(token) == role or marks:
            digest = hashlib.sha256(text.rstrip().encode()).hexdigest()
            if tokens.get(token) == role:
                marks[role, digest] = token
            else:
                marks.pop((role, digest), None)
    return {digest_token: digest for (_, digest), digest_token in marks.items()}


def main():
    try:
        request = json.load(sys.stdin)
        wanted, tokens = request["hashes"], request["tokens"]
        if not isinstance(tokens, dict) and tokens != []:
            return {}
        if wanted == {}:  # Tern may encode an empty Luau table as an object.
            wanted = []
        if not isinstance(wanted, list) or not all(isinstance(item, str) for item in wanted):
            return {}
        tern = shutil.which("tern") or "/Applications/Tern.app/Contents/MacOS/tern"
        snapshot = json.loads(subprocess.check_output([tern, "inspect", "--json"], timeout=1.5))
        pane = next(p for p in snapshot["panes"] if p["pane"] == int(sys.argv[1]))
        path = Path(pane.get("omp_session_file") or "")
        if path.is_absolute() and path.suffix == ".jsonl" and path.is_file():
            path = path.resolve(strict=True)
            with path.open("rb") as lines:
                session = session_key(lines)
                times = find_times(lines, wanted, Path(sys.argv[2]) / "prompt-times.json")
            today = datetime.date.today()
            return dict(times=[local_time(stamp, today) for stamp in times], session=session,
                        marks=checkpoint_marks(path, tokens.get(session, {}) if tokens else {}))
    except (OSError, ValueError, StopIteration, subprocess.SubprocessError, KeyError, IndexError,
            TypeError, AttributeError, RuntimeError, OverflowError):
        pass
    return {}


if __name__ == "__main__":
    json.dump(main(), sys.stdout)
