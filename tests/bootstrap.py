#!/usr/bin/env python3
"""G4 4b and 4c. Run after gmake on a Mac. Only the management VM has a compiler."""
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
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

    child = program("child")
    image = child.read_bytes()
    assert image[-140:-132] == b"GRNPRG1\0"
    with (tree / "expected.g").open("w") as f:
        print("const SIZE int =", len(image), file=f)
        for name, data in [("code", image[-132:-100]), ("boot", image[-100:-68]),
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

    def inventory():
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0",
               "gateway=0", "_build/apps/gateway.g.bin")
        listing = garden("binaries")
        garden("halt")
        return listing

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
        assert log.count("endpoint: boot channel absent or already taken") == 2, log
        print("duplex boot transfer and second take refusal passed", flush=True)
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
    finally:
        if (BUILD / (name + ".pid")).exists():
            subprocess.run([BUILD / "garden", "halt", "-n", name], env=env, timeout=30)
        link.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
