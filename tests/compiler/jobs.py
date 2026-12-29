"""The cells and Spaces that a compiler job leaves behind, however it ends.

Run after gmake. Every case boots its own copy of the image. Name cases to run those alone.
"""
from concurrent.futures import ThreadPoolExecutor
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
    garden("src", "import", tree)
    garden("src", "open", "main", "trial")


def repeated(garden, console, build, tree):
    """Jobs that succeed or are refused leave no Space and no cell."""
    begin(garden, tree)
    before = spaces(garden)
    assert before, "no Space listed"
    for n in range(1, 14):
        assert Path(probe(garden, n)).stat().st_size
    assert console.read_bytes().count(b"native: build ") == 13
    # The native runtime subset refuses this aggregate in the compiler itself.
    garden("src", "put", "trial", "sys.runtime", stdin="""fn memset dst view byte, value byte = {
  var pattern = arr 8 byte
  for i in 0..8 { pattern[i] = value }
  for i in 0..dst.len { dst[i] = pattern[i % 8] }
}
""")
    assert "unsupported runtime expression" in garden("src", "runtime", "trial", ok=False)
    assert Path(probe(garden, 14)).stat().st_size
    # A result has a Space in the binary cache until it is collected.
    assert len(spaces(garden) - before) >= 14
    garden("collect")
    settled(garden, before)


def late_fault(garden, console, build, tree):
    """An answer counts only after a clean exit."""
    begin(garden, tree)
    before = spaces(garden)
    for _ in range(2):
        why = garden("src", "build", "probe.main", ok=False)
        assert "native compiler failed" in why and "an answer" not in why, why
    # The fixture says this only once its answer is sent.
    assert console.read_bytes().count(b"late fault") == 2
    settled(garden, before)


def writer(garden, console, build, tree):
    """An answer counts only once nothing can write it, and a clean exit does not show that."""
    begin(garden, tree)
    before = spaces(garden)
    for _ in range(5):
        why = garden("src", "build", "probe.main", ok=False)
        assert "invalid native result" in why, why
    assert console.read_bytes().count(b"writer kept") == 5
    settled(garden, before)


def stuck(garden, console, build, tree):
    """Source ends a compiler that is still running at the deadline."""
    begin(garden, tree)
    before = spaces(garden)
    at = time.monotonic()
    why = garden("src", "build", "probe.main", ok=False)
    took = time.monotonic() - at
    assert "deadline expired" in why and 115 < took < 140, (took, why)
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
CASES = {repeated: "frozen", late_fault: "late_fault", writer: "writer", stuck: "stuck", altered: "normal", missing: "normal"}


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
