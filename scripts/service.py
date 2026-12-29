"""Keep this machine's listener and DB across updates, including legacy installs."""
import os
from pathlib import Path
import shutil
import subprocess as sp

from launch_agents import agent, installed
from mac_service import Service, main


def addresses(args):
    return args[args.index("-addr")+1]


def probes(addrs):
    return [f"http://{addr.strip()}{path}" for addr in addrs.split(",")
            for path in ("/api/v1/health", "/")]


class Enuma(Service):
    def __init__(self):
        super().__init__(os.environ["DEPLOY_DIR"], [os.environ["LAUNCHD_LABEL"]])
        self.preserve_routes = False

    def legacy_urls(self):
        args = installed(self.labels[0]).get("ProgramArguments")
        return probes(addresses(args)) if args else []

    def settings(self):
        saved = installed(self.labels[0])
        if os.getenv("SERVICE_UPDATE") == "1":
            if saved:
                if Path(saved["WorkingDirectory"]).resolve() != self.root.resolve():
                    raise RuntimeError("DEPLOY_DIR differs from installed LaunchAgent")
                args = saved["ProgramArguments"]
                self.preserve_routes = True
                return addresses(args), Path(args[args.index("-db")+1])
            if self.current.exists() or (self.root / "bin").exists() or (self.root / ".tailnet-serve-port").exists():
                raise RuntimeError("Missing LaunchAgent. Verify settings before explicit deployment.")
        return os.environ["LISTEN_ADDR"], Path(os.environ["DEPLOY_DB"]).absolute()

    def prepare(self, dest):
        addr, db = self.settings()
        db.parent.mkdir(parents=True, exist_ok=True)
        binary = Path(os.environ["SRC_BIN"])
        web = Path(os.environ["SRC_WEB"])
        if not binary.is_file() or not (web / "index.html").is_file():
            raise RuntimeError("Missing release files. Run make build.")
        shutil.copy2(binary, dest / "enuma-server")
        shutil.copytree(web, dest / "web")
        args = [self.current / "enuma-server", "-addr", addr, "-db", db,
                "-web-dir", self.current / "web"]
        config = agent(self.labels[0], args, self.root, {"LANG": "en_US.UTF-8"})
        config["StandardOutPath"] = str(self.root / "logs/server.log")
        config["StandardErrorPath"] = str(self.root / "logs/server.err.log")
        return [config], probes(addr)

    def after_deploy(self):
        # A routine update must never disable or replace an existing Serve handler.
        if not self.preserve_routes:
            sp.run(["./scripts/deploy-launchd.sh", "routes"], check=True)


if __name__ == "__main__":
    main(Enuma)
