#!/usr/bin/env python3
"""Interactive installed-build check. Without --live, only verify signing and fixture syntax."""

import argparse
import datetime
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import uuid

APP = Path("/Applications/Keyboard Cowboy v4.app")
HOST = APP / "Contents/MacOS/KeyboardCowboy"
HELPER = APP / "Contents/XPCServices/AppleScriptExecutor.xpc/Contents/MacOS/AppleScriptExecutor"
DOMAIN = "com.zenangst.keyboardcowboy.v4"
LOGS = Path.home() / "Library/Logs/Keyboard Cowboy v4"
SCRIPTS = {
    "wait": 'delay 15\nreturn "finished"',
    "cpu": "set n to 0\nrepeat 20000000 times\nset n to n + 1\nend repeat\nreturn n",
    "cancel": "delay 60",
    "recovery": "delay 1\nreturn 1",
    "finder": 'tell application "Finder" to return name of startup disk',
    "events": 'tell application "System Events" to return name of first application process whose frontmost is true',
}


def fixture():
    workflows = []
    for name in [*SCRIPTS, "notification"]:
        meta = {"id": name, "name": name, "enabled": True}
        if name == "notification":
            kind = "systemCommand"
            content = {"showNotificationCenter": {"_0": meta}}
        else:
            kind = "scriptCommand"
            content = {"script": {"_0": {
                "kind": {"appleScript": {"variant": {"regular": {}}}},
                "source": {"inline": {"_0": SCRIPTS[name]}}, "meta": meta,
            }}}
        command = {"id": name, "name": name, "kind": kind, "content": content}
        workflows.append({"id": name, "name": name, "isEnabled": True, "commands": [command]})
    group = {"id": "probes", "name": "Probes", "symbol": "applescript", "color": "#5783D0",
             "isEnabled": True, "workflows": workflows}
    return {"schemaVersion": 1, "requiresActivationReview": False,
            "configurations": [{"id": "live", "name": "Live acceptance", "groups": [group]}]}


def output(*args):
    return subprocess.check_output(args, text=True, timeout=10).strip()


def kc(directory, *args):
    env = os.environ.copy()
    env.pop("KC_SOCKET_DIRECTORY", None)
    if directory:
        env["KC_SOCKET_DIRECTORY"] = str(directory)
    result = subprocess.run([HOST.with_name("kc"), *args, "--json"], env=env,
                            capture_output=True, text=True, timeout=4)
    response = json.loads(result.stdout or "{}")
    if result.returncode or response.get("error"):
        raise RuntimeError(response.get("error", "kc unavailable"))
    return response


def ready(directory):
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        try:
            status = kc(directory, "status")["status"]
        except RuntimeError:
            status = {}
        if status.get("configuration") == "loaded" and status.get("remapping", {}).get("tapEnabled"):
            print(f"Service {status['serviceVersion']} loaded; tap enabled.")
            return
        time.sleep(0.2)
    raise RuntimeError("Service did not load with remapping active")


def require_stopped():
    if pids(HOST):
        raise RuntimeError("Quit Keyboard Cowboy v4 first")
    for bundle in ("com.zenangst.Keyboard-Cowboy", "com.zenangst.Keyboard-Cowboy.development", DOMAIN):
        if output("/usr/bin/lsappinfo", "find", "bundleID=" + bundle):
            raise RuntimeError(f"Quit {bundle} first. Do not run two remappers.")


def pids(executable):
    rows = output("/bin/ps", "-axww", "-o", "pid=,command=").splitlines()
    return [int(pid) for pid, command in (row.split(None, 1) for row in rows)
            if command == str(executable) or command.startswith(str(executable) + " ")]


def probe(directory, name):
    run_id = str(uuid.uuid4())
    print(f"{name}: starting {run_id}", flush=True)
    start = time.monotonic()
    kc(directory, "workflow", "run", name, "--detach", "--run-id", run_id)
    samples, executors = [], set()
    cancel_sent = False
    while time.monotonic() - start < 130:
        before = time.monotonic()
        status = kc(directory, "status")["status"]
        samples.append(1000 * (time.monotonic() - before))
        if not status["remapping"]["tapEnabled"]:
            raise RuntimeError("Event tap disabled")
        current = pids(HELPER)
        executors.update(current)
        run = kc(directory, "run", "status", run_id)["run"]
        elapsed = time.monotonic() - start
        if run["state"] not in ("running", "cancellationRequested"):
            print(f"{name}: {run['state']} {elapsed:.2f}s, executor PIDs={sorted(executors)}, "
                  f"kc status n={len(samples)} max={max(samples):.1f}ms")
            if run["state"] != ("cancelled" if cancel_sent else "succeeded"):
                raise RuntimeError(run.get("error", "Unexpected run outcome"))
            if not executors and name in ("wait", "cpu", "recovery"):
                raise RuntimeError("Executor not observed")
            if name == "cancel" and not cancel_sent:
                raise RuntimeError("Cancellation not exercised")
            return
        if name == "cancel" and not cancel_sent and elapsed >= 3:
            if not current:
                raise RuntimeError("Executor not observed")
            kc(directory, "run", "cancel", run_id)
            cancel_sent = True
        time.sleep(0.2)
    raise RuntimeError("Run outcome unknown; do not retry")


def restore(config):
    # Ask only the fixture instance to quit through AppKit, preserving its quit barriers.
    for pid in pids(HOST):
        command = output("/bin/ps", "-ww", "-p", str(pid), "-o", "command=")
        if command == f"{HOST} --configuration {config}":
            output("/usr/bin/osascript", "-l", "JavaScript", "-e",
                   'ObjC.import("AppKit"); '
                   f'$.NSRunningApplication.runningApplicationWithProcessIdentifier({pid}).terminate')
    for _ in range(50):
        if not pids(HOST):
            break
        time.sleep(0.2)
    else:
        raise RuntimeError("Service still running. Quit the fixture manually before relaunching v4.")
    require_stopped()
    output("/usr/bin/open", "-g", APP)
    ready(None)
    print("Normal Service restored.")


def live(directory):
    if not sys.stdin.isatty():
        raise RuntimeError("Run interactively in Terminal")
    require_stopped()
    config = directory / "workflows.json"
    config.write_text(json.dumps(fixture()))
    input("Press Return, then switch to blank TextEdit. In 5s, type and test Tab/Fn during launch and both scripts. ")
    time.sleep(5)
    require_stopped()
    started = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds")
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal.default_int_handler)
    try:
        output("/usr/bin/open", "-g", "--env", f"KC_SOCKET_DIRECTORY={directory}", APP,
               "--args", "--configuration", config)
        ready(directory)
        rows = kc(directory, "workflow", "list")["workflowList"]["workflows"]
        if [row["id"] for row in rows] != [*SCRIPTS, "notification"]:
            raise RuntimeError("Unexpected fixture workflows")
        for name in ("wait", "cpu", "cancel", "recovery"):
            probe(directory, name)
        if input("Query Finder and System Events, then toggle Notification Center once? [y/N] ").lower() == "y":
            print("Note the app named by any permission prompts and whether Notification Center opens.")
            for name in ("finder", "events", "notification"):
                probe(directory, name)
    finally:
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_IGN)
        restore(config)
        lines = [line for log in LOGS.glob("runs-*.log") for line in log.read_text().splitlines()
                 if line[:23] >= started[:23]]
        count = sum("remap interrupted" in line for line in lines)
        print("Logged tap interruptions:", count if lines else "diagnostics unavailable")
        if count and sys.exc_info()[0] is None:
            raise RuntimeError("Remapping was interrupted")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true", help="requires consent, remapping enabled and both versions quit")
    args = parser.parse_args()
    requirement = f'anchor apple generic and certificate leaf[subject.OU] = "E23HUP39A3" and identifier "{DOMAIN}"'
    output("/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=" + requirement, APP)
    with tempfile.TemporaryDirectory(prefix="kcl.", dir=output("getconf", "DARWIN_USER_TEMP_DIR")) as temp:
        directory = Path(temp)
        for name, source in SCRIPTS.items():
            output("/usr/bin/osacompile", "-o", directory / (name + ".scpt"), "-e", source)
        print("Installed signature and AppleScript syntax verified.")
        if args.live:
            consent = subprocess.run(["/usr/bin/defaults", "read", DOMAIN, "approvedAppleScriptHost"],
                                     capture_output=True, text=True, timeout=5)
            if consent.returncode or consent.stdout.strip() != "AppleScriptExecutor.xpc/v1":
                raise RuntimeError("Enable isolated helper consent in v4 Settings first")
            live(directory)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.SubprocessError, OSError, EOFError, KeyboardInterrupt) as error:
        sys.exit(f"Stopped: {error or 'interrupted'}")
