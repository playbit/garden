#!/usr/bin/env python3
"""G4 offline boot and recovery. Run after gmake on a Mac. Only the management VM has a compiler."""
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

BUILD = Path("_build")
FIXTURE = Path("tests/fixtures/bootstrap")


def build(tmp):
    tree = tmp / "src"
    shutil.copytree("src", tree)
    shutil.copy("tests/fixtures/g4/child.g", tree)
    for path in FIXTURE.glob("*.g"):
        shutil.copy(path, tree)

    def program(name):
        source = tmp / (name + ".c")
        with source.open("wb") as out:
            subprocess.run([BUILD / "lang", "build", tree, name + ".main"], stdout=out, check=True)
        dest = tmp / name
        dest.mkdir()
        if name in ("known", "first"):
            subprocess.run(["sh", "-ec", """
                . ./_build/app.env
                $APP_CC -c "$3" -o "$1/probe.o"
                $APP_CC -c "$2" -o "$1/main.o"
                $APP_LD -Wl,--wrap="$4" $APP_OBJS "$1/probe.o" "$1/main.o" -o "$1/app.elf"
                $APP_OBJCOPY -O binary "$1/app.elf" "$1/app.bin"
            """, name, dest, source,
                FIXTURE / ("refuse.c" if name == "known" else "copies.c"),
                "cell_kv_get_inline_snapshot" if name == "known" else "cell_mem_copy"], check=True)
        else:
            subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, dest], check=True)
        image = dest / "app.bin"
        assert image.stat().st_size <= 1 << 20 and image.read_bytes()[4:8] == bytes(4)
        return image

    (tree / "reader.g").write_text("fn main input rchan int = drop input\n")
    reader = program("reader").read_bytes()[-100:-68]
    child = program("child")
    image = child.read_bytes()
    assert image[-140:-132] == b"GRNPRG4\0"
    assert reader != image[-100:-68]
    with (tree / "expected.g").open("w") as f:
        print("const SIZE int =", len(image), file=f)
        for name, data in [("reader", reader), ("code", image[-132:-100]), ("boot", image[-100:-68]),
                           ("digest", sha256(image).digest())]:
            print(f'const {name.upper()} str = "{data.hex()}"', file=f)
            print(f"fn {name} -> arr 32 byte = try decode arr 32 byte (encode (binary {name.upper()}))", file=f)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                    FIXTURE / "install.c", tmp], check=True)
    return child, program("pair"), program("known"), program("first"), tmp / "app.bin"


def exercise(tmp):
    child, pair, known, first, install = build(tmp)
    name = "cache" + uuid.uuid4().hex[:8]
    disk = tmp / "disk.img"
    link = BUILD / (name + ".store.img")
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    env = dict(os.environ, GARDEN_PROFILE=str(tmp))

    def run(*args):
        p = subprocess.run(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=180)
        assert p.returncode == 0, p.stdout
        return p.stdout

    def garden(op, *args):
        return run(BUILD / "garden", op, "-n", name, *args)

    def manage():
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")

    def offline():
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0",
               "gateway=0", "_build/apps/gateway.g.bin")

    def inventory():
        offline()
        listing = garden("binaries")
        garden("halt")
        return listing

    def entries(listing):
        return set(re.findall(r"binary ([0-9a-f]{64}): (\d+) bytes", listing))

    # Preserve the two path-derived identities even for the direct fixture.
    share = tmp / "share"
    init = share / "_build/apps/init.bin"
    init.parent.mkdir(parents=True)

    def boot(line):
        return run(BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                   "console=hvc0 share=garden driver_async_probe=virtio-pci " + line,
                   "2048", "4", "share=" + str(share), "disk=" + str(disk))

    def direct(first, extra=None):
        shutil.copyfile(first, init)
        line = "first=0 -- /garden/_build/apps/init.bin"
        if extra:
            shutil.copyfile(extra, share / "first.bin")
            line = "first=1 -- /garden/first.bin /garden/_build/apps/init.bin"
        log = boot(line)
        assert "cell 11: exit 0:" in log and "cc-service:" not in log, log
        return log

    link.symlink_to(disk)
    try:
        manage()
        short = tmp / "short"
        short.write_bytes(b"short")
        for path in (child, short):
            assert sha256(path.read_bytes()).hexdigest() in garden("push", path)
        before = garden("binaries")
        garden("halt")
        env["GARDEN_BUILD_PORT"] = "0"
        shutil.copyfile(pair, share / "pair.bin")
        log = boot("-- /garden/pair.bin /garden/pair.bin")
        assert log.count("boot pair received 42 and collected sender") == 2, log
        assert log.count(": exit 0:") >= 2, log
        print("duplex boot transfer passed", flush=True)
        log = direct(known)
        assert not re.search(r"store: [1-9]\d* commits", log), log
        assert f"checked known image {child.stat().st_size}" in log, log
        print("known image", child.stat().st_size, "bytes, refusals passed", flush=True)
        del env["GARDEN_BUILD_PORT"]
        manage()
        assert garden("binaries") == before

        tree = tmp / "system"
        shutil.copytree(FIXTURE / "staged", tree)
        shutil.copy("tests/fixtures/g4/child.g", tree)
        (tree / "std/text").mkdir(parents=True)
        shutil.copy("src/std/cell.g", tree / "std")
        shutil.copy("src/std/text/inter.g", tree / "std/text")
        source = sha256((BUILD / "apps/source.bin").read_bytes()).hexdigest()
        bedrock = sha256((BUILD / "bedrock").read_bytes()).hexdigest()
        (tree / "platform.g").write_text(
            f'const BEDROCK str = "{bedrock}"\nconst SOURCE str = "{source}"\n')
        garden("src", "import", tree)
        root, code = re.findall(r"[0-9a-f]{64}", garden("src", "hash", "main", "system.main"))
        stage = garden("stage", root)
        assert f"trial: root {root}" in stage, stage
        digest = re.search(rf"G root code and binary: {code} ([0-9a-f]{{64}})", stage)[1]
        garden("halt")
        env["GARDEN_BUILD_PORT"] = "0"
        # Without a toolchain, binaries are listed by byte digest.
        before = inventory()
        size = re.search(rf"binary {digest}: (\d+) bytes", before)[1]
        assert f"binary {source}:" in before
        log = direct(install, first)
        assert "installed trial" in log, log
        print("inline", first.stat().st_size, "bytes, staged", code, digest, flush=True)
        for _ in range(3):
            log = garden("boot", "console=1", "cells=12", "network=0", "buildport=0", "system=" + root)
            assert f"the root {root} in slot trial" in log and f"G root code {code}, binary {digest}" in log, log
            assert f"init.bin, {first.stat().st_size} bytes" in log and "from slot trial" in log, log
            assert "cc-service:" not in log and "cell 11: exit 0:" in log, log
            assert not re.search(r"store: [1-9]\d* commits", log), log
            assert f"installed 3 entries, root {size} bytes" in log, log
            assert f"#system, {size} bytes" in log and "source: the source graph" not in log, log
            assert "asset and child 7 passed" in log and "offline system exited" in log, log
            assert "shared root object" in log and "holds 2 -> 3" in log, log
            assert "exits owed to init" not in log, log
            assert "worker incarnation 2058 " in log, log
            assert "late result 237 once" in log, log
            copies = []
            for op, count in re.findall(r"copy ([+=])(\d+)", log):
                if op == "=":
                    copies.append(0)
                copies[-1] += int(count)
            assert len(copies) == 3 and copies[-1] == int(size), log
            assert (BUILD / "apps/source.bin").stat().st_size in copies[:2], log
            print("Memory uploads in bytes", copies, flush=True)
            for line in log.splitlines():
                if line.startswith(("installed 3 entries", "shared root object", "worker incarnation",
                                    "2048 workers", "late result", "offline system")):
                    print(line, flush=True)
        assert inventory() == before

        # Production staging chooses the pinned G first cell for the new
        # handshake. Carry the populated cache and C heap through every boot.
        assert "seeded heap" in direct(install)
        bootstrap = BUILD / "apps/bootstrap.g.bin"
        first_hash = sha256(bootstrap.read_bytes()).hexdigest()
        assert first_hash in before, before  # both roots use the offline protocol
        length = bootstrap.stat().st_size
        assert length <= 1 << 20 and bootstrap.read_bytes()[4:8] == bytes(4)
        print("G bootstrap", length, "bytes", first_hash, flush=True)
        for path in (FIXTURE / "offline").glob("*.g"):
            shutil.copy(path, tree)

        def stage():
            del env["GARDEN_BUILD_PORT"]
            manage()
            garden("src", "import", tree)
            digest, code = re.findall(r"[0-9a-f]{64}", garden("src", "hash", "main", "system.main"))
            trial = garden("stage", digest)
            assert f"trial: root {digest}, attempts 0" in trial and code in trial, trial
            assert f"bedrock {bedrock}," in trial and f"init {first_hash}, {length} bytes" in trial, trial
            print(trial, end="", flush=True)
            garden("halt")
            env["GARDEN_BUILD_PORT"] = "0"
            return digest

        def activate(digest):
            offline()
            ack = garden("activate", digest)
            assert f"committed {digest} to current for restart" in ack, ack
            pid = BUILD / (name + ".pid")
            console = BUILD / (name + ".console")
            until = time.monotonic() + 45
            while pid.exists():
                try:
                    os.kill(int(pid.read_text()), 0)
                except (FileNotFoundError, ProcessLookupError):
                    break
                assert time.monotonic() < until, console.read_text()[-3000:]
                time.sleep(.05)
            log = console.read_text(errors="replace")
            return log[log.rindex("this is Bedrock", 0, log.index(f"the root {digest} in slot current")):]

        def check(log, *visits):
            assert f"this is Bedrock {bedrock}" in log, log
            assert not any(x in log for x in ("cc-service:", "source: the source graph",
                                              "gateway:", "home: on screen", "compositor:")), log
            assert re.findall(r"offline: visit (\d+)", log) == list(map(str, visits)), log
            assert log.count("offline: child 7") == len(visits), log
            assert log.count("bootstrap: G root ready") == 1 and "cell 11: exit 0:" in log, log
            print("\n".join(line for line in log.splitlines() if any(x in line for x in
                  ("the root ", "offline:", "bootstrap:", "stale binding", "refused commit"))), flush=True)

        def verify(current, attempts, current_init=first_hash):
            offline()
            roots = garden("roots")
            assert f"current: root {current}, attempts {attempts}" in roots, roots
            assert f"good: root {good}, attempts 0" in roots, roots
            assert f"init {current_init}," in roots.split("good:")[0], roots
            assert f"init {first_hash}," in roots.split("good:")[1].split("trial:")[0], roots
            assert garden("binaries") == cached
            garden("halt")
            assert "checked heap" in direct(install)
            assert f"checked known image {child.stat().st_size}" in direct(known)

        good = stage()
        cached = inventory()
        # A new stage can change pins. Compare byte identities across
        # stages and require the exact full listing across offline boots.
        assert entries(before) <= entries(cached), (before, cached)
        assert (first_hash, str(length)) in entries(cached), cached
        log = garden("boot", "console=1", "network=0", "buildport=0", "system=" + good)
        check(log, 1)
        assert "chosen by system=" in log and "copied to good" not in log, log
        offline()
        assert "good: empty" in garden("roots")
        garden("halt")
        log = activate(good)
        check(log, 2)
        assert log.count("current copied to good") == 1, log
        refused = boot("system=previous")
        assert "no retained build" in refused and "offline: visit" not in refused, refused
        verify(good, 0)

        # Same source and programs, a different inline first cell. Only
        # the disposable trial gets this relink. The real commit is refused.
        subprocess.run(["sh", "-ec", """
            . ./_build/app.env
            $APP_CC -c "$2/confirm.c" -o "$1/confirm.o"
            $APP_LD -Wl,--wrap=hcall_flags,--wrap=cell_space_read $APP_OBJS "$1/confirm.o" \
                _build/obj/apps/bootstrap.g.o -o "$1/refused.elf"
            $APP_OBJCOPY -O binary "$1/refused.elf" "$1/refused.bin"
        """, "refused", tmp, FIXTURE], check=True)
        refused = tmp / "refused.bin"
        rebuilt = sha256(refused.read_bytes()).hexdigest()
        assert rebuilt != first_hash
        print("refusal fixture", refused.stat().st_size, rebuilt, flush=True)
        assert "installed trial" in direct(install, refused)
        log = activate(good)
        check(log, 3, 4, 5)
        assert log.count("stale binding") == log.count("refused commit") == 1, log
        assert log.count("bootstrap: confirmation failed") == 2, log
        assert "booted 2 times and not declared good: booting good" in log, log
        assert f"the root {good} in slot good" in log and "copied to good" not in log, log
        verify(good, 2, rebuilt)

        # Exit zero before replying. Completion alone cannot confirm.
        program = tree / "system.g"
        program.write_text("persist failures int\n\n" + program.read_text().replace(
            "  try send boot.ready 1", """  failures = failures + 1
  commit failures
  if failures <= 2 then exit 0
  try send boot.ready 1"""))
        failed = stage()
        assert failed != good
        previous, cached = cached, inventory()
        assert entries(previous) <= entries(cached), (previous, cached)
        log = activate(failed)
        check(log, 6, 7, 8)
        assert log.count("bootstrap: no readiness") == 2 and "copied to good" not in log, log
        for marker in (f"{failed} in slot current, attempt 1", f"{failed} in slot current, attempt 2",
                       "booted 2 times and not declared good: booting good", f"{good} in slot good"):
            assert marker in log, log
            log = log.split(marker, 1)[1]
        verify(failed, 2)

        # Displace trial so only current still has the failed source.
        # On its third run it sends readiness. Even this cannot promote it.
        del env["GARDEN_BUILD_PORT"]
        manage()
        assert f"trial: root {good}" in garden("stage", good)
        garden("halt")
        env["GARDEN_BUILD_PORT"] = "0"
        cached = inventory()
        log = garden("boot", "console=1", "network=0", "buildport=0", "system=" + failed)
        check(log, 9)
        assert f"{failed} in slot current, chosen by system=" in log, log
        assert "copied to good" not in log, log
        verify(failed, 2)
    finally:
        if (BUILD / (name + ".pid")).exists():
            subprocess.run([BUILD / "garden", "halt", "-n", name], env=env, timeout=30)
        link.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
