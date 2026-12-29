import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import service


class SettingsTest(unittest.TestCase):
    def test_update_preserves_existing_launchagent(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, HOME=home,
                DEPLOY_DIR=home, LAUNCHD_LABEL="demo", SERVICE_UPDATE="1"):
            db = Path(home) / "custom db.sqlite3"
            addrs = "127.0.0.1:8000,192.0.2.1:8000"
            config = {"WorkingDirectory": home,
                      "ProgramArguments": ["demo", "-addr", addrs, "-db", str(db)]}
            app = service.Enuma()
            with patch("service.installed", return_value=config):
                self.assertEqual((addrs, db), app.settings())
            with patch("service.sp.run") as run:
                app.after_deploy()
                run.assert_not_called()

    def test_unknown_install_is_not_overwritten(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, HOME=home,
                DEPLOY_DIR=home, LAUNCHD_LABEL="demo", SERVICE_UPDATE="1"):
            (Path(home) / "bin").mkdir()
            with self.assertRaises(RuntimeError):
                service.Enuma().settings()


if __name__ == "__main__":
    unittest.main()
