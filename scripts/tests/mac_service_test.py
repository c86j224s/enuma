"""Exercise the release state machine without issuing any real launchd commands."""
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import launch_agents as agents
import mac_service as ops


class App(ops.Service):
    def prepare(self, dest):
        (dest / "app").write_text("executable")
        (dest / "app").chmod(0o755)
        return [agents.agent("demo", [self.current / "app"], self.root, {})], ["http://example.test"]


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.app = App(self.root, ["demo"])
        for mock in (patch.dict(os.environ, HOME=tmp.name), patch.object(ops, "start"),
                     patch.object(ops, "stop"), patch.object(ops, "loaded", return_value=False),
                     patch.object(ops, "inspect_services", return_value=True)):
            mock.start()
            self.addCleanup(mock.stop)

    def test_restarts_and_rollback(self):
        self.app.run("deploy")
        first = self.app.current.resolve()
        data = self.root / "data"
        data.write_text("persistent")
        self.app.run("deploy")
        second = self.app.current.resolve()
        self.assertNotEqual(first, second)
        with patch.object(App, "prepare", side_effect=AssertionError):
            for cmd in ("status", "health", "stop", "start", "restart"):
                self.app.run(cmd)
                self.assertEqual(second, self.app.current.resolve())
            self.app.run("rollback")
        self.assertEqual(first, self.app.current.resolve())
        self.assertEqual(data.read_text(), "persistent")

    def test_build_and_health_failures(self):
        self.app.run("deploy")
        first = self.app.current.resolve()
        with patch.object(App, "prepare", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                self.app.run("deploy")
        self.assertEqual(first, self.app.current.resolve())
        ops.inspect_services.return_value = False
        with self.assertRaises(SystemExit):
            self.app.run("health")
        with self.assertRaises(RuntimeError):
            self.app.run("deploy")
        self.assertEqual(first, self.app.current.resolve())

    def test_health_requires_every_process_and_endpoint(self):
        with patch.object(agents, "running", side_effect=[False, True, True]), \
                patch.object(agents, "check", side_effect=[True, False, True]):
            self.assertFalse(agents.inspect_services(["api"], ["a"]))
            self.assertFalse(agents.inspect_services(["api", "web"], ["a", "b"]))

    def test_update(self):
        source = self.root / "origin"
        dest = self.root / "checkout"
        def run(*args, cwd=source, ok=True):
            result = sp.run(args, cwd=cwd, capture_output=True, text=True)
            self.assertEqual(result.returncode == 0, ok, result.stderr)
        def commit(repo, msg):
            run("git", "-c", "user.name=Test", "-c", "user.email=test@example.com",
                "commit", "-am", msg, "--allow-empty", cwd=repo)
        def update(ok):
            run("sh", str(SCRIPTS / "update.sh"), cwd=dest, ok=ok)
        source.mkdir()
        run("git", "init", "-b", "main")
        (source / "Makefile").write_text("deploy:\n\t@exit 1\n")
        run("git", "add", "Makefile")
        commit(source, "initial")
        run("git", "clone", str(source), str(dest))
        (source / "Makefile").write_text("deploy:\n\t@echo $(SERVICE_UPDATE) > .git/result\n")
        commit(source, "new")
        (dest / "work").touch()
        update(False)
        (dest / "work").unlink()
        update(True)
        self.assertEqual("1", (dest / ".git/result").read_text().strip())
        run("git", "switch", "-c", "topic", cwd=dest)
        update(False)
        run("git", "switch", "main", cwd=dest)
        commit(dest, "local")
        update(False)


if __name__ == "__main__":
    unittest.main()
