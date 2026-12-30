"""The cells, Spaces and Memory that a compiler job leaves behind, however it ends.

Run after gmake. Every case boots its own copy of the image. Name cases to run those alone.
"""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
import time

import source
from source import BUILD, MAC, ROOT

sys.path.insert(0, str(ROOT / "tests"))
RUNTIME = runpy.run_path(str(ROOT / "tests/source-runtime.py"))
PROBE = 'fn main = print "job {}\\n"\n'
BOOT = ("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
        "_build/apps/gateway.g.bin", "_build/apps/source.bin")


def spaces(garden):
    """The identity of every Space, with or without a holder."""
    return set(re.findall(r"^space \d+: (\w+),", garden("spaces"), re.M))


def handles(garden):
    """How many capabilities Source and init hold: a result one of them kept would be one more.
    Init's Spaces are not counted, as it opens some to look."""
    cells = garden("cells")
    held = [garden("caps", re.search(rf"^cell (\d+): \S*{name}\b", cells, re.M)[1])
            for name in ("source", "init.bin")]
    return held[0].count("\nslot "), held[1].count(": Memory ")


def settled(garden, before):
    """No compiler cell is left, and the Spaces are those of before once deletion is through."""
    assert not re.search(r"^cell \d+: #compiler\b", garden("cells"), re.M)
    RUNTIME["wait"](lambda: spaces(garden) == before, "the Spaces of before the jobs")


def probe(garden, n):
    """Build a program this store has not seen, or say why it was refused."""
    garden("src", "put", "trial", "probe", stdin=PROBE.format(n))
    return garden("src", "build", "probe.main", "trial").splitlines()[-1]


def begin(garden, tree):
    garden(*BOOT)
    (tree / "probe.g").write_text(PROBE.format(0))
    for n in (1, 2):
        (tree / f"started{n}.g").write_text(PROBE.format(f"started {n}"))
    garden("src", "import", tree)
    garden("src", "open", "main", "trial")


def started(garden, ok):
    """Start two programs by identity, so that init asks Source for each build."""
    held = handles(garden)[0]
    for n in (1, 2):
        code = re.findall(RUNTIME["HASH"], garden("src", "hash", "main", f"started{n}.main"))[1]
        garden("start", code, f"started{n}", ok=ok)
        # Source lets go just after it has answered init, which keeps the program that runs.
        RUNTIME["wait"](lambda: handles(garden)[0] == held, "Source to drop the result")


def repeated(garden, console, build, tree):
    """Jobs that succeed or are refused leave no Space and no cell."""
    begin(garden, tree)
    started(garden, True)
    before, held = spaces(garden), handles(garden)
    assert before, "no Space listed"
    for n in range(1, 14):
        assert Path(probe(garden, n)).stat().st_size
        assert handles(garden) == held, n
    # An answer can arrive before the last lines of the console.
    RUNTIME["wait"](lambda: console.read_bytes().count(b"native: build ") >= 15, "15 jobs on the console")
    assert console.read_bytes().count(b"native: build ") == 15
    # The native runtime subset refuses this aggregate in the compiler itself.
    garden("src", "put", "trial", "sys.runtime", stdin="""fn memset dst view byte, value byte = {
  var pattern = arr 8 byte
  for i in 0..8 { pattern[i] = value }
  for i in 0..dst.len { dst[i] = pattern[i % 8] }
}
""")
    assert "unsupported runtime expression" in garden("src", "runtime", "trial", ok=False)
    assert Path(probe(garden, 14)).stat().st_size
    assert handles(garden) == held
    # A result has a Space in the binary cache until it is collected.
    assert len(spaces(garden) - before) >= 14
    garden("collect")
    settled(garden, before)


# What answers.g is asked for, and what Source says about it.
ANSWERS = {
    "fault": "native compiler failed",  # An answer counts only after a clean exit.
    "silent": "native compiler stopped",
    "words": "source: <" + "w" * 3998 + ">",
    "header": "invalid native reply",
    "zero": "invalid native result",
    "past": "invalid native result",  # Larger than a program can be.
    "long": "invalid native result",  # Larger than its Memory.
    "writer": "invalid native result",  # Something can still write it.
    "shared": "invalid native result",  # Source cannot pass it on to init.
    "junk": "compiler returned the wrong program trailer",
}


def answers(garden, console, build, tree):
    """Source accepts none of these answers and keeps nothing of them."""
    begin(garden, tree)
    started(garden, False)
    before, held = spaces(garden), handles(garden)
    for ask, why in ANSWERS.items():
        garden("src", "put", "trial", "probe", stdin=PROBE.format(ask))
        said = garden("src", "build", "probe.main", "trial", ok=False)
        assert why in said and ("<w" in said) == (ask == "words"), (ask, said)
        assert handles(garden) == held, ask
    # A runtime has checks of its own.
    assert "invalid runtime build" in garden("src", "runtime", "trial", ok=False)
    assert console.read_bytes().count(b"late fault") == 1
    assert handles(garden) == held
    settled(garden, before)


def stuck(garden, console, build, tree):
    """Source ends a compiler that answers but is still running at the deadline."""
    begin(garden, tree)
    before, held = spaces(garden), handles(garden)
    garden("src", "put", "trial", "probe", stdin=PROBE.format("stuck"))
    at = time.monotonic()
    why = garden("src", "build", "probe.main", "trial", ok=False)
    took = time.monotonic() - at
    assert "deadline expired" in why and 115 < took < 140, (took, why)
    assert handles(garden) == held
    settled(garden, before)


def abandoned(garden, console, build, tree):
    """A build whose client has gone is finished, and nothing keeps its result."""
    begin(garden, tree)
    before, held = spaces(garden), handles(garden)
    for n in range(3):
        jobs = console.read_bytes().count(b"native: build ")
        garden("src", "put", "trial", "probe", stdin=PROBE.format(n + 1))
        client = subprocess.Popen(
            [build / "garden", "src", "-n", console.stem, "build", "probe.main", "trial"],
            cwd=build.parent, env=dict(os.environ, GARDEN_PROFILE=str(tree.parent)),
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        RUNTIME["wait"](lambda: console.read_bytes().count(b"native: build ") > jobs, "the compiler")
        client.kill()
        client.wait()
    assert Path(probe(garden, 9)).stat().st_size
    assert handles(garden) == held
    garden("collect")
    settled(garden, before)


def refused(garden, console, build, edit, why):
    """An image whose compiler is not the one its manifest names does not boot."""
    listing = build / "image.list"
    edit(listing)
    with (build / "initramfs.cpio").open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", listing], check=True, stdout=out)
    source.sign(build)
    assert "vzrun exited" in garden(*BOOT, ok=False)
    assert why in console.read_bytes(), console.read_bytes()[-1500:]
    console.with_suffix(".pid").unlink(missing_ok=True)  # Nothing is left to halt.


def altered(garden, console, build, tree):
    def edit(listing):
        file = build / "compiler.bin"
        data = bytearray(file.read_bytes())
        data[len(data) // 2] ^= 1
        file.write_bytes(data)
    refused(garden, console, build, edit, b"compiler differs from boot manifest")


def missing(garden, console, build, tree):
    def edit(listing):
        rows = listing.read_text().splitlines(True)
        kept = [row for row in rows if row.split()[1] != "/compiler"]
        assert len(kept) == len(rows) - 1
        listing.write_text("".join(kept))
    refused(garden, console, build, edit, b"bedrock: /compiler: ")


# The compiler each case boots. "normal" differs from the installed one, so
# its image is packed from a list the last two can edit.
CASES = {repeated: "frozen", abandoned: "frozen", answers: "answers", stuck: "answers", altered: "normal", missing: "normal"}


def run(case):
    at = time.monotonic()
    with source.private_build() as build, tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        source.image(build, MAC, CASES[case])
        with RUNTIME["instance"](Path(tmp), build) as (_, console, garden):
            tree = Path(tmp) / "src"
            source.shutil.copytree(ROOT / "src", tree, ignore=source.shutil.ignore_patterns(".base"))
            case(garden, console, build, tree)
    print(case.__name__, "ok", round(time.monotonic() - at), "s", flush=True)


def main():
    names = {case.__name__: case for case in CASES}
    if set(sys.argv[1:]) - names.keys():
        sys.exit("usage: jobs.py [" + "|".join(names) + "]...")
    source.prepare("guest-frozen")
    with ThreadPoolExecutor(3) as pool:
        for result in [pool.submit(run, names[n]) for n in sys.argv[1:] or names]:
            result.result()


if __name__ == "__main__":
    main()
