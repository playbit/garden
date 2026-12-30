#!/usr/bin/env python3
"""Restart each display owner in a private Garden and verify recovery."""
from pathlib import Path
import argparse
import hashlib
import re
import socket
import struct
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"


def wait(probe, what, timeout=30):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        value = probe()
        if value:
            return value
        time.sleep(.08)
    raise RuntimeError("timed out waiting for " + what)


def program_output(console, start, label):
    """What the console holds from byte start until the exit of label's program.

    garden start -w can return before vzrun has copied that output to the file.
    Bedrock's exit line follows everything the program printed."""
    end = rf"bedrock: cell (\d+): {re.escape(label)}, [\s\S]*bedrock: cell \1: exit "

    def read():
        return console.read_bytes()[start:].replace(b"\r", b"").decode(errors="replace")

    try:
        wait(lambda: re.search(end, read()), f"the exit of {label} on the console")
    except RuntimeError as error:
        raise RuntimeError(f"{error}, which holds:\n{read()[-4000:]}") from None
    return read()


HOME = "/garden/_build/apps/home.g.bin"


def press(garden, find, what):
    # The rail slides for 180 ms when its windows change. A press at a
    # place read during a slide lands on whatever has moved there since.
    # Moving the pointer draws a frame even at rest. Press once that later
    # frame has the target where the frame before had it.
    def look(pointer=""):
        tree = garden("tree")
        at = find(tree)
        return (at, tree) if at and pointer in tree else None

    at, tree = wait(look, what)
    for _ in range(100):
        x, y = map(round, at)
        x += f"; pointer {x},{y} " in tree
        garden("input", f"move {x} {y}")
        before = at
        at, tree = wait(lambda: look(f"; pointer {x},{y} "), what)
        if at == before:
            return garden("input", "down left", "up left")
    raise RuntimeError(what + " did not come to rest")


def window_menu(garden):
    # The + button after each window is as wide as the caption is tall.
    pattern = r'box at [\d.]+,(\d+) \1x\d+ visible ([\d.]+),\1 \1x(\d+) color 0+ \[input\]'

    def plus(tree):
        for width, x, height in re.findall(pattern, tree):
            if int(width) == int(height) + 8:
                return float(x) + int(width) / 2, int(width) + int(height) / 2

    press(garden, plus, "rail + button")
    wait(lambda: " surface at " in garden("tree"), "the + button's menu")


def select_window(garden, label):
    window_menu(garden)

    # Restrict hits to the menu surface. A caption can have the same name.
    def entry(tree):
        matches = re.findall(r' visible ([\d.]+),([\d.]+) [^\n]*"' + re.escape(label) + '"', tree.partition(" surface at ")[2])
        if matches:
            x, y = map(float, matches[-1])
            return x + 4, y + 4

    press(garden, entry, label)
    wait(lambda: " surface at " not in garden("tree"), "window menu dismissal")
    time.sleep(.18)


def caption_menu(garden):
    # The active caption is the input between the two 24x32 controls.
    pattern = r'box at (-?\d+),0 24x32 [^\n]+\[input\]'
    x1, x2 = map(int, wait(lambda: re.findall(pattern, garden("tree")), "active controls"))
    x = max(0, min(1279, (x1 + x2 + 24) // 2))
    garden("input", f"move {x} 16", "down left", "up left")
    wait(lambda: " surface at " in garden("tree"), "caption menu")


def show_home(garden):
    # Installed Home opens the file browser first. Give the developer
    # window a full display so both the sidebar and composer fit.
    select_window(garden, "Project Tools")
    garden("input", "key 125 down", "key 42 down", "key 33 down", "key 33 up", "key 42 up", "key 125 up")
    wait_fullscreen(garden)


def wait_fullscreen(garden):
    wait(lambda: re.search(r'box at 0,0 (\d+x\d+) visible 0,0 \1 color 3c003c003c003c00 radius 4 \[input\]', garden("tree")),
         "fullscreen Home")


def cell_records(name, build=BUILD):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(10)
        sock.connect(str(build / (name + ".sock")))
        sock.sendall(struct.pack("<II", 5, 0))  # AGENT_CELLS
        with sock.makefile("rb") as f:
            result = {}
            while True:
                kind, size = struct.unpack("<II", f.read(8))
                data = f.read(size)
                if kind == 107:  # AGENT_DONE
                    assert struct.unpack_from("<q", data, 8)[0] >= 0
                    return result
                if kind == 102:  # AGENT_CELL
                    slot, state = struct.unpack_from("<II", data)
                    if state in (1, 2, 4):
                        label = data[40:].split(b"\0", 1)[0].decode()
                        result[label] = slot, struct.unpack_from("<Q", data, 32)[0]


def build(private):
    subprocess.run(["sh", "-ec", '''
        . ./_build/app.env
        $APP_CC -c tests/desktop/fault.c -o "$1/fault.o"
        for app in compositor home; do
            "$APP_LANG" build src "sys.$app.main" > "$1/$app.c"
            $APP_CC -c "$1/$app.c" -o "$1/$app.o"
            $APP_LD -Wl,--wrap=cell_event_next,--wrap=cell_event_peek $APP_OBJS "$1/$app.o" "$1/fault.o" -o "$1/$app.elf"
            $APP_OBJCOPY -O binary "$1/$app.elf" "$1/$app.bin"
        done
        for mode in 0 1 2 3; do
            target=/garden/_build/tests/ui_demo.g.bin
            if [ "$mode" = 3 ]; then target=/garden/$1/home.bin; fi
            $APP_CC -DCONTENTION=$mode -DCONTENDED=\\"$target\\" -c tests/desktop/contention.c -o "$1/contention.o"
            $APP_LD -Wl,--wrap=cell_event_next,--wrap=cell_event_remove $APP_OBJS _build/obj/apps/replicator.g.o "$1/contention.o" -o "$1/replicator.elf"
            $APP_OBJCOPY -O binary "$1/replicator.elf" "$1/replicator$mode.bin"
        done
        $APP_CC -c tests/desktop/witness.c -o "$1/witness.o"
        $APP_LD $APP_OBJS "$1/witness.o" -o "$1/witness.elf"
        $APP_OBJCOPY -O binary "$1/witness.elf" "$1/witness.bin"
    ''', "build", str(private.relative_to(ROOT))], cwd=ROOT, check=True)


def cell_notices(private):
    subprocess.run(["sh", "-ec", '''
        . ./_build/app.env
        $APP_CC -c apps/init.c -o "$1/init.o"
        $APP_CC -c tests/desktop/notices.c -o "$1/notices.o"
        $APP_LD -Wl,--wrap=cell_main,--wrap=hcall $APP_OBJS "$1/init.o" "$1/notices.o" -o "$1/init.elf"
        $APP_OBJCOPY -O binary "$1/init.elf" "$1/init.bin"
    ''', "build", str(private)], cwd=ROOT, check=True)
    guest = subprocess.run(["./run.sh", "incognito=1", "first=1", "_build/tests/counter.bin",
                            str(private.relative_to(ROOT) / "init.bin")], cwd=ROOT, check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30, text=True)
    assert "released Cell with READY and ENDED" in guest.stdout, guest.stdout
    root = re.search(r"^bedrock: cell (\d+): /garden/[^\n]+/init\.bin,", guest.stdout, re.M)
    assert root and "counter: " in guest.stdout, guest.stdout
    assert f"bedrock: cell {root[1]}: exit 0:" in guest.stdout, guest.stdout
    assert "init: FAILED" not in guest.stdout, guest.stdout
    print("Init consumed both notices after dropping the Cell and exited successfully.", flush=True)


def exercise(private, name, direct, mode):
    def cli(op, *words):
        return subprocess.check_output([BUILD / "garden", op, "-n", name, *words],
                                       cwd=ROOT, text=True, stderr=subprocess.STDOUT, timeout=65)
    console = BUILD / (name + ".console")

    def logs():
        return console.read_text(errors="replace")

    def witness():
        values = re.findall(r"recovery witness ([a-f0-9]{16})", logs())
        return int(values[-1], 16) if values else 0

    def visible_text(cell, word):
        try:
            tree = cli("tree")
        except subprocess.CalledProcessError as error:
            # The gateway returns SYS_E_FULL if publication overtakes its three reads.
            if error.output.strip() == "garden: Bedrock refused: -5":
                return []
            raise
        return re.findall(rf'cell/{cell}/node/\d+ glyph-run at .*?visible (-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?) \S+ .*?"{word}"',
                          tree)

    def show_demo(home, client):
        # Boot clients get a window on the first snapshot, including after recovery.
        wait(lambda: visible_text(home, "ui_demo"), "Home's UI demo row")
        return wait(lambda: visible_text(client, "apps"), "UI demo sidebar")

    owner = str(private.relative_to(ROOT) / ("home.bin" if direct else "compositor.bin"))
    witness_bin = str(private.relative_to(ROOT) / "witness.bin")
    replicator = str(private.relative_to(ROOT) / f"replicator{mode}.bin")
    if direct:
        cli("boot", "offscreen=1", "service=0", "home=0", "gateway=1", "source=2", "gpu=3",
            "replicator=4", "clipboard=5", owner, "_build/apps/gateway.g.bin", "_build/apps/source.bin",
            "_build/apps/gpu.g.bin", replicator, "_build/apps/clipboard.g.bin", "_build/tests/ui_demo.g.bin")
    else:
        cli("boot", "background=1", "service=0", "compositor=0", "gateway=1", "source=2", "home=3",
            "gpu=4", "replicator=5", owner, "_build/apps/gateway.g.bin", "_build/apps/source.bin",
            "_build/apps/home.g.bin", "_build/apps/gpu.g.bin", replicator, "_build/tests/ui_demo.g.bin")
    try:
        wait(lambda: "home: on screen" in logs(), "original Home frame")
        home_cell = next(v[0] for k, v in cell_records(name).items()
                         if k.endswith("/home.bin" if direct else "/home.g.bin"))
        wait(lambda: visible_text(home_cell, "ui_demo"), "boot client in Home's first cell list")
        cli("load", witness_bin)
        before = cell_records(name)
        def label(fragment):
            return next(k for k in before if fragment in k)
        comp = label(owner)
        home = comp if direct else label("/home.g.bin")
        app = label("/ui_demo.g.bin")
        init, peer = label("/init.bin"), label("/witness.bin")
        show_demo(before[home][0], before[app][0])
        wait(lambda: "ui_demo: on screen" in logs(), "original client frame")
        def display(cell):
            caps = cli("caps", str(cell))
            match = re.search(r"slot (\d+): Display .*?object (\d+), [^\n]+, lent", caps)
            assert match, caps
            return match.groups()
        slot, device = display(before[init][0])
        old_count = wait(lambda: witness() >= 2 and witness(), "witness counter")
        binary = hashlib.sha256((ROOT / witness_bin).read_bytes()).hexdigest()
        cli("input", "key 88 down")
        if mode != 2:
            wait(lambda: "init: waiting for a busy desktop store" in logs(), "busy heap restart")
            refused = subprocess.run([BUILD / "garden", "start", "-n", name, binary, "during-recovery"],
                                     cwd=ROOT, capture_output=True, text=True, timeout=10)
            assert refused.returncode and "(-7)" in refused.stderr, refused
        wait(lambda: "replacement compositor presented its first frame" in logs(), "replacement presentation")
        if mode == 2:
            assert "replicator kept its watch across restart" in logs()
            assert "init: waiting for a busy desktop store" not in logs()
        else:
            assert "replicator acquired writable window" in logs()
            if mode == 1:
                wait(lambda: "replicator mapped heap while store stayed busy" in logs(), "release of the first open")
        assert logs().count("test: malformed compositor replies sent") == (0 if direct else 2)
        assert "503808 bytes" not in cli("caps", str(before[init][0]))
        wait(lambda: all(k in cell_records(name) for k in (app, home)), "desktop after replication")
        after = cell_records(name)
        assert display(after[init][0]) == (slot, device)
        assert f"bedrock: cell {before[comp][0]}: fault: BRK instruction" in logs()
        assert re.search(r"init: Display loan returned on handle \d+", logs())
        assert all(before[k] != after[k] for k in (comp, home, app))
        assert all(before[k] == after[k] for k in before if k not in (comp, home, app))
        assert after[peer] == before[peer]
        wait(lambda: witness() > old_count, "witness increment after the fault")
        client = after[app][0]
        rows = show_demo(after[home][0], client)
        wait(lambda: logs().count("ui_demo: on screen") >= 2, "replacement client frame")
        x, y = rows[0]
        cli("input", f"move {round(float(x))+2} {round(float(y))+2}", "down left", "up left")
        wait(lambda: len(visible_text(client, "apps")) == 2, "client's changed heading")
        print(f"Display slot {slot}, object {device} returned to init {before[init]}; "
              f"{app} {before[app]} -> {after[app]} accepted input; witness {after[peer]} "
              f"counter {old_count} -> {witness()}.")
    finally:
        cli("halt")
        # A unique test store can be large; after halt it is ours to discard.
        (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cell-notices", action="store_true", help="only run the headless init lifecycle test")
    args = parser.parse_args()
    name = "rec" + uuid.uuid4().hex[:7]
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="rec-") as d:
        private = Path(d)
        cell_notices(private)
        if not args.cell_notices:
            build(private)
            print(name, flush=True)
            exercise(private, name, direct=False, mode=0)
            exercise(private, name, direct=True, mode=1)
            exercise(private, name, direct=True, mode=2)
            # Home's boot already holds its preparation writer when the store is busy.
            exercise(private, name, direct=True, mode=3)
