import json
from pathlib import Path
import shlex
import tempfile
import unittest
from unittest.mock import patch

import servers


class ServerTests(unittest.TestCase):
    def test_high_ports_and_invalid_ports(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            sockets = "p13\ncnode\n" + "".join(f"n*:{p}\n" for p in (0, 49151, 49152, 65535, 65536))
            with patch.object(servers, "output", side_effect=[sockets, f"p13\nn{root}\n", "13 today\n"]):
                self.assertEqual([row["port"] for row in servers.listeners(root)], [49151, 49152, 65535])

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
        with patch.object(servers, "project_root", return_value=root), \
             patch.object(servers, "scripts", side_effect=AssertionError("unexpected script discovery")), \
             patch.object(json, "load", return_value=owned), \
             patch.object(servers, "listeners", side_effect=lambda _: [{"pid": 12}]), \
             patch.object(servers, "output", return_value="10 1 today\n12 10 now\n") as ps, \
             patch.object(servers, "tern_cli", return_value={"child": {"pid": 10}}) as cli:
            first = servers.main(".", "scan")
            self.assertEqual(first["listeners"], [{"pid": 12, "pane": 200}])
            owned[str(root)] = first["shells"]
            self.assertEqual(servers.main(".", "scan")["listeners"], first["listeners"])
            ps.return_value = "10 1 today\n12 1 now\n"
            self.assertEqual(servers.main(".", "scan")["listeners"], [{"pid": 12}])
            cli.assert_called_once()
            ps.return_value = "10 1 tomorrow\n12 10 now\n"
            cli.return_value = {"child": None}
            self.assertEqual(servers.main(".", "scan")["listeners"], [{"pid": 12}])

    def test_stop_rejects_a_reused_pid(self):
        expected = {"pid": 42, "port": 3000, "birth": "old"}
        with patch.object(servers, "listeners", return_value=[dict(expected, birth="new")]), \
             patch.object(servers.os, "kill") as kill:
            with self.assertRaisesRegex(RuntimeError, "no longer listening"):
                servers.stop(Path("/project"), expected)
            kill.assert_not_called()

    def test_only_listener_descendants_get_managed_output_controls(self):
        rows = servers.attach_panes([{"pid": 12}, {"pid": 13}], {10: 200, 11: 201},
                                    {12: 50, 50: 10, 13: 1})
        self.assertEqual(rows, [{"pid": 12, "pane": 200}, {"pid": 13}])


if __name__ == "__main__":
    unittest.main()
