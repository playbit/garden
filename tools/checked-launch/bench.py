import hashlib
import os
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

root = Path.cwd()
d = root / "_build/prep"
sys.path.insert(0, str(root / "tests"))
h = runpy.run_path("tests/home-drawings.py")
console = h["CONSOLE"]
name = h["NAME"]
policy, variant, run = sys.argv[1:]
receiver = run == "recipient"
fixtures = Path(__file__).resolve().parent
e = root.parent / "evidence" / run
e.mkdir(parents=True, exist_ok=True)
label = f"_build/prep/{run}-home.bin"
path = root / label
disk = root / "_build" / (name + ".store.img")
tree = root / "_build" / name / "src"
print("garden", name, "run", run)
if policy == "persistent":
    temporary = tempfile.TemporaryDirectory(prefix="verified-")
    profile = Path(temporary.name)
    disk.symlink_to(profile / "disk.img")
    os.environ["GARDEN_PROFILE"] = str(profile)
else:
    os.environ.pop("GARDEN_PROFILE", None)
with disk.resolve().open("xb") as f:
    f.truncate(1024 << 20)


def garden(op, *args):
    args = ["_build/prep/gateway.bin" if x == "_build/apps/gateway.g.bin" else x for x in args]
    return subprocess.check_output(
        [root / "_build/garden", op, "-n", name, *args], text=True, timeout=210
    )


h["boot"].__globals__["garden"] = garden


def read():
    return console.read_text(errors="replace")


def log(phase, start=0):
    text = read()[start:]
    (e / (phase + ".log")).write_text(text)
    print(
        phase,
        "jobs",
        text.count("cc-service: build "),
        "walks",
        text.count("TRACE walk "),
        re.findall(r"TRACE (?:present|times) [\d ]+", text),
    )
    assert ": fault:" not in text
    return text


def boot(stage, gap=False):
    shutil.copyfile(
        d / ((variant + "gap" if gap else "afterlate" if variant == "after" else "before") + ".bin"),
        path,
    )
    started = time.monotonic()
    h["boot"](label)
    print(stage, "volume ready seconds", round(time.monotonic() - started, 3))
    h["wait"]("Cypress Cove" if stage != "cold" else "Original")
    time.sleep(0.3)
    log(stage + "boot")


def close():
    h["tap"](512, 56)
    h["wait"]('"Closed"')


def show():
    _, x, y = h["canvas"]()
    garden("input", "move 5 5")
    time.sleep(0.25)
    shot = tree.parent / "shot.png"
    garden("shot", "-f", shot)
    pixel = h["png"](shot)
    return bytes(c for j in range(y, y + 512) for i in range(x, x + 512) for c in pixel(i, j))


def waitnew(start, marker, timeout=170):
    deadline = time.monotonic() + timeout
    while marker not in read()[start:]:
        if ": fault:" in read()[start:] or time.monotonic() > deadline:
            print(re.findall(r'"([^"]+)"', garden("tree"))[:40])
            raise AssertionError((marker, read()[-950:]))
        time.sleep(0.1)


def listing(phase):
    a = garden("binaries")
    (e / (phase + ".binaries")).write_text(a)
    return a


def launch(phase, row="Cypress Cove", gap=False):
    start = len(read())
    if phase == "cold":
        h["name"]("New Drawing", row)
    else:
        h["open_drawing"](row)
    if gap:
        waitnew(start, "TRACE before spawn")
        client.write_text(changed.replace("Sketch 2", "Sketch 3"))
        H4, P4 = importtree()
        assert H4 not in (H, H2, H3) and P4 not in (P, P3)
        print("midflight moved main", H4, P4)
        print("collect before", P in listing("before"))
        print("collect", garden("collect").strip(), garden("src", "collect").strip())
        kept = P in listing("after")
        print("collect after", kept)
        assert kept == (variant == "after")
        assert "/garden/" + label + "#" not in read()[start:]
    waitnew(start, "/garden/" + label + "#")
    h["canvas"]()
    h["wait"]('"Sketch 2"' if row == "Changed" else '"Sketch"')
    time.sleep(0.2)
    text = log(phase, start)
    if variant == "after":
        expected = {"Cypress Cove": (H, P), "Comment": (H2, P), "Changed": (H3, P3)}[row]
        records = re.findall(r"TRACE result H=(\w+) D=\w+ P=(\w+) B=\w+", text)
        assert records and all(r == expected for r in records)
        if phase.startswith("warm"):
            assert not any(
                tag in text
                for tag in ("TRACE walk", "TRACE checked lookup", "TRACE scan", "cc-service: build ")
            )
    if row == "Cypress Cove" and phase != "cold":
        assert show() == saved


def importtree():
    garden("src", "import", tree)
    return garden("src", "hash", "main", "sketch.window.main").split()[:2]


def export(entry):
    out = garden("build", entry)
    return Path(re.search(r"built (.+), [0-9]+ bytes", out)[1])


def receive(entry):
    # A different instance. The decision is already installed, the bytes are absent.
    binary = e.parent / "p1/leaf.bin"
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    assert digest not in listing("empty")

    def check(phase, row, marker, accepted=False):
        start = len(read())
        h["open_drawing"](row)
        waitnew(start, marker, 20)
        if accepted:
            waitnew(start, "/garden/" + label + "#", 20)
        h["wait"](
            "No permission to change this file" if accepted else "The saved program is unavailable"
        )
        text = log(phase, start)
        assert ("/garden/" + label + "#" in text) == accepted
        assert "cc-service: build " not in text and "TRACE scan " not in text
        if accepted:
            assert "B=" + digest in text

    check("missing", "Original", "TRACE exact bytes unavailable")
    assert digest in garden("push", binary)
    check("unapproved", "Comment", "TRACE unapproved result")
    check("lookalike", "Other", "TRACE declaration refused")
    check("approved", "Original", "TRACE approved leaf", True)
    check("warm", "Original", "TRACE reuse live", True)
    # Exact approval cannot create a generic cache hit. The local compiler
    # independently reproduces B for a regular export.
    start = len(read())
    assert export(entry).read_bytes() == binary.read_bytes()
    assert log("bytes-only", start).count("cc-service: build ") == 1
    check("no-substitution", "Comment", "TRACE unapproved result")
    garden("src", "drop", entry)
    check("dropped", "Original", "TRACE pin refused")
    print("passed")


try:
    base = ["offscreen=1", "network=0", "service=0", "gateway=0", "source=1"]
    apps = ["_build/apps/gateway.g.bin", "_build/apps/source.bin"]
    garden("boot", *base, *apps)
    shutil.copytree(root / "src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))
    probe = tree / "probe.g"
    shutil.copyfile(fixtures / "probe.g", probe)
    library = tree / "std/open_file.g"
    original = library.read_text()
    pins = []
    for declaration in (original, "-- Same layout, different declaration.\n" + original):
        library.write_text(declaration)
        garden("src", "import", tree)
        entry, code = garden("src", "hash", "main", "probe.main").split()[:2]
        assert "installed" in garden("src", "add", entry)
        pins.append((entry, code))
    valid, other = pins
    assert valid[0] != other[0] and valid[1] == other[1]
    library.write_text(original)
    if receiver:
        probe.write_text("-- Different H, same D and P.\n" + probe.read_text())
        garden("src", "import", tree)
        revised, same = garden("src", "hash", "main", "probe.main").split()[:2]
        assert revised != valid[0] and same == valid[1]
        assert "installed" in garden("src", "add", revised)
    probe.unlink()
    H, P = importtree()
    opener = tree / "sketch/window.g"
    opener.write_text("-- A newer default.\n" + opener.read_text())
    H2, P2 = importtree()
    client = tree / "sketch/client.g"
    old = client.read_text()
    changed = old.replace('ui.title "Sketch"', 'ui.title "Sketch 2"')
    client.write_text(changed)
    H3, P3 = importtree()
    client.write_text(old)
    assert importtree() == [H2, P2] and H2 != H and P == P2 and H3 != H2 and P3 != P
    print(H, P, H2, P2, H3, P3, valid, other)
    garden("halt")
    seed = tree / "seed.g"
    seed.write_text(
        (fixtures / "seed.g")
        .read_text()
        .replace("ORIGINAL", valid[0])
        .replace("OTHER", other[0])
        .replace("COMMENT", revised if receiver else H2)
        .replace("CHANGED", H3)
    )
    h["program"](tree, "seed", path)
    seed.unlink()
    garden("boot", *base, "prog0=/garden/_build/programs/sys/home/drawings/volume.g.bin", *apps, label)
    h["wait_console"]("seeded sessions", 20)
    garden("halt")
    boot("cold")
    if receiver:
        receive(valid[0])
        sys.exit(0)
    assert P not in listing("cold")
    launch("cold")
    assert garden("src", "status", H).startswith("on-demand ")
    h["stroke"]((30, 250), (143, 127), (226, 195), (301, 149), (468, 245))
    saved = show()
    print("saved", hashlib.sha256(saved).hexdigest())
    assert saved != b"\xff" * len(saved)
    close()
    for i in range(5):
        launch("warm" + str(i))
        close()
    client.write_text(changed)
    assert importtree() == [H3, P3]
    launch("moved")
    close()
    garden("halt")
    log("first-full")
    if policy == "persistent":
        assert (profile / "build-cache.key").is_file()
    boot("restart")
    listing("restart")
    launch("restart")
    close()
    if policy == "persistent" and variant == "after":
        offset = len(read())
        binary = export(H)
        shutil.copyfile(binary, e / "opener.bin")
        print("export B", hashlib.sha256(binary.read_bytes()).hexdigest())
        log("export", offset)
    garden("halt")
    log("restart-full")
    boot("gap", True)
    launch("gap", gap=True)
    close()
    for pin in (H2, H3):
        out = subprocess.check_output(
            [root / "_build/OnDemand.app/Contents/MacOS/garden", "src", "-n", name, "add", pin],
            text=True,
        )
        print(out)
        assert "ready locally" in out
    time.sleep(1)
    launch("comment", "Comment")
    live = h["canvas"]()
    pixels = show()
    for row in ("Other", "Original", "Other"):
        start = len(read())
        h["open_drawing"](row)
        if row == "Original":
            waitnew(start, "/garden/" + label + "#")
        h["wait"](
            "The saved program is unavailable"
            if row == "Other"
            else "No permission to change this file"
        )
        refusal = log(row + str(start), start)
        if row == "Other":
            assert "/garden/" + label + "#" not in refusal
        h["open_drawing"]("Comment")
        assert h["canvas"]() == live and show() == pixels
        print("kept original", row)
    launch("changed", "Changed")
    live = h["canvas"]()
    pixels = show()
    if variant == "after":
        start = len(read())
        h["open_drawing"]("Cypress Cove")
        waitnew(start, "TRACE before spawn")
    else:
        start = len(read())
    print(garden("src", "drop", H))
    assert garden("src", "status", H).startswith("absent ")
    if variant == "before":
        h["open_drawing"]("Cypress Cove")
    h["wait"]("The saved program is unavailable")
    text = log("drop", start)
    assert "/garden/" + label + "#" not in text
    h["open_drawing"]("Changed")
    assert h["canvas"]() == live and show() == pixels
    print("kept original on drop")
    start = len(read())
    h["open_drawing"]("Cypress Cove")
    h["wait"]("The saved program is unavailable")
    assert "/garden/" + label + "#" not in log("absent", start)
    if run == "p1":
        start = len(read())
        binary = export(valid[0])
        shutil.copyfile(binary, e / "leaf.bin")
        assert "cc-service: build " not in log("export-leaf", start)
        garden("halt")
        log("gap-full")
        boot("retained")
        start = len(read())
        h["open_drawing"]("Original")
        waitnew(start, "/garden/" + label + "#")
        h["wait"]("No permission to change this file")
        text = log("retained", start)
        assert "TRACE authenticated receipt" in text and "cc-service: build " not in text
    print("passed")
finally:
    try:
        garden("halt")
    finally:
        if policy == "persistent":
            disk.unlink()
            temporary.cleanup()
        if console.exists():
            log("last")
