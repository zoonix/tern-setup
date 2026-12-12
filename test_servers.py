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
