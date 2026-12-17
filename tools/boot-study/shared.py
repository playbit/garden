"""Control with two aligned, fixed extents in a single FAT filesystem."""

import os
import subprocess as sp
from pathlib import Path as P
from struct import unpack_from

from options import option
from vm import M, clone, disk, expect, m, vm


def file(name):
    b = P(name + ".efi").read_bytes()
    assert len(b) <= 2 * M
    return b.ljust(2 * M, b"\0")


def run(cmd, *args):
    sp.run([m / cmd, "-i", "both.fat", *args], check=True)


def array():
    # 4224 KiB, same budget as two 2112 KiB volumes.
    with open("both.fat", "xb") as f:
        f.truncate(4224 * 1024)
    run("mformat", "-c", "1", "-H", "2048", "-v", "GARDEN", "::")
    run("mmd", "::/EFI", "::/EFI/BOOT")
    b = P("both.fat").read_bytes()[:512]
    meta = (
        unpack_from("<H", b, 14)[0]
        + b[16] * unpack_from("<H", b, 22)[0]
        + unpack_from("<H", b, 17)[0] // 16
    )
    pad = (-(meta + 2) * 512) % 4096
    if pad:
        P("pad").write_bytes(bytes(pad))
        run("mcopy", "pad", "::/PAD")
    offsets = {}
    for n, path in [("A", "EFI/BOOT/BOOTAA64.EFI"), ("B", "B.EFI")]:
        b = file("tiny" + n)
        P("slot").write_bytes(b)
        run("mcopy", "slot", "::/" + path)
        off = P("both.fat").read_bytes().index(b)
        assert off % 4096 == 0, off
        offsets[n] = M + off
    print("pad", pad, offsets)
    return offsets


def write(name, tag, src, off, length):
    x = P(tag + ".raw")
    clone(x, name + ".before")
    assert length <= 2 * M
    with x.open("r+b") as f:
        f.seek(off)
        f.write(file(src)[:length])
        f.flush()
        os.fsync(f.fileno())
    with x.open("rb") as f, open(name + ".before", "rb") as g:
        f.seek(off)
        assert f.read(length) == file(src)[:length]
        f.seek(0)
        for _ in range(10):
            a = f.tell()
            x1 = f.read(M)
            x2 = g.read(M)
            lo = max(0, min(M, off - a))
            hi = max(0, min(M, off + length - a))
            assert x1[:lo] == x2[:lo] and x1[hi:] == x2[hi:]
        while x1 := f.read(M):
            assert x1 == g.read(M)


def config():
    opts = [
        "setvar Boot001A -nv -bs -rt ="
        + option(1, 4.125, "A", r"EFI\BOOT\BOOTAA64.EFI").hex(),
        "setvar Boot001B -nv -bs -rt =" + option(1, 4.125, "B", "B.EFI").hex(),
        "setvar BootOrder =1a00000001000200",
    ]
    P("startup.nsh").write_bytes(
        ("\r\n".join(["@echo -off", *opts, "reset -s", ""])).encode()
    )
    with open("config.fat", "xb") as f:
        f.truncate(4224 * 1024)
    sp.run(
        [m / "mformat", "-i", "config.fat", "-c", "1", "-H", "2048", "::"], check=True
    )
    sp.run(
        [m / "mcopy", "-i", "config.fat", "startup.nsh", "::/startup.nsh"], check=True
    )
    disk("config", mb=4.125, single="config.fat", store="blank.img")
    vm("cfg", "config", allow=True)
    assert "Reset with" in P("cfg.uart").read_text(errors="replace")


def compare():
    config()
    off = array()
    disk("shared", mb=4.125, single="both.fat")
    clone("config.fd", "shared.fd")
    expect("sharea", "shared", "A", 2)
    write("half", "shared", "tinyB2", off["B"], M)
    expect("sharehalf", "shared", "A", 3)
    write("full", "shared", "tinyB2", off["B"], 2 * M)
    expect("sharearm", "shared", "A", action="b")
    expect("shareb", "shared", "B2", 4)
    expect("shareback", "shared", "A", 5)
