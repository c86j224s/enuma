"""Control only the specified user's LaunchAgents and inspect their HTTP endpoints."""

import os
import plistlib
import subprocess as sp
import time
from pathlib import Path

DOMAIN = f"gui/{os.getuid()}"


def plist(label):
    if not label or Path(label).name != label or label in (".", ".."):
        raise ValueError("Invalid LaunchAgent label")
    return Path.home() / "Library/LaunchAgents" / (label + ".plist")


def installed(label):
    path = plist(label)
    if not path.is_file():
        return {}
    result = plistlib.loads(path.read_bytes())
    if result.get("Label") != label:
        raise ValueError(f"Unexpected LaunchAgent in {path}")
    return result


def agent(label, args, root, env):
    old = installed(label)
    return dict(Label=label, ProgramArguments=list(map(str, args)),
                WorkingDirectory=str(root),
                EnvironmentVariables=dict(HOME=str(Path.home()), PATH=os.environ["PATH"] + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                                           USER=os.environ.get("USER", ""), **env),
                RunAtLoad=old.get("RunAtLoad", True), KeepAlive=old.get("KeepAlive", True),
                StandardOutPath=str(root / "logs" / (label + ".log")),
                StandardErrorPath=str(root / "logs" / (label + ".err")))


def loaded(label):
    return sp.run(["launchctl", "print", f"{DOMAIN}/{label}"],
                  stdout=sp.DEVNULL, stderr=sp.DEVNULL).returncode == 0


def running(label):
    result = sp.run(["launchctl", "print", f"{DOMAIN}/{label}"],
                    capture_output=True, text=True)
    return result.returncode == 0 and any(
        line.strip() == "state = running" for line in result.stdout.splitlines())


def stop(labels):
    for label in reversed(labels):
        if loaded(label):
            sp.run(["launchctl", "bootout", f"{DOMAIN}/{label}"], check=True)
            for _ in range(50):
                if not loaded(label):
                    break
                time.sleep(.1)
            else:
                raise RuntimeError(f"{label} is still loaded")


def start(labels):
    for label in labels:
        if not loaded(label):
            sp.run(["launchctl", "bootstrap", DOMAIN, plist(label)], check=True)
        if not running(label):
            sp.run(["launchctl", "kickstart", f"{DOMAIN}/{label}"], check=True)


def check(url):
    result = sp.run(["curl", "--noproxy", "*", "--max-time", "3", "-s",
                     "-o", os.devnull, "-w", "%{http_code}", url],
                    stdout=sp.PIPE, text=True)
    return result.returncode == 0 and result.stdout.startswith("2")


def inspect_services(labels, urls, wait=False):
    deadline = time.monotonic() + (30 if wait else 0)
    while True:
        states = {label: running(label) for label in labels}
        results = {url: check(url) for url in urls}
        ready = bool(results) and all(states.values()) and all(results.values())
        if ready or time.monotonic() >= deadline:
            break
        time.sleep(.5)
    for label, active in states.items():
        print(label, "running" if active else "not running")
    for url, ok in results.items():
        print(url, "ok" if ok else "down")
    return ready


def logs(labels, lines):
    for label in labels:
        config = installed(label)
        for key in ("StandardOutPath", "StandardErrorPath"):
            if key in config and Path(config[key]).is_file():
                print(config[key], flush=True)
                sp.run(["tail", "-n", str(int(lines)), config[key]], check=True)
