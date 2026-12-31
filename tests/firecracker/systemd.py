#!/usr/bin/env python3
"""systemd-run and systemctl on a Mac, for tests of host/firecracker/service.py.

Called by those names it takes what the service says and no more: a transient
unit with RuntimeMaxSec, KillMode=mixed, TimeoutStopSec and an output file.
A process of its own keeps each unit, as PID 1 would. It is not systemd: the
same tests run against the real one on Linux.
"""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

UNITS = Path(os.environ["STANDIN_UNITS"])


def write(path, **what):
    part = path.with_suffix(".part")
    part.write_text(json.dumps(what))
    part.replace(path)


def keep(path, properties, command):
    """The unit's life, in a process that nobody else ends."""
    stop = []
    signal.signal(signal.SIGTERM, lambda *_: stop.append("stop"))
    out = open(properties["StandardOutput"].split(":", 1)[1], "w")
    main = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
    write(path, pid=os.getpid(), state="active", at=0)
    end = time.monotonic() + float(properties["RuntimeMaxSec"])
    result = "success"
    while main.poll() is None and not stop:
        if time.monotonic() >= end:
            stop.append(result := "timeout")
        time.sleep(.02)
    if main.poll() is None:
        main.terminate()
        try:
            main.wait(float(properties["TimeoutStopSec"]))
        except subprocess.TimeoutExpired:
            main.kill()
            main.wait()
    # What a cgroup would still hold: whatever names this boot's directory.
    run = command[command.index("--dir") + 1]
    ps = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True).stdout
    for line in ps.splitlines():
        if line.endswith(f"--config-file {run}/config.json"):
            os.kill(int(line.split()[0]), signal.SIGKILL)
    if result == "success" and main.returncode == 0:
        path.unlink()  # a transient unit that ended well is forgotten
    else:
        write(path, pid=os.getpid(), state="failed", at=int(time.clock_gettime(time.CLOCK_MONOTONIC) * 1e6))


def run(words):
    name, properties = None, {}
    while words[0].startswith("-"):
        word = words.pop(0)
        if word == "-p":
            key, properties[key] = (pair := words.pop(0).split("=", 1))[0], pair[1]
        elif word.startswith("--unit="):
            name = word[7:]
        elif word != "--quiet":
            sys.exit(f"stand-in: {word}?")
    assert properties["KillMode"] == "mixed"
    path = UNITS / name
    if path.exists():
        sys.exit(f"Unit {name} was already loaded.")
    if (UNITS / "slow").exists():
        time.sleep(float((UNITS / "slow").read_text()))  # its caller can be gone by now
    write(path, pid=0, state="activating", at=0)
    if os.fork() == 0:
        os.setsid()
        for fd in (0, 1, 2):  # systemd-run's caller waits for the end of its output
            os.dup2(os.open(os.devnull, os.O_RDWR), fd)
        keep(path, properties, words)
        os._exit(0)
    while path.exists() and json.loads(path.read_text())["state"] == "activating":
        time.sleep(.01)


def control(words):
    verb, path = words[0], UNITS / words[-1]
    unit = json.loads(path.read_text()) if path.exists() else dict(pid=0, state="inactive", at=0)
    if verb == "show":
        print(f"ActiveState={unit['state']}\nInactiveEnterTimestampMonotonic={unit['at']}")
    elif verb == "stop" and unit["state"] == "active":
        os.kill(unit["pid"], signal.SIGTERM)
        while path.exists() and json.loads(path.read_text())["state"] == "active":
            time.sleep(.02)
    elif verb == "reset-failed" and unit["state"] == "failed":
        path.unlink()


(run if Path(sys.argv[0]).name == "systemd-run" else control)(sys.argv[1:])
