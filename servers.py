import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys


FIRST = ("dev", "start", "serve", "preview", "watch")
AGENTS = {"omp", "oh-my-pi", "claude", "codex", "hermes"}


def output(*argv, empty_ok=False):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=3)
    if result.returncode and not (empty_ok and result.returncode == 1):
        raise RuntimeError(f"{Path(argv[0]).name} exited with status {result.returncode}.")
    return result.stdout


def fields(text):
    pid = 0
    for line in text.splitlines():
        tag, value = line[:1], line[1:]
        if tag == "p" and value.isdecimal():
            pid = int(value)
        elif pid:
            yield pid, tag, value


def scripts(root):
    manager = next((tool for file, tool in (
        ("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"),
        ("bun.lock", "bun"), ("bun.lockb", "bun"),
    ) if (root / file).is_file()), "npm")
    rows = []
    for file, tool in (("package.json", manager), ("composer.json", "composer")):
        path = root / file
        if not path.is_file():
            continue
        try:
            names = json.loads(path.read_text()).get("scripts", {})
        except (ValueError, AttributeError) as error:
            raise RuntimeError(f"Could not read scripts in {file}.") from error
        if not isinstance(names, dict):
            continue
        for name in names:
            if not name or name.startswith("-") or not name.isprintable():
                continue
            if tool == "composer" and name.startswith(("pre-", "post-")):
                continue
            if tool != "composer" and name.startswith(("pre", "post")) and re.sub(r"^(pre|post)", "", name) in names:
                continue
            label = f"composer {name}" if tool == "composer" else name
            rows.append((FIRST.index(name) if name in FIRST else len(FIRST),
                         {"name": label, "command": shlex.join([tool, "run", name])}))
    return [row for _, row in sorted(rows, key=lambda pair: pair[0])]


def listeners(root, pid=None):
    argv = ["/usr/sbin/lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"]
    if pid is not None:
        argv += ["-a", "-p", str(pid)]
    commands, pairs = {}, set()
    for process, tag, value in fields(output(*argv, empty_ok=True)):
        if tag == "c":
            commands[process] = value
        elif tag == "n" and commands.get(process, "").lower() not in AGENTS:
            port = value.rsplit(":", 1)[-1]
            if port.isdecimal() and 0 < int(port) <= 65535:
                pairs.add((int(port), process))
    if not pairs:
        return []
    pids = ",".join(str(p) for p in sorted({p for _, p in pairs}))
    cwds = {p: Path(value).resolve() for p, tag, value in fields(output(
        "/usr/sbin/lsof", "-a", "-d", "cwd", "-p", pids, "-Fpn", empty_ok=True)) if tag == "n"}
    births = {int(p): start for p, start in (line.split(maxsplit=1) for line in
              output("/bin/ps", "-o", "pid=,lstart=", "-p", pids, empty_ok=True).splitlines())}
    return [{"pid": p, "port": port, "command": commands.get(p, ""), "birth": births[p]}
            for port, p in sorted(pairs) if p in births and p in cwds and
            (root == cwds[p] or root in cwds[p].parents)]


def tern_cli(*args):
    tern = shutil.which("tern") or "/Applications/Tern.app/Contents/MacOS/tern"
    return json.loads(output(tern, *args, "--json"))


def project_root(cwd):
    git = subprocess.run(["/usr/bin/git", "-C", cwd, "rev-parse", "--show-toplevel"],
                         capture_output=True, text=True, timeout=3, env={**os.environ, "LC_ALL": "C"})
    if not git.returncode:
        return Path(git.stdout.removesuffix("\n")).resolve(strict=True)
    if git.stderr.startswith("fatal: not a git repository") and not any(
            os.path.lexists(folder / ".git") for folder in (cwd, *cwd.parents)):
        return cwd
    raise RuntimeError(git.stderr.strip() or "Could not resolve Git root.")


def local_root(pane_id):
    panes = tern_cli("inspect")["panes"]
    pane = next((p for p in panes if p["pane"] == pane_id), None)
    if not pane or not pane.get("cwd"):
        raise RuntimeError("Focus a local terminal in a project.")
    if any(hop.get("method") != "local" for hop in pane.get("identity", {}).get("hops", [])):
        raise RuntimeError("Dev servers are listed for local panes only.")
    cwd = Path(pane["cwd"]).resolve(strict=True)
    return project_root(cwd)


def stop(root, expected):
    if not any(all(row[key] == expected[key] for key in ("pid", "port", "birth"))
               for row in listeners(root, expected["pid"])):
        raise RuntimeError("That server is no longer listening. Refresh and try again.")
    os.kill(expected["pid"], signal.SIGTERM)


def attach_panes(rows, owners, parents):
    for row in rows:
        pid = row["pid"]
        while pid > 1 and pid not in owners:
            parent = parents.get(pid, 0)
            if parent == pid:
                break
            pid = parent
        if pid in owners:
            row["pane"] = owners[pid]
    return rows


def managed_listeners(rows, panes):
    if not rows or not panes:
        return rows
    owners = {}
    for pane in panes:
        try:
            child = tern_cli("process", str(pane)).get("child") or {}
            if child.get("pid"):
                owners[child["pid"]] = pane
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError):
            continue  # A managed pane can close during the scan.
    if not owners:
        return rows
    parents = dict(tuple(map(int, line.split())) for line in
                   output("/bin/ps", "-eo", "pid=,ppid=").splitlines())
    return attach_panes(rows, owners, parents)


def main(pane_id, action):
    root = local_root(pane_id)
    if action == "root":
        return {"root": str(root)}
    if action == "stop":
        expected = json.load(sys.stdin)
        if str(root) != expected["root"]:
            raise RuntimeError("The project changed. Refresh before stopping a server.")
        stop(root, expected)
        return {}
    owned = json.load(sys.stdin)
    return {"root": str(root), "scripts": scripts(root),
            "listeners": managed_listeners(listeners(root), owned.get(str(root), []))}


if __name__ == "__main__":
    try:
        if sys.argv[1] == "--count":
            json.dump({"count": len(listeners(Path(sys.argv[2])))}, sys.stdout)
        else:
            json.dump(main(int(sys.argv[1]), sys.argv[2]), sys.stdout)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        json.dump({"error": str(error)}, sys.stdout)
