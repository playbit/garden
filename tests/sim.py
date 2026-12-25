#!/usr/bin/env python3
"""The simulated scenarios pass, repeat, and replay (docs/sim.md).

    python3 tests/sim.py storage|garden|home

Runs every scenario of a group through tools/sim.py as a person would. One
that must pass runs in fresh processes, once more beside two that keep the
CPU busy, and every record must be the same. One that fails on purpose must
fail with the same message each time, replay to it, stop where it is asked
to, and show the first record that differs when the trace is altered.
Home's trees and pictures are compared too. The groups may run at once.
"""
import hashlib
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "_build/sim"
PASS = {"storage": {"storage_power_loss": 7, "storage_faults": 11}, "garden": {"clock": 1, "network_congestion": 5},
        "home": {"home_motion": 1}}
FAIL = {"storage": ("storage_lying_drive", 3, "recovered generation 2, acknowledged 3, in flight 3"),
        "garden": ("polled_clock", 1, "runaway: many steps and the instant does not end. Last to run: 0 sim_poll.g.bin")}
SWEEP = {"storage": range(100, 108), "garden": range(100, 103), "home": range(100, 103)}


def sim(*args, status=0):
    done = subprocess.run([sys.executable, ROOT / "tools/sim.py", *map(str, args)], cwd=ROOT,
                          stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if done.returncode != status:
        sys.exit(f"sim.py: FAILED: tools/sim.py {' '.join(map(str, args))}: status {done.returncode}, not {status}\n"
                 f"{done.stdout}{done.stderr}")
    return done.stdout


def need(text, part, what):
    if part not in text:
        sys.exit(f"sim.py: FAILED: {what}: no {part!r} in\n{text}")


def together(f, items):
    """f of each, three at a time: a run is a VM."""
    with ThreadPoolExecutor(3) as pool:
        list(pool.map(f, items))


def refusals():
    """What reaches a person, a network, a secret or a used store."""
    def refused(word):
        scenario = OUT / f"refused-{word.split('=')[0]}.sim"
        scenario.write_text(f"garden-sim 1\nworld garden\nseed 1\nboot {word} _build/tests/hello.bin\nrun idle\n")
        said = subprocess.run([sys.executable, ROOT / "tools/sim.py", "run", scenario], cwd=ROOT,
                              stdin=subprocess.DEVNULL, capture_output=True, text=True)
        need(said.stdout + said.stderr, f"{word.split('=')[0]}= does not go with sim=", word)
    together(refused, ("quic=0", "vault=0", "window=1", "input=_build/x", "dhcp=1", "peer=0", "panel=1"))
    used = subprocess.run(["./run.sh", "incognito=1", "timeout=20", "sim=1", "_build/tests/hello.bin"], cwd=ROOT,
                          stdin=subprocess.DEVNULL, capture_output=True, text=True)
    need(used.stdout + used.stderr, "sim=: the store is not a blank one made for this run", "a used store")


def pictures():
    """Home's kept frames: what a tree and a shot of one name are of, and
    the hash of the pixels."""
    seen = [l.split() for l in (OUT / "home_motion-1.trace").read_text().splitlines()
            if l.startswith(("see tree ", "see shot "))]
    frames = {(kind, name): frame for _, kind, name, _, frame, *_ in seen}
    names = sorted({name for _, name in frames})
    for name in names:
        if frames["tree", name] != frames["shot", name]:
            sys.exit(f"sim.py: FAILED: {name}: the tree is of frame {frames['tree', name]}, the shot of {frames['shot', name]}")
    return {name: hashlib.sha256((OUT / f"{name}.png").read_bytes()).hexdigest() for name in names}


def looks():
    """Looking in the middle changes nothing after it, nor do the pixels change."""
    first = pictures()
    said = sim("replay", "_build/sim/home_motion-1.trace", "--stop", "event:62",
               "--then", "state; see width; tree looked; shot looked; step; continue")
    need(said, "records are the recorded ones", "a replay that was looked at")
    if len(first) != 3 or pictures() != first:
        sys.exit("sim.py: FAILED: the pictures of two runs differ")


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in PASS:
        sys.exit(f"usage: python3 tests/sim.py {'|'.join(PASS)}")
    world = sys.argv[1]
    for name, seed in PASS[world].items():
        scenario, trace = f"tests/sim/{name}.sim", f"_build/sim/{name}-{seed}.trace"
        need(sim("run", scenario, "--repeat", 2), "the same 2 times", name)
        busy = [subprocess.Popen([sys.executable, "-c", "while True: pass"]) for _ in range(2)]
        try:
            need(sim("replay", trace), "records are the recorded ones", name)
        finally:
            for b in busy:
                b.kill()
                b.wait()
        together(lambda other: sim("run", scenario, "--seed", other), SWEEP[world])

    if world == "home":
        looks()
        print("tests/sim.py: home: 1 scenario repeats, with its trees and pictures")
        return
    name, seed, message = FAIL[world]
    trace = OUT / f"{name}-{seed}.trace"
    said = sim("run", f"tests/sim/{name}.sim", "--repeat", 2, status=1)
    need(said, message, name)
    need(said, f"python3 tools/sim.py replay _build/sim/{name}-{seed}.trace", "the replay command")
    need(sim("replay", trace), message, "the replay of a failure")
    events = [l for l in trace.read_text().splitlines() if l.startswith("event ")]
    times = [e.split()[2] for e in events]
    middle = next(e for e, t, after in zip(events[len(events) // 2 - 1:], times[len(events) // 2 - 1:], times[len(events) // 2:])
                  if t != after)  # the last of its instant, where a run can stop
    number, at = middle.split()[1:3]
    stopped = sim("replay", trace, "--stop", f"event:{number}", "--then", "state; step")
    need(stopped, f"stopped after event {number} at {at} ns", "a stop at an event")
    need(sim("replay", trace, "--stop", f"event:{len(events)}", "--then", "state"),
         f"stopped after event {len(events)} at {times[-1]} ns", "a look at the failure")
    altered = OUT / f"{name}-altered.trace"
    altered.write_text(trace.read_text().replace(middle, middle + " altered"))
    said = sim("replay", altered, status=3)
    need(said, f"  expected {middle} altered\n  actual   {middle}\n", "the first divergence")
    if world == "garden":
        refusals()
    print(f"tests/sim.py: {world}: {len(PASS[world])} scenarios repeat, 1 failure replays")


if __name__ == "__main__":
    main()
