#!/usr/bin/env python3
"""Build a disposable arm64 virt disk. Only the preparation VM sees the compiler."""

import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
import zlib
from hashlib import sha256
from pathlib import Path
from struct import pack
from typing import NamedTuple

BUILD = Path("_build").resolve()
LINUX = BUILD / "linux-virt"
FW = Path("/opt/homebrew/share/qemu")
M = 1 << 20
ESP = 3 * M
STORE = 256 * M  # OSTORE_DEVICE_MIN pages of 4 KiB.
START = M + ESP
END = START + STORE
FALLBACK = "EFI/BOOT/BOOTAA64.EFI"
TRIAL = "EFI/GARDEN/B.EFI"
HASH = r"[0-9a-f]{64}"


class Selection(NamedTuple):
    bedrock: str
    init: str
    root: str
    code: str
    binary: str


def digest(file):
    h = sha256()
    with file.open("rb") as src:
        while data := src.read(M):
            h.update(data)
    return h.hexdigest()


def select(tmp, store, revision, visit):
    """Change a stopped store only through Garden's ordinary CLI."""
    name = "disk" + uuid.uuid4().hex[:8]
    assert not any(BUILD.glob(name + ".*")), name
    pid = BUILD / (name + ".pid")
    env = dict(os.environ, GARDEN_PROFILE=str(tmp))
    env.pop("GARDEN_BUILD_PORT", None)

    def running():
        try:
            os.kill(int(pid.read_text()), 0)
            return True
        except (FileNotFoundError, ProcessLookupError):
            return False

    def garden(op, *args, stdin=None):
        p = subprocess.run(
            [BUILD / "garden", op, "-n", name, *args],
            env=env,
            input=stdin,
            text=True,
            capture_output=True,
            timeout=210,
            check=False,
        )
        if p.returncode:
            raise RuntimeError(p.stdout + p.stderr)
        return p.stdout + p.stderr

    tree = tmp / "src"
    bedrock = digest(BUILD / "bedrock")
    init = digest(BUILD / "apps/bootstrap.g.bin")
    link = BUILD / (name + ".store.img")
    link.symlink_to(store)
    try:
        offline = ["offscreen=1", "service=0", "network=0", "gateway=0"]
        garden("boot", *offline, "source=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        try:
            if revision == 1:
                (tree / "std").mkdir(parents=True)
                shutil.copy("src/std/cell.g", tree / "std")
                shutil.copy("src/prelude.g", tree)
                (tree / "system.g").write_text(
                    """type Startup = rec ready wchan int
persist visits int

fn revision -> int = 1

fn main boot Startup = {
  bedrock "DIGEST"
  visits = visits + 1
  commit visits
  print "disk root " (revision ()) " visit " visits "\\n"
  try send boot.ready 1
}
""".replace("DIGEST", bedrock)
                )
                garden("src", "import", tree)
            else:
                garden("src", "open", "main", "edit")
                garden("src", "put", "edit", "system", stdin="fn revision -> int = 2\n")
                garden("src", "commit", "edit", "Second root")
            root, code = re.findall(HASH, garden("src", "hash", "main", "system.main"))
            staged = garden("stage", root)
            print(staged, flush=True)
            assert f"trial: root {root}" in staged and f"bedrock {bedrock}," in staged
            assert f"init {init}," in staged
            binary = re.search(rf"G root code and binary: {code} ({HASH})", staged)[1]
        finally:
            garden("halt")

        env["GARDEN_BUILD_PORT"] = "0"
        garden("boot", *offline, "buildport=0", "_build/apps/gateway.g.bin")
        try:
            receipt = garden("activate", root)
            assert f"committed {root} to current" in receipt, receipt
            deadline = time.monotonic() + 60
            while running():
                assert time.monotonic() < deadline, "activation timeout"
                time.sleep(0.05)
            log = (BUILD / (name + ".console")).read_text(errors="replace")
            assert f"disk root {revision} visit {visit}" in log and "current copied to good" in log, log[
                -2300:
            ]
        except BaseException:
            if running():
                garden("halt")
            raise
    finally:
        if link.is_symlink() and link.readlink() == store:
            link.unlink()
        # Repository VMs keep their endpoints in _build even with a private
        # profile. Activation powers off without the CLI removing its PID.
        if not running():
            for suffix in (".pid", ".pid.lock", ".sock", ".peer.sock", ".vault", ".console"):
                (BUILD / (name + suffix)).unlink(missing_ok=True)
    assert store.stat().st_size == STORE
    return Selection(bedrock, init, root, code, binary)


def fat(image, offset, source, path):
    """One ordinary file in a prebuilt FAT16 volume, prepared with host mtools."""

    def run(cmd, *args):
        subprocess.run([cmd, "-i", image, *args], check=True)

    with image.open("xb") as f:
        f.truncate(ESP)
    run("mformat", "-c", "1", "-H", str(offset // 512), "::")
    if path.startswith("EFI/"):
        run("mmd", "::/EFI", "::/" + path.rsplit("/", 1)[0])
    run("mcopy", source, "::/" + path)
    assert subprocess.check_output(["mtype", "-i", image, "::/" + path]) == source.read_bytes()


def disk_image(disk, store, ids, a, b):
    # Fixed 512-byte sectors, one MiB clear at each end for GPT and alignment.
    sectors = (END + ESP + M) // 512
    mbr = bytearray(512)
    mbr[446:462] = pack("<B3sB3sII", 0, b"\0\2\0", 0xEE, b"\xff" * 3, 1, sectors - 1)
    mbr[510:] = b"\x55\xaa"
    entries = bytearray(128 * 128)
    esp = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
    raw = "0fc63daf-8483-4772-8e79-3d69d8477de4"
    for i, (kind, start, end, name) in enumerate(
        [(esp, M, START, "B"), (raw, START, END, "Garden"), (esp, END, END + ESP, "A")]
    ):
        entries[i * 128 : (i + 1) * 128] = pack(
            "<16s16sQQQ72s",
            uuid.UUID(kind).bytes_le,
            ids[i].bytes_le,
            start // 512,
            end // 512 - 1,
            0,
            name.encode("utf-16-le"),
        )
    guid = uuid.uuid4().bytes_le

    def header(this, other, table):
        h = bytearray(
            pack(
                "<8sIIIIQQQQ16sQIII",
                b"EFI PART",
                65536,
                92,
                0,
                0,
                this,
                other,
                34,
                sectors - 34,
                guid,
                table,
                128,
                128,
                zlib.crc32(entries),
            )
        )
        h[16:20] = pack("<I", zlib.crc32(h))
        return h.ljust(512, b"\0")

    with disk.open("xb") as f:
        f.truncate(sectors * 512)
        f.write(mbr)
        f.write(header(1, sectors - 1, 2))
        f.write(entries)
        f.seek(M)
        for file in (b, store, a):
            with file.open("rb") as src:
                shutil.copyfileobj(src, f)
        f.seek((sectors - 33) * 512)
        f.write(entries)
        f.write(header(sectors - 1, 1, sectors - 33))


def run(tmp, disk, flash, label, stall=False):
    log = tmp.parent / (label + ".log")
    args = [
        "qemu-system-aarch64",
        "-machine",
        "virt,accel=tcg,gic-version=3,acpi=off",
        "-cpu",
        "max",
        "-smp",
        "2",
        "-m",
        "512",
        "-no-reboot",
        "-display",
        "none",
        "-monitor",
        "none",
        "-nic",
        "none",
        "-serial",
        "stdio",
        "-device",
        "virtio-rng-pci",
        "-drive",
        f"if=virtio,format=raw,file={disk}",
    ]
    code = FW / "edk2-aarch64-code.fd"
    if flash is None:
        args += ["-bios", code]
    else:
        args += [
            "-drive",
            f"if=pflash,unit=0,readonly=on,format=raw,file={code}",
            "-drive",
            f"if=pflash,unit=1,format=raw,file={flash}",
        ]
    print(label, flush=True)
    with log.open("xb") as output:
        try:
            subprocess.run(
                args,
                stdin=subprocess.DEVNULL,
                stdout=output,
                stderr=subprocess.STDOUT,
                check=True,
                timeout=45 if stall else 90,
            )
        except subprocess.TimeoutExpired:
            if not stall:
                raise
        else:
            assert not stall, "candidate did not stall"
    return log.read_text(errors="replace")


def arm(tmp, ids, label, fault):
    """Set up private pflash in the EDK II shell on a throwaway disk."""

    def string(s):
        return (s + "\0").encode("utf-16-le")

    def entry(i, start, path, name, args=""):
        # UEFI EFI_LOAD_OPTION with a GPT hard drive and file device path.
        hd = pack("<BBHIQQ16sBB", 4, 1, 42, i, start // 512, ESP // 512, ids[i - 1].bytes_le, 2, 2)
        file = string("\\" + path.replace("/", "\\"))
        device = hd + pack("<BBH", 4, 4, len(file) + 4) + file + bytes.fromhex("7fff0400")
        data = pack("<IH", 1, len(device)) + string("Garden " + name) + device
        if args:
            data += string(args)
        return data.hex()

    # Force a pre-init panic with no automatic reboot.
    fail = "console=ttyAMA0 rdinit=/missing root=/dev/vda4 panic=0" if fault else ""
    script = tmp / (label + ".nsh")
    lines = [
        "@echo -off",
        "setvar Boot001A -nv -bs -rt =" + entry(3, END, FALLBACK, "A"),
        "setvar Boot001B -nv -bs -rt =" + entry(1, M, TRIAL, "B", fail),
        "setvar BootOrder =1a00000001000200",
        "setvar BootNext -nv -bs -rt =1b00",
        "reset -s",
        "",
    ]
    script.write_bytes("\r\n".join(lines).encode())
    setup = tmp / (label + ".fat")
    fat(setup, 0, script, "startup.nsh")
    flash = tmp / (label + ".fd")
    shutil.copyfile(FW / "edk2-arm-vars.fd", flash)
    log = run(tmp, setup, flash, label)
    assert "Reset with" in log, log[-1200:]
    return flash


def boot(tmp, disk, flash, label, foundation, selected, revision, visit):
    text = run(tmp, disk, flash, label)
    bedrock, init, root, code, binary = selected
    # Check every self report. A successful G greeting alone can hide an
    # exec of a different Bedrock from the selected slot.
    versions = re.findall(r"Linux version (\S+)", text)
    assert len(versions) == 1 and versions[0].endswith("-garden-" + foundation), text[-1800:]
    assert re.findall(rf"this is Bedrock ({HASH}), (\S+)", text) == [(bedrock, "/init")], text
    assert f"the root {root} in slot current, declared good" in text, text
    assert re.search(rf"its Bedrock {bedrock}, \d+ bytes; its init {init},", text), text
    assert f"G root code {code}, binary {binary}" in text, text
    assert re.search(r"cell 11: .+ from slot current", text) and re.search(
        r"cell 0: #system, .+ started by cell 11", text
    ), text
    assert re.findall(r"disk root (\d+) visit (\d+)", text) == [(str(revision), str(visit))], text
    assert "cell 0: exit 0:" in text, text
    assert "bootstrap: G root ready" in text and "cell 11: exit 0:" in text, text
    print(versions[0], "root", root, "visit", visit, flush=True)
    return text


def outside(disk):
    with disk.open("rb") as f:
        prefix = f.read(START)
        f.seek(END)
        return sha256(prefix + f.read()).hexdigest()


def exercise(tmp, disk, store, ids, first):
    baseline = outside(disk)
    boot(tmp, disk, None, "cold", "a", first, 1, 2)
    boot(tmp, disk, None, "offline", "a", first, 1, 3)
    assert outside(disk) == baseline

    # Only the Mac preparation VM sees this partition, while QEMU is stopped.
    with disk.open("rb") as f, store.open("wb") as out:
        f.seek(START)
        for _ in range(STORE // M):
            out.write(f.read(M))
    assert store.stat().st_size == STORE
    second = select(tmp, store, 2, 4)
    assert first.root != second.root and first.binary != second.binary
    with disk.open("r+b") as f, store.open("rb") as src:
        f.seek(START)
        shutil.copyfileobj(src, f)
    boot(tmp, disk, None, "changed", "a", second, 2, 5)
    assert outside(disk) == baseline

    # Each trial starts from a fresh firmware store. Only the arm step uses the shell.
    trial = arm(tmp, ids, "once", False)
    log = boot(tmp, disk, trial, "trial", "b", second, 2, 6)
    assert 'starting Boot001B "Garden B"' in log
    log = boot(tmp, disk, trial, "return", "a", second, 2, 7)
    assert 'starting Boot001A "Garden A"' in log

    failed = arm(tmp, ids, "fault", True)
    before = digest(disk)
    log = run(tmp, disk, failed, "panic", stall=True)
    assert 'starting Boot001B "Garden B"' in log and re.search(r"Linux version \S+-garden-b ", log)
    assert (
        "Kernel panic - not syncing: VFS: Unable to mount root fs" in log and "this is Bedrock" not in log
    ), log[-1500:]
    assert digest(disk) == before
    # Compare three restarts from exactly the same failed trial.
    erased, unsafe = tmp / "erased.raw", tmp / "unsafe.raw"
    shutil.copyfile(disk, erased)
    shutil.copyfile(disk, unsafe)
    log = boot(tmp, disk, failed, "recovered", "a", second, 2, 8)
    assert 'starting Boot001A "Garden A"' in log
    assert outside(disk) == baseline

    # Lose all boot variables. Only A should be discoverable by fallback.
    shutil.copyfile(FW / "edk2-arm-vars.fd", failed)
    boot(tmp, erased, failed, "erased", "a", second, 2, 8)
    assert outside(erased) == baseline
    print("Unchanged outside the store", baseline)

    # Reproduce #414 on a separate copy by also giving B the fallback name.
    b = tmp / "unsafe.fat"
    fat(b, M, LINUX / "b.efi", FALLBACK)
    with unsafe.open("r+b") as f:
        f.seek(M)
        f.write(b.read_bytes())
    shutil.copyfile(FW / "edk2-arm-vars.fd", failed)
    boot(tmp, unsafe, failed, "unarmed", "b", second, 2, 8)


def main():
    if not __debug__ or sys.argv[1:] not in ([], ["--test"]):
        sys.exit("usage: python3 tests/disk-boot.py [--test] with assertions enabled")
    for tool in ["mformat", "mmd", "mcopy", "mtype"]:
        if not shutil.which(tool):
            sys.exit(f"{tool} not found. Install mtools.")
    dest = Path(tempfile.mkdtemp(prefix="virt-", dir=BUILD))
    print("Disk boot directory", dest, flush=True)
    with tempfile.TemporaryDirectory(dir=dest) as folder:
        tmp = Path(folder)
        store = tmp / "store.img"
        with store.open("xb") as f:
            f.truncate(STORE)
        first = select(tmp, store, 1, 1)
        a, b = tmp / "a.fat", tmp / "b.fat"
        fat(a, END, LINUX / "a.efi", FALLBACK)
        fat(b, M, LINUX / "b.efi", TRIAL)
        ids = [uuid.uuid4() for _ in range(3)]
        disk = tmp / "garden.raw"
        disk_image(disk, store, ids, a, b)
        if sys.argv[1:]:
            exercise(tmp, disk, store, ids, first)
        disk.rename(dest / disk.name)
        print("Garden disk", dest / disk.name)


if __name__ == "__main__":
    main()
