#!/usr/bin/env python3
"""Run the boot-slot reader against a disposable store. Requires gmake on macOS."""
from hashlib import sha256
from pathlib import Path
import argparse
import os
import re
import shutil
import subprocess
import tempfile
from check import BUILD, ROOT, build, command, disk_copy, fresh


def exercise(tmp, measure):
    owner = BUILD
    if measure:
        owner = tmp
        subprocess.run(["gmake", "-s", "-f", "Makefile", "-f", "tests/start/retained.mk",
                        "retained-io", "OUT=" + str(tmp)], cwd=ROOT, check=True)
    tree = tmp / "src"
    tree.mkdir()
    shutil.copy(ROOT / "src/prelude.g", tree)
    shutil.copy(ROOT / "tests/fixtures/retained.g", tree)
    images = []
    for name in ("main", "first", "second", "worker"):
        dest = tmp / name
        dest.mkdir()
        source = dest / "main.c"
        with source.open("wb") as out:
            subprocess.run([BUILD / "lang", "build", tree, "retained." + name],
                           cwd=ROOT, stdout=out, check=True)
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, dest],
                       cwd=ROOT, check=True)
        images.append(dest / "app.bin")

    # Change one equal-length diagnostic. Same trailer/P, same message, different B.
    original = images[-1].read_bytes()
    alternate = original.replace(b"worker online", b"worker active")
    assert alternate != original and alternate[-140:] == original[-140:]
    a, b = [sha256(x).hexdigest() for x in (original, alternate)]
    print("worker A", a, "B", b, "unique executable bytes",
          sum(p.stat().st_size for p in images) + len(alternate), flush=True)
    (tmp / "other.bin").write_bytes(alternate)
    build(tmp, "retained")
    init = tmp / "_build/apps/init.bin"
    init.parent.mkdir(parents=True)
    shutil.copyfile(tmp / "retained.bin", init)
    # Bedrock admits only cell binaries on the bare command line. Carry the
    # inline owner bytes after a known cell prefix in this disposable input.
    (tmp / "rock.bin").write_bytes(images[0].read_bytes() + (owner / "bedrock").read_bytes())
    inputs = images + [tmp / "other.bin", tmp / "rock.bin", init]
    disk = tmp / "test.img"
    fresh(disk)
    env = dict(os.environ, GARDEN_BUILD_PORT="0", GARDEN_PROFILE=str(tmp))

    def run(line, *markers, drive=disk):
        cmd = command(tmp, drive, line)
        cmd[2] = owner / "initramfs.cpio"
        p = subprocess.run(cmd, cwd=ROOT, env=env, timeout=60,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        log = p.stdout
        assert p.returncode == 0 and "cc-service:" not in log and all(m in log for m in markers), log
        print(line or "current", *[s for s in log.splitlines() if re.search(
            r"store pages read|cold open|executing worker|bedrock: store:|bedrock: pool: .*first accesses|boot: the root", s)],
            sep="\n", flush=True)
        return log

    def direct(count, *markers, drive=disk):
        names = " ".join("/garden/" + str(p.relative_to(tmp)) for p in inputs[:count] + [init])
        run(f"first={count} -- {names}", *markers, "cell 11: exit 0:", drive=drive)

    def ready(expected, drive=disk):
        log = run("", "retained ready", drive=drive)
        assert re.findall(r"executing worker ([a-f0-9]{64})", log) == [expected, expected], log

    if measure:
        control = tmp / "control.img"
        fresh(control)
        inputs.append(images[0])
        direct(len(inputs), "two choices staged", drive=control)
        inputs.pop()
    direct(len(inputs), "two choices staged")
    ready(a)  # Working cache names B.
    direct(0, "evicted build row", "collected")
    ready(a)
    direct(1, "switched")
    ready(b)
    direct(0, "collected")  # A now survives only via the previous header.
    ready(b)
    failed = tmp / "failed.img"
    disk_copy(disk, failed)
    direct(3, "missing worker trial", drive=failed)
    log = run("", "attempt 1", "attempt 2", "booting good", drive=failed)
    assert log.count("worker absent") == 2 and log.count("retained ready") == 1, log
    assert re.findall(r"executing worker ([a-f0-9]{64})", log) == [b, b], log
    ready(b, failed)
    altered = tmp / "altered.img"
    disk_copy(disk, altered)
    direct(2, "altered", drive=altered)
    log = run("", "binding mismatch", drive=altered)
    assert "executing worker" not in log and "retained ready" not in log
    run("system=previous", "previous build installed in current")
    ready(a)
    print("retained selection recovery passed", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--measure", action="store_true", help="count store pages with a test-only Bedrock")
    with tempfile.TemporaryDirectory() as scratch:
        exercise(Path(scratch), parser.parse_args().measure)
