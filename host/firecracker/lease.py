#!/usr/bin/env python3
"""Wait for a free worker of tools/test-batch.py and hand over its agent stream.

python3 lease.py SECONDS [LAST]
python3 lease.py wait NAME

The workers are the instances w0, w1, ... of garden host. Each has a lock that
this process holds for as long as its client is connected. Its first line says
which one it is, its vCPUs, its MiB and how long the client waited. The agent
stream follows. LAST is the one to try after all others. A worker that is not running is
booted first. Exit 75 if none was free in time, and 127 once `down` has made
the file `closed` here. wait says within a second whether no client has the
worker any more.
"""
import fcntl
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent


def main(seconds, last=""):
    began = time.monotonic()
    homes = sorted(Path(os.environ["GARDEN_INSTANCES"]).glob("w*"), key=lambda home: (home.name == last, home.name))
    while True:
        for home in homes:  # the first one that is free holds the most
            lock = os.open(home / "lease", os.O_RDWR | os.O_CREAT, 0o600)
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                os.close(lock)
                continue
            if (HERE / "closed").exists():  # after the lock, so that wait can rely on it
                return 127
            return serve(home, lock, time.monotonic() - began)
        if (HERE / "closed").exists():
            return 127
        if time.monotonic() - began > seconds:
            return 75
        # A client says nothing before it has a worker. It left if this reads.
        if select.select([0], [], [], .1)[0]:
            return 1


def serve(home, lock, waited):
    garden = [sys.executable, str(HERE / "garden"), "host"]
    rows = subprocess.run([*garden, "instances"], capture_output=True, text=True).stdout
    if f"{home.name}: running" not in rows:
        booted = subprocess.run([*garden, "boot", home.name], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if booted.returncode:
            sys.stderr.write(booted.stdout)
            return 1
    how = json.loads((home / "instance.json").read_text())
    print(home.name, how["cpus"], how["memory"], f"{waited:.3f}", flush=True)
    os.set_inheritable(lock, True)
    os.execv(sys.executable, [*garden, "connect", home.name])


def wait(name):
    lock = os.open(Path(os.environ["GARDEN_INSTANCES"]) / name / "lease", os.O_RDWR | os.O_CREAT, 0o600)
    for _ in range(10):
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return 0
        except BlockingIOError:
            time.sleep(.1)
    return 1


if __name__ == "__main__":
    if sys.argv[1] == "wait":
        sys.exit(wait(sys.argv[2]))
    sys.exit(main(float(sys.argv[1]), *sys.argv[2:]))
