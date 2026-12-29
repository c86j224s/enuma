"""Install versioned app files. Data and machine configuration stay outside releases."""

import fcntl
import json
import os
import plistlib
import shutil
import subprocess as sp
import sys
import tempfile
from pathlib import Path

from launch_agents import installed, loaded, inspect_services, logs, plist, start, stop


def atomic_file(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(content)
    os.replace(f.name, path)


def link(path, release):
    if release is None:
        path.unlink(missing_ok=True)
    else:
        tmp = path.with_name(f".{path.name}-{os.getpid()}")
        tmp.symlink_to(release)
        os.replace(tmp, path)


class Service:
    def __init__(self, root, labels):
        self.root = Path(root).expanduser().absolute()
        self.labels = labels
        self.current = self.root / "current"
        self.previous = self.root / "previous"

    def version(self, pointer):
        if not pointer.is_symlink():
            if pointer.exists():
                raise ValueError(f"Expected a release link at {pointer}")
            return None
        release = pointer.resolve(strict=True)
        if release.parent != (self.root / "releases").resolve():
            raise ValueError(f"Unexpected release directory: {release}")
        return release

    def show(self, wait=False):
        release = self.version(self.current)
        print("Installed:", release.name if release else "unversioned or absent")
        if release:
            urls = json.loads((release / "endpoints.json").read_text())
        else:
            urls = self.legacy_urls()
        return inspect_services(self.labels, urls, wait)

    def legacy_urls(self):
        return []

    def after_deploy(self):
        pass

    def deploy(self):
        folder = self.root / "releases"
        folder.mkdir(exist_ok=True)
        revision = sp.check_output(["git", "rev-parse", "--short=12", "HEAD"], text=True).strip()
        dest = Path(tempfile.mkdtemp(prefix=revision+"-", dir=folder))
        try:
            configs, urls = self.prepare(dest)
            if [c["Label"] for c in configs] != self.labels or not urls:
                raise ValueError("Missing service configuration")
            (dest / "endpoints.json").write_text(json.dumps(urls))
        except BaseException:
            shutil.rmtree(dest)
            raise
        self.activate(dest, configs)

    def activate(self, dest, configs):
        old = self.version(self.current)
        self.version(self.previous)
        paths = [plist(label) for label in self.labels]
        saved = {p: p.read_bytes() if p.exists() else None for p in paths}
        running = [x for x in self.labels if loaded(x)]
        try:
            stop(self.labels)
            link(self.current, dest)
            if configs:
                for path, config in zip(paths, configs):
                    atomic_file(path, plistlib.dumps(config))
            start(self.labels)
            if not self.show(wait=True):
                raise RuntimeError("Release health check failed")
            if configs:
                self.after_deploy()
            link(self.previous, old)
        except BaseException:
            print("Activation failed. Restoring previous installation.", file=sys.stderr)
            stop(self.labels)
            link(self.current, old)
            for path, contents in saved.items():
                if contents is None:
                    path.unlink(missing_ok=True)
                else:
                    atomic_file(path, contents)
            start(running)
            print("Restored:", old or "previous launch configuration", file=sys.stderr)
            raise

    def operate(self, cmd):
        if cmd == "deploy":
            self.deploy()
            return
        if cmd == "stop":
            stop(self.labels)
            return
        for label in self.labels:
            args = installed(label).get("ProgramArguments", [])
            if not args or not os.access(args[0], os.X_OK):
                raise RuntimeError(f"{label} missing. Run make deploy first.")
        if cmd == "rollback":
            prior = self.version(self.previous)
            if not prior or not self.version(self.current):
                raise RuntimeError("No previous version available")
            if (prior / "endpoints.json").read_bytes() != (self.current / "endpoints.json").read_bytes():
                raise RuntimeError("Endpoints changed. Verify compatibility before restoring manually.")
            self.activate(prior, None)
            return
        if cmd == "restart":
            stop(self.labels)
        start(self.labels)
        if not self.show(wait=True):
            raise RuntimeError("Service health check failed")

    def run(self, cmd):
        if cmd in ("status", "health"):
            if not self.show() and cmd == "health":
                raise SystemExit(1)
        elif cmd == "logs":
            logs(self.labels, sys.argv[2] if len(sys.argv)>2 else 60)
        elif cmd in ("start", "stop", "restart", "deploy", "rollback"):
            self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
            (self.root / "logs").mkdir(exist_ok=True)
            with (self.root / ".operation.lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                self.operate(cmd)
        else:
            raise ValueError(f"Unknown service command: {cmd}")


def main(factory):
    try:
        if sys.platform != "darwin":
            raise RuntimeError("macOS LaunchAgents are required")
        main_service = factory()
        main_service.run(sys.argv[1])
    except (ValueError, RuntimeError, OSError, sp.CalledProcessError) as exc:
        sys.exit(f"Service operation failed: {exc}")
