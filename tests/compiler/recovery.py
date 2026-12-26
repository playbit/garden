"""Two installed foundations, each with its own first cell, toolchain and root."""

from pathlib import Path
import re
import subprocess
import tempfile

import entry
import foundation as f
import linker
import source
import test

D = f.DIR
BEDROCK = Path("_build/bedrock")
SEED = D / "builder.bin"


def image(name, a, b, loader=BEDROCK):
    args = ["python3", "tools/foundation-image.py", D / (name + ".cpio"), "--loader", loader]
    for flag, bundle in (("--install", a), ("--candidate", b)):
        if bundle:
            bedrock, seed, assets = bundle
            args.extend([flag, bedrock, "_build/cell-launcher", D / "pair.bin", seed, assets])
    subprocess.run(args, check=True)


def prepare():
    # Produce control binaries before installation. The guest receives the
    # requests and expected digests only, and must build the executables.
    profile = entry.inputs(test.BUILD)
    tree = D / "src"
    system = tree / "system.g"
    original = system.read_text()

    def reference(peer):
        for version in ("before", "edited"):
            system.write_text(original.replace("before", version))
            request = entry.application(tree, "system.main", profile)
            program = test.exchange(peer, request, linker.PROGRAM_MAX)
            job = D / version
            job.write_bytes(source.digest(program) + request)
            subprocess.run(["python3", "tools/system-assets.py", D / (version + ".assets"),
                            "/dev/null", job], check=True)
        bad = entry.application(tree, "broken.main", profile)
        (D / "broken.bin").write_bytes(test.exchange(peer, bad, linker.PROGRAM_MAX))

    try:
        test.session(reference, parent="_build/tests/compiler/scan.g.bin")
    finally:
        system.write_text(original)
    images()


def images():
    a = BEDROCK, SEED, D / "before.assets"
    b = D / "candidate", SEED, D / "edited.assets"
    assert BEDROCK.read_bytes() != b[0].read_bytes()
    wrong = D / "wrong"
    wrong.write_bytes((D / "before").read_bytes()[:32] + (D / "edited").read_bytes()[32:])
    subprocess.run(["python3", "tools/system-assets.py", D / "wrong.assets",
                    "/dev/null", wrong], check=True)
    image("wrong", None, (b[0], SEED, D / "wrong.assets"))
    image("pairs", a, b)
    image("offline", None, None)
    image("bad-compiler", a, (BEDROCK, D / "broken.bin", b[2]))
    image("bad-bedrock", a, (D / "refusal", D / "broken.bin", b[2]))
    invalid = D / "invalid"
    invalid.write_bytes(b"not an ELF" + BEDROCK.read_bytes()[-16:])
    image("no-exec", None, (invalid, SEED, b[2]))
    invalid.write_bytes(BEDROCK.read_bytes()[:-8] + bytes(8))
    image("incompatible", (invalid, SEED, a[2]), (invalid, SEED, b[2]))
    image("cut-stage", None, b, D / "cut")
    image("cut-return", None, None, D / "cut")
    image("cut-confirm", None, (D / "cut", SEED, b[2]))


def field(log, name):
    values = re.findall(r"foundation: " + name + r" ([0-9a-f]{64})", log)
    assert len(values) == 1, (name, values)
    return values[0]


def new_disk(path):
    with path.open("xb") as output:
        output.truncate(256 << 20)
    return path


def check(disk):
    def boot(name, choice="boot"):
        log = f.boot(disk, name, "foundation=" + choice)
        assert "cc-service:" not in log
        return log

    def ready(log, version, visit, expected):
        assert field(log, "running") == expected
        assert f"system: {version} visit {visit}\n" in log
        assert f"pair ready {visit}\n" in log
        assert "cell 11: exit 0:" in log and ": fault:" not in log

    denied = boot("pairs", "install store=/dev/vda")
    assert "foundation: unexpected store" in denied
    with disk.open("rb") as raw:
        blank = bytes(1 << 20)
        assert all(chunk == blank for chunk in iter(lambda: raw.read(len(blank)), b""))
    assert "foundation: cannot install" in boot("incompatible", "install")
    install = boot("pairs", "install")
    a = field(install, "default")
    b = field(install, "candidate")
    assert a != b
    ready(install, "before", 1, a)
    ticket = field(install, "approval")
    # Same executables, different installation. Then an actual compiler
    # success that produces bytes other than the approved root.
    other = new_disk(disk.with_name("other.img"))
    fresh = f.boot(other, "pairs", "foundation=install")
    assert field(fresh, "approval") != ticket
    ready(f.boot(other, "pairs", "foundation=" + ticket), "before", 2, a)
    review = f.boot(other, "wrong", "foundation=boot")
    wrong = field(review, "approval")
    refused = f.boot(other, "wrong", "foundation=" + wrong)
    assert field(refused, "trial") == field(review, "candidate")
    assert "cell 11: fault:" in refused and "system: " not in refused
    assert "foundation: confirmed" not in refused
    ready(f.boot(other, "offline", "foundation=" + wrong), "before", 4, a)
    review = f.boot(other, "no-exec", "foundation=boot")
    once = "foundation=" + field(review, "approval")
    failed = f.boot(other, "no-exec", once)
    assert "cannot execute selected Bedrock" in failed and "bedrock: cell " not in failed
    ready(f.boot(other, "offline", once), "before", 6, a)
    # Each file needs the final EOF probe. Four need more space than
    # this disk can reserve. Neither partial writes nor the approval
    # may survive as an armed trial.
    with tempfile.TemporaryDirectory(dir=D) as tmp:
        huge = Path(tmp) / "large"
        with huge.open("xb") as output:
            output.truncate((64 << 20) - 1)
        name = str((Path(tmp) / "full").resolve())
        subprocess.run(["python3", "tools/foundation-image.py", name + ".cpio",
                        "--loader", BEDROCK, "--candidate", BEDROCK, *([huge] * 4)], check=True)
        review = f.boot(other, name, "foundation=boot")
        once = "foundation=" + field(review, "approval")
        full = f.boot(other, name, once)
        assert "cannot reserve entire bank" in full
        ready(full, "before", 8, a)
        again = f.boot(other, name, once)
        assert "cannot reserve entire bank" not in again
        ready(again, "before", 9, a)

    # Replacing the inactive build invalidates the review.
    missing = boot("incompatible", ticket)
    assert "foundation: candidate" not in missing
    ready(missing, "before", 2, a)
    assert "foundation: trial" not in missing
    review = boot("bad-bedrock", ticket)
    ready(review, "before", 3, a)
    assert "foundation: trial" not in review
    for name, visit in (("bad-bedrock", 4), ("bad-compiler", 6)):
        once = field(review, "approval")
        trial = boot(name, once)
        assert field(trial, "trial") == field(review, "candidate")
        assert "foundation: confirmed" not in trial
        if name == "bad-bedrock":
            assert "trial failure before first cell" in trial and "bedrock: cell " not in trial
        else:
            assert "exit 42:" in trial
        # The image, disk and command line are identical on the reset.
        recovery = boot(name, once)
        assert field(recovery, "default") == a
        ready(recovery, "before", visit, a)
        review = boot("bad-compiler" if visit == 4 else "pairs")
        ready(review, "before", visit + 1, a)

    # Cut after consuming the approval and at both barriers of the
    # transaction replacing the bank. No restart may replay the trial.
    retained = field(review, "replacing")
    for cut in (2, 3, 4):
        once = field(review, "approval")
        log = boot("cut-stage", once + f" cut={cut}")
        assert "cut at store barrier" in log and "foundation: trial" not in log
        review = boot("pairs", once)
        assert field(review, "default") == a and "foundation: trial" not in review
        if cut < 4:
            assert field(review, "replacing") == retained
        else:
            assert field(review, "retained") == b
        ready(review, "before", 6 + cut, a)

    review = boot("cut-confirm")
    ready(review, "before", 11, a)
    once = field(review, "approval")
    log = boot("cut-confirm", once)
    assert "cut at store barrier" in log and "pair ready 12" in log
    assert "foundation: confirmed" not in log
    # The root's own commit survives a missing foundation confirmation.
    review = boot("pairs")
    ready(review, "before", 13, a)
    for old, new, version, visit in ((a, b, "edited", 14), (b, a, "before", 17)):
        once = field(review, "approval")
        if old == b:
            cut = boot("cut-return", once + " cut=2")
            assert "cut at store barrier" in cut and "foundation: trial" not in cut
            review = boot("offline", once)
            ready(review, "edited", 16, b)
            once = field(review, "approval")
        trial = boot("pairs" if old == a else "offline", once)
        assert field(trial, "default") == old
        ready(trial, version, visit, new)
        assert field(trial, "confirmed") == new
        review = boot("offline", once)
        assert field(review, "default") == new and "foundation: trial" not in review
        ready(review, version, visit + 1, new)


if __name__ == "__main__":
    f.prepare()
    prepare()
    with tempfile.TemporaryDirectory(dir=D) as tmp:
        check(new_disk(Path(tmp) / "disk.img"))
    print("Recovered after both failures, confirmed B, returned to A with committed visits intact")
