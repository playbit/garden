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
PASS = {"storage": {"storage_power_loss": 7, "storage_faults": 11}, 
        "garden": {"clock": 1, "network_congestion": 5, "link_delays": 2, "gpu_end": 1},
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


def cannot():
    """What is no scenario or no trace ends with 2, and a name of a look
    stays in _build/sim."""
    boot = "do boot\nrun idle\n"
    bad = {"seed": "seed abc\n", "range": f"seed {2**64}\n", "limit": "seed 1\nlimit x\n",
           "step": "seed 1\nstep x\n", "expect": "seed 1\nexpect\n", "event": "seed 1\nexpect event\n",
           "order": "seed 1\ndo nosuch\nrun idle\n", "words": "seed 1\ndo commit a\nrun idle\n",
           "near": f"seed 1\n{boot}expect power ~ 1 1\n", "shot": f"seed 1\n{boot}shot a\n",
           "aim": "seed 1\naim 1ms\n",
           "tree": f"seed 1\n{boot}tree ../a\n"}
    for name, text in bad.items():
        scenario = OUT / f"cannot-{name}.sim"
        scenario.write_text(f"garden-sim 1\nworld storage\n{text}")
        sim("run", scenario, status=2)
    trace = OUT / "cannot-trace.trace"
    trace.write_text("garden-sim-trace 1\nscenario a b\n")
    sim("replay", trace, status=2)


def exact():
    """Times are compared as whole numbers, past what a float holds."""
    scenario = OUT / "exact.sim"
    text = "garden-sim 1\nworld storage\nseed 1\ndo boot\nrun idle\nrun start+9007198254740992ns\nexpect time == {}\n"
    for now, status in ((2**53, 0), (2**53 + 1, 1)):
        scenario.write_text(text.format(now))
        sim("run", scenario, status=status)


def refusals():
    """What reaches a person, a network, a secret or a used store."""
    def refused(word):
        scenario = OUT / f"refused-{word.split('=')[0]}.sim"
        scenario.write_text(f"garden-sim 1\nworld garden\nseed 1\nboot {word} _build/tests/hello.bin\nrun idle\n")
        said = subprocess.run([sys.executable, ROOT / "tools/sim.py", "run", scenario], cwd=ROOT,
                              stdin=subprocess.DEVNULL, capture_output=True, text=True)
        need(said.stdout + said.stderr, f"{word.split('=')[0]}= does not go with sim=", word)
        if said.returncode != 2:
            sys.exit(f"sim.py: FAILED: {word}: status {said.returncode}, not 2")
    together(refused, ("quic=0", "vault=0", "window=1", "input=_build/x", "dhcp=1", "peer=0", "panel=1", "paired=trial"))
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
    """Looking in the middle changes nothing after it, however often, nor do
    the pixels change. 40 trees take more steps than an instant has free."""
    first = pictures()
    said = sim("replay", "_build/sim/home_motion-1.trace", "--stop", "event:62",
               "--then", "state; see width; shot looked; " + "tree looked; " * 40 + "state; step; continue")
    need(said, "records are the recorded ones", "a replay that was looked at")
    clock = [l for l in said.splitlines() if l.startswith("  now ")]
    if len(clock) != 2 or clock[0] != clock[1]:
        sys.exit(f"sim.py: FAILED: looks moved the clock: {clock}")
    # A stop at an order's event is there, before the order after it.
    events = [l.split(maxsplit=3) for l in (OUT / "home_motion-1.trace").read_text().splitlines() if l.startswith("event ")]
    down, up = (max(i for i, e in enumerate(events) if e[3] == f"input {way} left") for way in ("down", "up"))
    need(sim("replay", "_build/sim/home_motion-1.trace", "--stop", f"event:{events[down][1]}", "--then", "continue"),
         f"stopped after event {events[up - 1][1]} at {events[down][2]} ns", "a stop at an input")
    if len(first) != 3 or pictures() != first:
        sys.exit("sim.py: FAILED: the pictures of two runs differ")


def dumped():
    """A shot has the pixels Bedrock dumped when that frame was presented,
    and not those of the next, which is presented by then."""
    text = (ROOT / "tests/sim/home_motion.sim").read_text()
    scenario = OUT / "home_frames.sim"
    scenario.write_text(text[:text.index("shot maximize")].replace("boot home=0", "boot frames=13 home=0")
                        + "shot dumped\nexpect presented == 13\nexpect shown == 12\n")
    folder = ROOT / "_build/frames"
    folder.mkdir(exist_ok=True)
    frames = [folder / f"{n}.png" for n in (12, 13)]
    for f in frames:
        f.unlink(missing_ok=True)
    sim("run", scenario)
    shot, shown, presented = (f.read_bytes() for f in (OUT / "dumped.png", *frames))
    if shot != shown or shown == presented:
        sys.exit("sim.py: FAILED: the shot is not the shown frame, or the next frame is the same")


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
        if world == "home":
            looks()  # before other seeds write pictures of the same names
        together(lambda other: sim("run", scenario, "--seed", other), SWEEP[world])

    if world == "home":
        dumped()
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
    said = sim("replay", trace, "--stop", f"event:{len(events)}", "--then", "state; step; continue")
    need(said, f"stopped after event {len(events)} at {times[-1]} ns", "a stop at the failure")
    need(said, "  power on\n" if world == "storage" else "  live 1\n", "a look at the failure")
    need(said, "records are the recorded ones", "a run that goes on from its failure")
    if world == "garden":  # met at a prompt with no step behind it
        scenario = OUT / "no-steps.sim"
        text = (ROOT / f"tests/sim/{name}.sim").read_text()
        scenario.write_text("".join(l for l in text.splitlines(True) if not l.startswith("run ")))
        need(sim("run", scenario, "--stop", "event:0", "--then", "step 9; continue", status=1), message, "a failure at the prompt")
    altered = OUT / f"{name}-altered.trace"
    altered.write_text(trace.read_text().replace(middle, middle + " altered"))
    said = sim("replay", altered, status=3)
    need(said, f"  expected {middle} altered\n  actual   {middle}\n", "the first divergence")
    if world == "garden":
        refusals()
    else:
        cannot()
        exact()
    print(f"tests/sim.py: {world}: {len(PASS[world])} scenarios repeat, 1 failure replays")


if __name__ == "__main__":
    main()
