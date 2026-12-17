import shutil
import subprocess as sp
import time
import zlib
from pathlib import Path as P
from struct import pack, unpack_from
from uuid import UUID, uuid4

from options import guid as partguid
from prepare import M

m = P(shutil.which("mformat")).parent
fw = P("/opt/homebrew/share/qemu")


def clone(a, b):
    assert not P(b).exists()
    sp.run(["cp", "-c", a, b], check=True)


def volume(label, base, name, mb=3):
    vol = label + ".fat"
    with open(vol, "xb") as out:
        out.truncate(int(mb * M))

    def run(cmd, *args):
        sp.run([m / cmd, "-i", vol, *args], check=True)

    run("mformat", "-c", "1", "-H", str(int(base * 2048)), "-v", "GARDEN", "::")
    run("mmd", "::/EFI", "::/EFI/BOOT")
    run("mcopy", name, "::/EFI/BOOT/BOOTAA64.EFI")
    assert (
        sp.check_output([m / "mtype", "-i", vol, "::/EFI/BOOT/BOOTAA64.EFI"])
        == P(name).read_bytes()
    )
    print(
        label,
        sp.check_output([m / "mdir", "-i", vol, "::"], text=True)
        .strip()
        .splitlines()[-1],
    )
    return P(vol).read_bytes()


def disk(tag, left="A.efi", right="B.efi", mb=3, store="prepared.img", single=None):
    assert P(store).stat().st_size == 510 * M
    split = single is None
    mbr = bytearray(512)
    n = int((512 + mb * (1 + split)) * 2048)
    start = int((mb + 1) * 2048)
    mbr[446:462] = pack("<B3sB3sII", 0, b"\0\2\0", 0xEE, b"\xff" * 3, 1, n - 1)
    mbr[510:] = b"\x55\xaa"
    entries = bytearray(128 * 128)

    def part(k, t, a, z, s):
        entries[k * 128 : (k + 1) * 128] = pack(
            "<16s16sQQQ72s",
            UUID(t).bytes_le,
            partguid(k + 1).bytes_le,
            a,
            z,
            0,
            s.encode("utf-16-le"),
        )

    esp = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
    part(0, esp, 2048, start - 1, "ESP")
    part(
        1,
        "0fc63daf-8483-4772-8e79-3d69d8477de4",
        start,
        int((511 + mb) * 2048) - 1,
        "Garden",
    )
    if split:
        part(2, esp, int((511 + mb) * 2048), n - 2049, "ESP2")
    guid = uuid4().bytes_le

    def header(h, o, p):
        x = bytearray(
            pack(
                "<8sIIIIQQQQ16sQIII",
                b"EFI PART",
                65536,
                92,
                0,
                0,
                h,
                o,
                34,
                n - 34,
                guid,
                p,
                128,
                128,
                zlib.crc32(entries),
            )
        )
        x[16:20] = pack("<I", zlib.crc32(x))
        return x

    with open(tag + ".raw", "xb") as f:
        f.truncate(n * 512)
        for i, c in [
            (0, mbr),
            (1, header(1, n - 1, 2)),
            (2, entries),
            (n - 33, entries),
            (n - 1, header(n - 1, 1, n - 33)),
        ]:
            f.seek(i * 512)
            f.write(c)
        f.seek(start * 512)
        with open(store, "rb") as src:
            shutil.copyfileobj(src, f)
        for j, base in enumerate([1, 511 + mb] if split else [1]):
            block = (
                volume(tag + str(j), base, right if j else left, mb)
                if split
                else P(single).read_bytes()
            )
            assert len(block) == mb * M
            f.seek(int(base * M))
            f.write(block)


def logblk(name, tag, trace):
    if not trace:
        return "format=raw,file=" + name
    P(tag).touch(exist_ok=False)
    return (
        "driver=blklogwrites,file.driver=file,file.filename="
        + name
        + ",log.driver=file,log.filename="
        + tag
    )


def vm(label, tag, act="x", expect_timeout=False):
    nv = tag + ".fd"
    if not P(nv).exists():
        shutil.copyfile(fw / "edk2-arm-vars.fd", nv)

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
        "-device",
        "virtio-serial-pci",
        "-chardev",
        "stdio,id=con",
        "-device",
        "virtconsole,chardev=con",
        "-device",
        "virtio-rng-pci",
    ]
    args += [
        "-serial",
        "file:" + label + ".uart",
        "-drive",
        "if=none,id=store," + logblk(tag + ".raw", label + ".fs", act == "r"),
        "-device",
        "virtio-blk-pci,drive=store",
        "-drive",
        f"if=pflash,unit=0,readonly=on,format=raw,file={fw}/edk2-aarch64-code.fd",
        "-drive",
        "if=pflash,unit=1,format=raw,file=" + nv,
    ]
    if act == "r":
        args += [
            "-drive",
            "if=none,id=src,format=raw,file=" + label + ".fat,readonly=on",
            "-device",
            "virtio-blk-pci,drive=src",
        ]
    log = P(label + ".log")
    deadline = time.monotonic() + 50
    timed_out = False
    with log.open("xb") as f:
        p = sp.Popen(args, stdin=sp.PIPE, stdout=f, stderr=sp.STDOUT)
        sent = False
        try:
            while p.poll() is None:
                if time.monotonic() > deadline:
                    timed_out = True
                    p.kill()
                    p.wait()
                    break
                if not sent and b"ACTION?" in log.read_bytes():
                    p.stdin.write((act + "\n").encode())
                    p.stdin.flush()
                    sent = True
                time.sleep(0.04)

        finally:
            if p.poll() is None:
                p.kill()
                p.wait()
    text = log.read_text(errors="replace")
    print(
        label,
        p.returncode,
        [
            x
            for x in text.splitlines()
            if x.startswith("PROBE ") or "counter visit" in x
        ],
        flush=True,
    )
    if (
        timed_out != expect_timeout
        or (not timed_out and p.returncode != 0)
        or "FAIL" in text
    ):
        raise RuntimeError(
            f"{label} exit {p.returncode}, timeout {timed_out} {text[-550:]}"
        )
    return text


def records(label):
    log = P(label + ".fs").read_bytes()
    magic, version, num, size = unpack_from("<QQQI", log)
    assert magic == 0x6A736677736872 and version == 1 and size == 512, (
        label,
        magic,
        num,
        size,
    )
    p = size
    for i in range(num):
        sec, count, flags, n = unpack_from("<QQQQ", log, p)
        p += size
        assert flags in (0, 1, 2) and n == 0, (sec, count, flags, n)
        assert (count == 0) == (flags == 1)
        yield sec * size, log[p : p + count * size]
        p += count * size
    assert p == len(log)


def expect(label, disk, probe, visit=None, action="g", revision=None):
    t = vm(label, disk, action)
    assert "PROBE " + probe + "\n" in t, (label, t[-500:])
    if visit:
        revision = revision or probe[0]
        root = P("selections").read_text().split()["ABC".index(revision)]
        assert (
            "root " + root + " in slot" in t
            and revision + " root counter visit " + str(visit) in t
            and "bootstrap: G root ready" in t
            and "cell 11: exit 0:" in t
        ), (label, t[-1000:])
    else:
        assert "DONE" in t, (label, t[-500:])
    return t
