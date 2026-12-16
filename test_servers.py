import json
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import servers


class ServerTests(unittest.TestCase):
    def test_distinct_binds_on_the_same_port(self):
        sockets = ("p13\ncnode\nf1\ntIPv6\nn*:3000\nf2\ntIPv4\nn*:3000\n"
                   "n127.0.0.2:3000\nn127.0.0.2:3000\nn[::1]:3000\nnbad@host:3000\n")
        with patch.object(servers, "output", side_effect=[sockets, "p13\nn/project\n",
                                                         "13 1 Sun Dec 13 08:28:15 2026 node\n"]):
            rows = servers.listeners(Path("/project"))
        self.assertCountEqual([row["address"] for row in rows], ["[::]", "0.0.0.0", "127.0.0.2", "[::1]"])

    def test_high_ports_and_invalid_ports(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            sockets = "p13\ncnode\n" + "".join(f"n*:{p}\n" for p in (0, 49151, 49152, 65535, 65536))
            with patch.object(servers, "output", side_effect=[sockets, f"p13\nn{root}\n",
                                                             "13 1 Sun Dec 13 08:28:15 2026 node\n"]):
                self.assertEqual([row["port"] for row in servers.listeners(root)], [49151, 49152, 65535])

    def test_omp_ancestry_without_managed_panes_excludes_internal_sockets(self):
        root = Path("/project/omp")
        sockets = "p10\nc19.6.0\nn*:58152\np12\ncnode\nn*:3000\np14\ncnode\nn*:4000\n"
        cwds = "".join(f"p{pid}\nn{root}\n" for pid in (10, 12, 14))
        birth = "Sun Dec  6 08:28:15 2026"
        processes = (f"10 1 {birth} omp\n11 10 {birth} /bin/zsh\n12 11 {birth} node dev\n"
                     f"13 1 {birth} node /project/omp --agent omp\n14 13 {birth} node dev\n")
        with patch.object(servers, "output", side_effect=[sockets, cwds, processes, processes]):
            rows, _ = servers.managed_listeners(servers.listeners(root), None, float('inf'))
        self.assertEqual([(row["port"], row.get("omp")) for row in rows], [(3000, True), (4000, None)])
        self.assertEqual(rows[0]["birth"], birth)

    def test_omp_attribution_rejects_reused_listener_pid_and_preserves_pane(self):
        birth = "Sun Dec 13 08:28:15 2026"
        processes = (f"10 1 {birth} /usr/bin/oh-my-pi\n11 10 {birth} zsh\n"
                     f"12 11 {birth} node\n13 11 {birth} node\n14 99 {birth} node\n")
        rows = [{"pid": 12, "birth": birth}, {"pid": 13, "birth": "old"}, {"pid": 14, "birth": birth}]
        with patch.object(servers, "output", return_value=processes):
            result, _ = servers.managed_listeners(rows, {"200": {"pid": 11, "birth": birth}}, float('inf'))
        self.assertEqual(result, [{"pid": 12, "birth": birth, "pane": 200, "omp": True},
                                  {"pid": 14, "birth": birth}])

    def test_slow_panes_do_not_hide_listeners_or_cached_owners(self):
        birth = "Sun Dec 13 08:28:15 2026"
        processes = f"10 1 {birth} zsh\n12 10 {birth} node\n14 1 {birth} node\n"
        rows = [{"pid": 12, "birth": birth}, {"pid": 14, "birth": birth}]
        cached = {"pid": 10, "birth": birth}
        panes = {"1": False, "2": False, "3": False, "4": cached}
        with patch.object(servers, "output", return_value=processes), \
             patch.object(servers.time, "monotonic", side_effect=[2, 3, 3.75, 4]), \
             patch.object(servers, "tern_cli", side_effect=subprocess.TimeoutExpired("tern", 1)) as cli:
            result, shells = servers.managed_listeners(rows, panes, 4)
        self.assertEqual([call.kwargs["timeout"] for call in cli.call_args_list], [0.5, 0.25])
        self.assertEqual(result, [{"pid": 12, "birth": birth, "pane": 4}, {"pid": 14, "birth": birth}])
        self.assertEqual(shells, {"4": cached})

    def test_process_tree_timeout_keeps_discovered_listeners(self):
        rows = [{"pid": 12, "port": 3000, "birth": "started"}]
        with patch.object(servers.time, "monotonic", return_value=3.75), \
             patch.object(servers, "output", side_effect=subprocess.TimeoutExpired("ps", 0.25)) as ps:
            self.assertEqual(servers.managed_listeners(rows, {}, 4), (rows, {}))
        self.assertEqual(ps.call_args.kwargs["timeout"], 0.25)

    def test_only_non_repositories_fall_back_to_the_folder(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            self.assertEqual(servers.project_root(root), root)
            (root / ".git").write_text("invalid")
            with self.assertRaises(RuntimeError):
                servers.project_root(root)

    def test_stop_rechecks_the_current_project(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(servers, "stop") as stop, \
             patch.object(json, "load", return_value={"root": "/other"}):
            with self.assertRaisesRegex(RuntimeError, "project changed"):
                servers.main(folder, "stop")
            stop.assert_not_called()

    def test_scripts_use_project_manager_and_quote_names(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "pnpm-lock.yaml").touch()
            (root / "package.json").write_text(json.dumps({"scripts": {
                "custom; exit": "echo ok", "predev": "echo prepare", "dev": "vite",
            }}))
            (root / "composer.json").write_text('{"scripts":{"serve":"php -S localhost:8000"}}')
            rows = servers.scripts(root)
            self.assertEqual([row["name"] for row in rows], ["dev", "composer serve", "custom; exit"])
            self.assertEqual(shlex.split(rows[-1]["command"]), ["pnpm", "run", "custom; exit"])

    def test_workspace_paths_managers_and_exclusions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "yarn.lock").touch()
            (root / "package.json").write_text(json.dumps({
                "packageManager": "pnpm@10.0.0+sha512.abc", "scripts": {"dev": "root"},
                "workspaces": {"packages": ["apps/*", "apps/api", "!apps/skip", "../*", "node_modules/*"]},
            }))
            for name, manager in [("apps/api", "bun@1"), ("apps/a ' b", "bad; exit@1"),
                                  ("apps/skip", ""), ("apps/deep/nested", ""), ("node_modules/tool", "")]:
                folder = root / name
                folder.mkdir(parents=True)
                (folder / "package.json").write_text(json.dumps({"scripts": {"dev": "run"}, "packageManager": manager}))
            (root / "apps/link").symlink_to(root / "node_modules/tool")
            rows = servers.scripts(root)
            self.assertEqual([r["name"] for r in rows], ["dev", "apps/a ' b · dev", "apps/api · dev"])
            self.assertEqual([r["path"] for r in rows], [".", "apps/a ' b", "apps/api"])
            self.assertEqual(len({r["id"] for r in rows}), 3)
            self.assertEqual(rows[0]["command"], "pnpm run dev")
            self.assertEqual(shlex.split(rows[1]["command"]), ["cd", "./apps/a ' b", "&&", "pnpm", "run", "dev"])
            self.assertEqual(rows[2]["command"], "cd ./apps/api && bun run dev")

    def test_pnpm_recursive_globs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "pnpm-workspace.yaml").write_text("packages:\n  - 'lib/**'\n  - '!**/test/**'\n")
            for name in ("lib/a/b", "lib/test/b", "lib/a/node_modules/tool"):
                folder = root / name
                folder.mkdir(parents=True)
                (folder / "package.json").write_text('{"scripts":{"serve":"vite"}}')
            self.assertEqual([r["command"] for r in servers.scripts(root)], ["cd ./lib/a/b && pnpm run serve"])

    def test_invalid_manifests_do_not_hide_valid_scripts(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "pnpm-workspace.yaml").write_text("packages: [")
            (root / "package.json").write_text('{"scripts":{"dev":"vite"},"workspaces":["apps/*"]}')
            (root / "composer.json").write_text('{"scripts":[]}')
            for name, text in [("broken", "{"), ("good", '{"scripts":{"start":"run"}}')]:
                folder = root / "apps" / name
                folder.mkdir(parents=True)
                (folder / "package.json").write_text(text)
            result = servers.main(directory, "scripts")
            self.assertEqual([row["name"] for row in result["scripts"]], ["dev", "apps/good · start"])
            for path in ("apps/broken/package.json", "composer.json", "pnpm-workspace.yaml"):
                self.assertIn(path, result["warning"])

            (root / "package.json").write_bytes(b"\xff")
            (root / "composer.json").write_text('{"scripts":{"serve":"php"}}')
            result = servers.main(directory, "scripts")
            self.assertEqual([row["name"] for row in result["scripts"]], ["composer serve"])
            self.assertIn("package.json", result["warning"])

    def test_listener_poll_revalidates_cached_shells_and_ancestry_without_reading_scripts(self):
        root = Path("/project")
        owned = {str(root): {"200": False}}
        birth = "Sun Dec 13 08:28:15 2026"
        listener = {"pid": 12, "birth": birth}
        with patch.object(servers, "project_root", return_value=root), \
             patch.object(servers, "scripts", side_effect=AssertionError("unexpected script discovery")), \
             patch.object(json, "load", return_value=owned), \
             patch.object(servers, "listeners", side_effect=lambda _: [listener.copy()]), \
             patch.object(servers, "output", return_value=f"10 1 {birth} zsh\n12 10 {birth} node\n") as ps, \
             patch.object(servers, "tern_cli", return_value={"child": {"pid": 10}}) as cli:
            first = servers.main(".", "scan")
            self.assertEqual(first["listeners"], [dict(listener, pane=200)])
            owned[str(root)] = first["shells"]
            self.assertEqual(servers.main(".", "scan")["listeners"], first["listeners"])
            ps.return_value = f"10 1 {birth} zsh\n12 1 {birth} node\n"
            self.assertEqual(servers.main(".", "scan")["listeners"], [listener])
            cli.assert_called_once()
            ps.return_value = f"10 1 Sun Dec 13 08:28:16 2026 zsh\n12 10 {birth} node\n"
            cli.return_value = {"child": None}
            self.assertEqual(servers.main(".", "scan")["listeners"], [listener])

    def test_stop_rejects_a_reused_pid(self):
        expected = {"pid": 42, "port": 3000, "birth": "old", "address": "127.0.0.1"}
        with patch.object(servers, "listeners", return_value=[dict(expected, birth="new"),
                                                            dict(expected, address="[::1]")]), \
             patch.object(servers.os, "kill") as kill:
            with self.assertRaisesRegex(RuntimeError, "no longer listening"):
                servers.stop(Path("/project"), expected)
            kill.assert_not_called()

    def test_only_listener_descendants_get_managed_output_controls(self):
        rows = servers.attach_panes([{"pid": 12}, {"pid": 13}], {10: 200, 11: 201},
                                    {12: 50, 50: 10, 13: 1}, set())
        self.assertEqual(rows, [{"pid": 12, "pane": 200}, {"pid": 13}])


if __name__ == "__main__":
    unittest.main()
