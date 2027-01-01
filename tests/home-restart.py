"""Restart Home's keeper after a lost ACQUIRE and a lost LAUNCH, each time on the same store.

Run after gmake. src/tests/home_restart.g has the stages.
"""
import re
import subprocess
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "_build"
NAME = "r" + uuid.uuid4().hex[:4]


def garden(verb, *args, check=True):
    subprocess.run([BUILD / "garden", verb, "-n", NAME, *args], cwd=ROOT, check=check, capture_output=True, timeout=120)


def boot():
    """One boot, and what the keeper's test said in it."""
    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=1", "_build/tests/home_restart.g.bin",
           "_build/apps/gateway.g.bin")
    end = time.monotonic() + 30
    while True:
        log = (BUILD / (NAME + ".console")).read_text(errors="replace").replace("\r", "")
        if "home_restart: ok" in log or re.search(r"cell 0: (fault|exit)", log):
            break
        assert time.monotonic() < end, log[-2500:]
        time.sleep(.05)
    garden("halt")
    assert "home_restart: ok" in log, log[-2500:]
    return re.findall(r"^home_restart: (?!ok)(.*)", log, re.M)


def main():
    subprocess.run(["tools/build-app.sh", "tests.home_restart.main"], cwd=ROOT, check=True, capture_output=True)
    try:
        said = [boot() for _ in range(3)]
    finally:
        garden("halt", check=False)
    assert said == [[], ["the worker was found and released"], ["the outcome was found"]], said
    for left in BUILD.glob(NAME + ".*"):
        left.unlink()
    print("home-restart: ok")


if __name__ == "__main__":
    main()
