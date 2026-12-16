from fnmatch import fnmatchcase
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time


FIRST = ("dev", "start", "serve", "preview", "watch")
OMP = {"omp", "oh-my-pi"}
AGENTS = OMP | {"claude", "codex", "hermes"}


def output(*argv, empty_ok=False, timeout=3):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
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


def manifest(root, path, warnings):
    try:
        if path.is_symlink() or not path.is_file():
            return {}
        data = json.loads(path.read_text())
    except (OSError, ValueError, RecursionError):
        data = None
    if not isinstance(data, dict):
        warnings.append(str(path.relative_to(root)))
        return {}
    if "scripts" in data and not isinstance(data["scripts"], dict):
        warnings.append(str(path.relative_to(root)) + " (scripts)")
        del data["scripts"]
    return data


def package_manager(package, fallback):
    tool = str(package.get("packageManager", "")).partition("@")[0]
    return tool if tool in ("npm", "pnpm", "yarn", "bun") else fallback


def workspace_dirs(root, package, warnings):
    patterns = package.get("workspaces", [])
    if isinstance(patterns, dict):
        patterns = patterns.get("packages", [])
    if not isinstance(patterns, list):
        warnings.append("package.json (workspaces)")
        patterns = []
    yaml = root / "pnpm-workspace.yaml"
    try:
        if yaml.is_file() and not yaml.is_symlink():
            # Use macOS's YAML parser without loading project code or Ruby gems.
            result = subprocess.run(
                ["/usr/bin/ruby", "--disable-gems", "-ryaml", "-rjson", "-e",
                 'doc = YAML.safe_load(STDIN.read); abort unless doc.is_a?(Hash); puts JSON.generate(doc["packages"])'],
                input=yaml.read_bytes(), capture_output=True, timeout=2, check=True, env={"PATH": "/usr/bin:/bin"})
            packages = json.loads(result.stdout)
            if packages is not None and not (isinstance(packages, list) and all(isinstance(p, str) for p in packages)):
                raise ValueError
            patterns = packages or patterns
    except (OSError, ValueError, subprocess.SubprocessError):
        warnings.append(yaml.name)

    def advance(patterns, name):
        remaining = set()
        for parts in patterns:
            while parts and parts[0] == "**":
                remaining.add(parts)
                parts = parts[1:]
            if parts and fnmatchcase(name, parts[0]):
                remaining.add(parts[1:])
        return remaining

    include, exclude = set(), set()
    for pattern in patterns:
        if not isinstance(pattern, str) or not pattern:
            continue
        parts = Path(pattern.removeprefix("!")).parts
        if parts and "/" not in parts and ".." not in parts:
            (exclude if pattern.startswith("!") else include).add(parts)

    def walk(folder, positive, negative):
        if not any(positive):
            return
        for child in folder.iterdir():
            if child.name in (".git", "node_modules") or child.is_symlink() or not child.is_dir():
                continue
            allowed = advance(positive, child.name)
            if not allowed:
                continue
            denied = advance(negative, child.name)
            if ("**",) in denied:
                continue
            if (() in allowed or ("**",) in allowed) and () not in denied and (child / "package.json").is_file():
                yield child
            yield from walk(child, allowed, denied)

    return sorted(walk(root, include, exclude))


def scripts(root, warnings=None):
    if not str(root).isprintable():
        raise RuntimeError("Cannot run scripts in a path with control characters.")
    if warnings is None:
        warnings = []
    package = manifest(root, root / "package.json", warnings)
    manager = package_manager(package, next((tool for file, tool in (
        ("pnpm-lock.yaml", "pnpm"), ("pnpm-workspace.yaml", "pnpm"), ("yarn.lock", "yarn"),
        ("bun.lock", "bun"), ("bun.lockb", "bun"),
    ) if (root / file).is_file()), "npm"))
    def sources():
        yield ".", manager, package
        yield ".", "composer", manifest(root, root / "composer.json", warnings)
        for folder in workspace_dirs(root, package, warnings):
            path = str(folder.relative_to(root))
            if path.isprintable():
                child = manifest(root, folder / "package.json", warnings)
                yield path, package_manager(child, manager), child

    rows = []
    for path, tool, source in sources():
        names = source.get("scripts", {})
        for name in names:
            if not name or name.startswith("-") or not name.isprintable():
                continue
            if tool == "composer" and name.startswith(("pre-", "post-")):
                continue
            if tool != "composer" and name.startswith(("pre", "post")) and re.sub(r"^(pre|post)", "", name) in names:
                continue
            label = f"composer {name}" if tool == "composer" else name
            command = shlex.join([tool, "run", name])
            if path != ".":
                label = f"{path} · {label}"
                command = f"cd {shlex.quote('./' + path)} && {command}"
            rows.append((FIRST.index(name) if name in FIRST else len(FIRST),
                         {"path": path, "name": label, "command": command,
                          "id": hashlib.sha256(command.encode()).hexdigest()}))
    return [row for _, row in sorted(rows, key=lambda pair: pair[0])]


def _processes(*selection, timeout=3):
    # OMP sets its process title to "omp"; lsof and ps comm can show a runtime version.
    for line in output("/bin/ps", *selection, "-o", "pid=,ppid=,lstart=,args=", empty_ok=True, timeout=timeout).splitlines():
        pid, parent, details = line.split(maxsplit=2)
        # macOS lstart is 24 characters, including padding for single-digit days.
        program = details[24:].lstrip().partition(" ")[0].rsplit("/", 1)[-1].lower()
        yield int(pid), int(parent), details[:24], program


def listeners(root, pid=None):
    argv = ["/usr/sbin/lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcftn"]
    if pid is not None:
        argv += ["-a", "-p", str(pid)]
    commands, sockets = {}, set()
    family = ""
    for process, tag, value in fields(output(*argv, empty_ok=True)):
        if tag == "c":
            commands[process] = value
        elif tag == "f":
            family = ""
        elif tag == "t":
            family = value
        elif tag == "n" and commands.get(process, "").lower() not in AGENTS:
            host, _, port = value.rpartition(":")
            if not port.isdecimal() or not 0 < int(port) <= 65535:
                continue
            if host == "*":
                host = "::" if family == "IPv6" else "0.0.0.0"
            elif host.startswith("[") and host.endswith("]"):
                host = host[1:-1]
            try:
                address = ipaddress.ip_address(host)
            except ValueError:
                continue
            if "%" in host:  # Scoped IPv6 literals aren't portable browser URLs.
                continue
            sockets.add((int(port), process, f"[{address}]" if address.version == 6 else str(address)))
    if not sockets:
        return []
    pids = ",".join(str(p) for p in sorted({p for _, p, _ in sockets}))
    cwds = {p: Path(value).resolve() for p, tag, value in fields(output(
        "/usr/sbin/lsof", "-a", "-d", "cwd", "-p", pids, "-Fpn", empty_ok=True)) if tag == "n"}
    births = {p: birth for p, _, birth, program in _processes("-p", pids) if program not in AGENTS}
    return [{"pid": p, "port": port, "address": address, "command": commands.get(p, ""), "birth": births[p]}
            for port, p, address in sorted(sockets) if p in births and p in cwds and
            (root == cwds[p] or root in cwds[p].parents)]


def tern_cli(*args, timeout=3):
    tern = shutil.which("tern") or "/Applications/Tern.app/Contents/MacOS/tern"
    return json.loads(output(tern, *args, "--json", timeout=timeout))


def project_root(cwd):
    git = subprocess.run(["/usr/bin/git", "-C", cwd, "rev-parse", "--show-toplevel"],
                         capture_output=True, text=True, timeout=3, env={**os.environ, "LC_ALL": "C"})
    if not git.returncode:
        return Path(git.stdout.removesuffix("\n")).resolve(strict=True)
    if git.stderr.startswith("fatal: not a git repository") and not any(
            os.path.lexists(folder / ".git") for folder in (cwd, *cwd.parents)):
        return cwd
    raise RuntimeError(git.stderr.strip() or "Could not resolve Git root.")


def stop(root, expected):
    if not any(all(row[key] == expected[key] for key in ("pid", "port", "birth", "address"))
               for row in listeners(root, expected["pid"])):
        raise RuntimeError("That server is no longer listening. Refresh and try again.")
    os.kill(expected["pid"], signal.SIGTERM)


def attach_panes(rows, owners, parents, omp_pids):
    for row in rows:
        pid = row["pid"]
        seen = set()
        while pid > 1 and pid not in seen:
            seen.add(pid)
            if pid in owners and "pane" not in row:
                row["pane"] = owners[pid]
            pid = parents.get(pid, 0)
            if pid in omp_pids:
                row["omp"] = True
    return rows


def managed_listeners(rows, panes, deadline):
    if not rows:
        return rows, {}
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        return rows, {}
    parents, births, omp_pids = {}, {}, set()
    try:
        for pid, parent, birth, program in _processes("-e", timeout=min(remaining, 3)):
            parents[pid] = parent
            births[pid] = birth
            if program in OMP:
                omp_pids.add(pid)
    except subprocess.TimeoutExpired:
        return rows, {}
    rows = [row for row in rows if births.get(row["pid"]) == row["birth"] and row["pid"] not in omp_pids]
    # Reuse a pane's shell only while its PID and start time still match.
    owners, shells = {}, {}
    for pane, cached in (panes or {}).items():
        if cached and births.get(cached["pid"]) == cached["birth"]:
            pid = cached["pid"]
        else:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                continue  # Cached panes further down still have valid identities.
            try:
                child = tern_cli("process", pane, timeout=min(remaining, 0.5)).get("child") or {}
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError):
                continue  # A managed pane can close during the scan.
            pid = child.get("pid")
            if pid not in births:
                continue
        owners[pid] = int(pane)
        shells[pane] = {"pid": pid, "birth": births[pid]}
    return attach_panes(rows, owners, parents, omp_pids), shells


def main(cwd, action):
    # Leave time for JSON delivery inside the window helper's five-second timeout.
    deadline = time.monotonic() + 4
    if action == "scripts":
        # The listener scan already resolved this project root.
        warnings = []
        result = {"scripts": scripts(Path(cwd), warnings)}
        if warnings:
            result["warning"] = "Could not read: " + ", ".join(warnings)
        return result
    root = project_root(Path(cwd).resolve(strict=True))
    if action == "root":
        return {"root": str(root)}
    if action == "stop":
        expected = json.load(sys.stdin)
        if str(root) != expected["root"]:
            raise RuntimeError("The project changed. Refresh before stopping a server.")
        stop(root, expected)
        return {}
    owned = json.load(sys.stdin)
    rows, shells = managed_listeners(listeners(root), owned.get(str(root)), deadline)
    return {"root": str(root), "listeners": rows, "shells": shells}


if __name__ == "__main__":
    try:
        if sys.argv[1] == "--count":
            json.dump({"count": len(listeners(Path(sys.argv[2])))}, sys.stdout)
        else:
            json.dump(main(sys.argv[1], sys.argv[2]), sys.stdout)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        json.dump({"error": str(error)}, sys.stdout)
