"""The retained compiler seed (tools/compiler/package). Run after gmake native-seed.

A seed that is missing, damaged or cannot build this checkout's compiler stops
the build with the reason and leaves the compiler there was. Another seed gives
another first build, and going back to the pinned one gives the same bytes.
With --rebuild also edit the compiler, rebuild it with itself, and undo that.
"""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from batch import SEED, build, image

PIN = Path("tools/compiler/package")
# One instruction for the constant 42, as tests/compiler/selfhost.py does.
MOVZ = ("sys/compiler/arm64.g", "else u32 0xd2800000", "else if n == 42 then u32 0x52800000 else u32 0xd2800000")


def compiler(out, *options, edit=None):
    """batch.main, from the compiler's sources or an edited copy."""
    tree = SEED / "src"
    if edit:
        path, old, new = edit
        tree = out.with_suffix(".src")
        shutil.copytree(SEED / "src", tree)
        text = (tree / path).read_text()
        assert text.count(old) == 1, edit
        (tree / path).write_text(text.replace(old, new))
    build(out, ["batch.main"], *options, tree=tree)
    return out / "batch.main.bin"


def seed(tmp, name, edit):
    """An image with a compiler built from edited sources."""
    return image(tmp / (name + ".cpio"), compiler(tmp / name, edit=edit))


def make(tmp, name, path, digest=None, local=None):
    """Build the compiler with a seed at path, in a directory of its own that
    holds a compiler already. Return gmake's status, its errors and the compiler."""
    work = tmp / ("make-" + name)
    work.mkdir()
    for tool in ("freeze", "vzrun"):
        shutil.copy(SEED / tool, work / tool)
    (work / "batch.bin").write_text("before")
    digest = digest or sha256(path.read_bytes()).hexdigest()
    (work / "package").write_text(f"url=file://{path.resolve()}\nsha256={digest}\n")
    retained = Path(f"_build/deps/compiler-{digest}.cpio")
    assert not retained.exists(), retained
    try:
        if local:
            retained.write_bytes(local)
        run = subprocess.run(["gmake", "--no-print-directory", f"SEED={work}", f"SEED_PIN={work}/package", f"{work}/batch.ok"],
                             capture_output=True, text=True, timeout=300)
        assert (work / "batch.ok").exists() == (run.returncode == 0)
    finally:
        retained.unlink(missing_ok=True)
    return run.returncode, run.stderr, (work / "batch.bin").read_bytes()


def refused(tmp, name, text, path, **kwargs):
    status, error, batch = make(tmp, name, path, **kwargs)
    assert status == 2 and text in error and batch == b"before", (name, status, error)


def unusable(tmp, pinned):
    """No bytes, or not the ones the pin names."""
    data = pinned.read_bytes()
    refused(tmp, "missing", "cannot get the compiler seed " + "0" * 64, tmp / "none", digest="0" * 64)
    refused(tmp, "digest", "expected " + "1" * 64, pinned, digest="1" * 64)
    refused(tmp, "damaged", "is not the seed", pinned, digest="2" * 64, local=data[:-1] + b"!")


def foundation(tmp):
    """The seed's Bedrock refuses a compiler built for another runtime page."""
    data = bytearray((SEED / "batch.bin").read_bytes())
    data[24] ^= 1  # SYS_BINARY_RUNTIME, cell/sys.h
    (tmp / "runtime.bin").write_bytes(data)
    refused(tmp, "foundation", "runtime digest", image(tmp / "runtime.cpio", tmp / "runtime.bin"))


def protocol(tmp):
    path = seed(tmp, "greets", ("batch.g", 'try send tx (copy "R")', 'try send tx (copy "S")'))
    refused(tmp, "protocol", "speaks another protocol", path)


def language(tmp):
    """A seed from before a word that the compiler's sources use."""
    path = seed(tmp, "older", ("sys/compiler/lex.g", '"while"', '"whilst"'))
    refused(tmp, "language", "batch.main: E0", path)


def rollback(tmp, pinned):
    want = (SEED / "batch.bin").read_bytes()
    status, error, other = make(tmp, "other", seed(tmp, "movz", MOVZ))
    assert status == 0 and other not in (want, b"before"), error
    path = tmp / "pinned.cpio"
    path.write_bytes(pinned.read_bytes() + bytes(512))  # its own digest, and the same files
    status, error, back = make(tmp, "back", path)
    assert status == 0 and back == want, error


def rebuild(tmp):
    """Three generations of an edit and two of its removal."""
    chain, options = [], ()
    for i, edit in enumerate((None, MOVZ, MOVZ, MOVZ, None, None)):
        path = compiler(tmp / f"stage{i}", *options, edit=edit)
        chain.append(path.read_bytes())
        options = ("--image", image(tmp / f"stage{i}.cpio", path))
    stock, first, second, third, undone, restored = chain
    assert first != second == third and undone != stock == restored
    print("an edited compiler repeats from its second build, and undoing the edit gives the first bytes")


def main():
    assert (SEED / "seed.ok").exists(), "run gmake native-seed"
    digest = next(line[7:] for line in PIN.read_text().splitlines() if line.startswith("sha256="))
    pinned = Path(f"_build/deps/compiler-{digest}.cpio")
    with tempfile.TemporaryDirectory(prefix="seed-", dir="_build/native") as path, ThreadPoolExecutor(4) as pool:
        tmp = Path(path)
        checks = [pool.submit(unusable, tmp, pinned), pool.submit(rollback, tmp, pinned),
                  *(pool.submit(f, tmp) for f in (foundation, protocol, language))]
        if "--rebuild" in sys.argv[1:]:
            checks.append(pool.submit(rebuild, tmp))
        for check in checks:
            check.result()
    print("a missing, damaged, unstartable, older and differently spoken seed each stop the build; the pinned one gives the same bytes again")


if __name__ == "__main__":
    main()
