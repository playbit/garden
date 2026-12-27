#!/usr/bin/env python3
"""What must stay together, across three Gardens (docs/file_system_plan.md).

Three people work apart on one weather station: settings that combine by
themselves, a calibration that is only right as a whole, and rules that need a
program that understands them. No link has that program beside it. It runs
later, on one device at a time, and is src/tests/replica_together.g.
"""
import importlib.util
from pathlib import Path
import re
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("fs_replicas", ROOT / "tests/fs-replicas.py")
fs_replicas = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fs_replicas)
Person, together = fs_replicas.Person, fs_replicas.together
ALICE, BEN, CAROL, START = "3 110", "5 100", "1 90", "1 100"


def link(a, b, **options):
    return fs_replicas.link(a, b, None, None, **options)


def read(programs, *people):
    """What each device shows from cold. All of it must be equal, order too."""
    shown = together(*[(fs_replicas.snapshot, who, programs, 5) for who in people])
    assert all(one == shown[0] for one in shown), shown
    said = [row.removeprefix("replica: ") for row in shown[0][0] if row.startswith("replica: ")]
    main = dict(row.removeprefix("Main ").split(": ", 1) for row in said if row.startswith("Main "))
    whole = [row.split(": ")[1] for row in sorted(said) if re.match(r"calibration \d: ", row)]
    replaced = [row.split(": ")[1] for row in said if " replaced: " in row]
    mixed = next(row.removeprefix("file by file: ") for row in said if row.startswith("file by file: "))
    used = next(row.removeprefix("in use: ") for row in said if row.startswith("in use: "))
    assert used in whole, (used, whole)
    return main, whole, replaced, mixed, used


def settings(main, colors):
    """Carol renamed the file that Alice changed. Any of the colors will do, but the same one everywhere."""
    assert main["position"] == "52" and "place" not in main, main
    assert sorted(main["color"].split("|")) == sorted(colors), main


def story(tmp, programs, *, stops=None, **options):
    tmp.mkdir()
    alice, ben, carol = Person(tmp, "alice", 1000), Person(tmp, "ben", 2000), Person(tmp, "carol", 3000)
    alice.range = fs_replicas.SEED
    alice.alone(programs[0], fs_replicas.SEED)
    alice.range = "1000-1099"
    link(alice, ben, **options)
    link(alice, carol, **options)
    together((alice.alone, programs[1]), (ben.alone, programs[2]), (carol.alone, programs[3]))

    # Alice and Ben meet. With `stops`, Ben loses power with part of it.
    logs = link(alice, ben, stops=stops, **({"cuts": [(1, "fspeer: power cut")]} if stops else options))
    assert not options or all("offers it again" in log for log in logs), logs
    main, whole, _, mixed, kept = read(programs, alice, ben)
    assert main["place"] == "52" and sorted(main["color"].split("|")) == ["green", "red"], main
    assert sorted(whole) == sorted([ALICE, BEN]), whole
    # The control: read file by file, Ben's offset meets Alice's gain.
    assert sorted(mixed.split(" ")[0].split("|")) == ["3", "5"] and mixed.split(" ")[1] == "110", mixed
    # Nothing conflicts here, and Ben's rule still uses the old name.
    assert (main["unit"], main["frost"], main["heat"]) == ("degrees", "degrees < 0", "temp > 30"), main

    # Ben runs the program that knows calibrations and rules. After a restart
    # it finds nothing left to do.
    log = ben.alone(programs[4])
    assert "chose among 2 calibrations" in log and "merged Main and changed 1 rules" in log, log[-2000:]
    log = ben.alone(programs[4])
    assert "chose among" not in log and "merged Main" not in log, log[-2000:]
    main, now, replaced, _, _ = read(programs, ben)
    assert now == [kept] and sorted(replaced) == sorted([ALICE, BEN]) and main["heat"] == "degrees > 30", (main, now, replaced)

    # Carol's work is as old as Alice's and Ben's. It reaches Alice before
    # Ben's merge, and Ben after it.
    link(alice, carol, **options)
    main, whole, _, _, _ = read(programs, alice, carol)
    settings(main, ["green", "red", "yellow"])
    assert sorted(whole) == sorted([ALICE, BEN, CAROL]), whole
    link(ben, alice, **options)
    link(ben, carol, **options)
    main, whole, replaced, _, used = read(programs, alice, ben, carol)
    settings(main, ["green", "red", "yellow"])
    assert sorted(whole) == sorted([kept, CAROL]) and used == kept and sorted(replaced) == sorted([ALICE, BEN]), (whole, replaced)
    assert (main["heat"], main["wind"]) == ("degrees > 30", "temp < 5 and gusts"), main

    # Carol's calibration didn't replace the one in use. The same program
    # again, on another device, settles that.
    log = carol.alone(programs[6])
    assert "chose among 2 calibrations" in log and "merged Main and changed 1 rules" in log, log[-2000:]
    link(carol, alice, **options)
    link(carol, ben, **options)
    main, now, replaced, _, _ = read(programs, alice, ben, carol)
    settings(main, ["green", "red", "yellow"])
    assert now == [kept] and sorted(replaced) == sorted(whole), (now, replaced)
    assert (main["frost"], main["heat"], main["wind"]) == ("degrees < 0", "degrees > 30", "degrees < 5 and gusts"), main
    return main["color"], now[0]


def main():
    began = time.monotonic()
    with tempfile.TemporaryDirectory(dir=fs_replicas.BUILD, prefix="fstogether-") as path:
        tmp = Path(path)

        def part(n):
            tree = fs_replicas.copy_source(tmp, f"src-{n}", [("tests/replica_together.g", "const PART int = 0", f"const PART int = {n}")])
            return fs_replicas.compile_program(tmp, tree, f"together-{n}", "tests.replica_together.main")

        shuffled = fs_replicas.copy_source(tmp, "src-shuffled", fs_replicas.SHUFFLE)
        stopping = fs_replicas.copy_source(tmp, "src-stopping", fs_replicas.STOP)
        *programs, transport, owner, stops = together(
            *[(part, n) for n in range(7)],
            (fs_replicas.compile_program, tmp, shuffled, "shuffled", "sys.fs.transport.main"),
            (fs_replicas.compile_program, tmp, shuffled, "busy", "sys.fs.peer.main"),
            (fs_replicas.compile_program, tmp, stopping, "stopping", "sys.fs.peer.main"))
        ends = together(
            (lambda: story(tmp / "story-plain", programs),),
            (lambda: story(tmp / "story-cut", programs, stops=stops),),
            (lambda: story(tmp / "story-shuffled", programs, transport=transport, owner=owner),))
        for name, (color, calibration) in zip(("in order", "cut while receiving", "reversed and repeated"), ends):
            print(f"together: {name}: three disks agree on the colors {color} and calibration {calibration}")
        print(f"together: done after {time.monotonic() - began:.0f} s")


if __name__ == "__main__":
    main()
