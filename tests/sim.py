#!/usr/bin/env python3
"""The simulated scenarios pass, repeat, and replay (docs/sim.md).

    python3 tests/sim.py storage|garden

Runs every scenario of a world through tools/sim.py as a person would. One
that must pass runs in fresh processes, once more beside two that keep the
CPU busy, and every record must be the same. One that fails on purpose must
fail with the same message each time, replay to it, stop where it is asked
to, and show the first record that differs when the trace is altered.
"""
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "_build/sim"
PASS = {"storage": {"storage_power_loss": 7, "storage_faults": 11}, "garden": {"clock": 1, "network_congestion": 5}}
FAIL = {"storage": ("storage_lying_drive", 3, "recovered generation 2, acknowledged 3, in flight 3"),
        "garden": ("polled_clock", 1, "runaway: many steps and the instant does not end. Last to run: 0 sim_poll.g.bin")}
SWEEP = {"storage": range(100, 108), "garden": range(100, 103)}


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


def refusals():
    """What reaches a person, a network, a secret or a used store."""
    for word in ("quic=0", "vault=0", "window=1", "input=_build/x", "dhcp=1", "peer=0", "panel=1"):
        scenario = OUT / "refused.sim"
        scenario.write_text(f"garden-sim 1\nworld garden\nseed 1\nboot {word} _build/tests/hello.bin\nrun idle\n")
        said = subprocess.run([sys.executable, ROOT / "tools/sim.py", "run", scenario], cwd=ROOT,
                              stdin=subprocess.DEVNULL, capture_output=True, text=True)
        need(said.stdout + said.stderr, f"{word.split('=')[0]}= does not go with sim=", word)
    used = subprocess.run(["./run.sh", "incognito=1", "timeout=20", "sim=1", "_build/tests/hello.bin"], cwd=ROOT,
                          stdin=subprocess.DEVNULL, capture_output=True, text=True)
    need(used.stdout + used.stderr, "sim=: the store is not a blank one made for this run", "a used store")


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
        for other in SWEEP[world]:
            sim("run", scenario, "--seed", other)

    name, seed, message = FAIL[world]
    trace = OUT / f"{name}-{seed}.trace"
    said = sim("run", f"tests/sim/{name}.sim", "--repeat", 2, status=1)
    need(said, message, name)
    need(said, f"python3 tools/sim.py replay _build/sim/{name}-{seed}.trace", "the replay command")
    need(sim("replay", trace), message, "the replay of a failure")
    events = [l for l in trace.read_text().splitlines() if l.startswith("event ")]
    middle = events[len(events) // 2]
    number, at = middle.split()[1:3]
    stopped = sim("replay", trace, "--stop", f"event:{number}", "--then", "state; step")
    need(stopped, f"stopped after event {number} at {at} ns", "a stop at an event")
    altered = OUT / f"{name}-altered.trace"
    altered.write_text(trace.read_text().replace(middle, middle + " altered"))
    said = sim("replay", altered, status=3)
    need(said, f"  expected {middle} altered\n  actual   {middle}\n", "the first divergence")
    if world == "garden":
        refusals()
    print(f"tests/sim.py: {world}: {len(PASS[world])} scenarios repeat, 1 failure replays")


if __name__ == "__main__":
    main()
