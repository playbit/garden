"""Build a Pi 5 qualification loader in Raspberry Pi OS. No firmware edits."""
import ctypes
import ctypes.util
import fcntl
import hashlib
import os
from pathlib import Path
import stat
import struct


def check(ok, why):
    if not ok:
        raise ValueError(why)


def ticket_location(ticket, identity):
    """Pin an already provisioned extent. Never allocate, relocate or arm it."""
    parent = ticket.parent.lstat()
    check(parent.st_mode == stat.S_IFDIR | 0o700 and not parent.st_uid and not parent.st_gid,
          "expected private installation")
    with os.fdopen(os.open(ticket, os.O_RDONLY | os.O_NOFOLLOW), "rb") as f:
        info = os.fstat(f.fileno())
        check(info.st_mode == stat.S_IFREG | 0o600 and not info.st_uid and not info.st_gid
              and info.st_nlink == 1 and info.st_size == 4096 and info.st_blocks == 8
              and info.st_dev == os.stat("/dev/mmcblk0p2").st_rdev
              and f.read() == identity.ljust(4096, b"\0"), "expected private armed ticket")
        os.fsync(f.fileno())
        # linux/{fiemap,fs}.h: FIEMAP_FLAG_SYNC, one last, ordinary extent.
        mapping = bytearray(32 + 56)
        struct.pack_into("<QQIIII", mapping, 0, 0, 4096, 1, 0, 1, 0)
        fcntl.ioctl(f.fileno(), 0xc020660b, mapping)
        logical, physical, size, flags = struct.unpack_from("<QQQ16xI", mapping, 32)
        check(struct.unpack_from("<I", mapping, 20)[0] == 1 and
              (logical, size, flags) == (0, 4096, 1) and physical % 4096 == 0,
              "ticket needs a single stable extent")
        gen = fcntl.ioctl(f.fileno(), 0x80087601, bytes(8))
        generation = struct.unpack_from("<I", gen)[0]
    base = Path("/sys/class/block/mmcblk0")
    check((base / "device/type").read_text().strip() == "SD" and
          (base / "device/csd").read_text().startswith("4"), "expected SDHC or SDXC")
    start = int((base / "mmcblk0p2/start").read_text())
    with open("/dev/mmcblk0", "rb", buffering=0) as disk:
        mbr = disk.read(512)
        part, count = struct.unpack_from("<II", mbr, 470)
        check(mbr[510:] == b"\x55\xaa" and mbr[466] == 0x83 and part == start and
              physical + 4096 <= count * 512, "unexpected partition")
        disk.seek(start * 512 + 1024)
        sb = disk.read(1024)
        check(sb[56:58] == b"\x53\xef" and sb[24:28] == b"\2\0\0\0" and
              sb[88:90] == b"\0\1" and not sb[96] & 0x90, "unsupported ext4 layout")
        disk.seek(start * 512 + physical)
        check(disk.read(4096) == identity.ljust(4096, b"\0"), "ticket readback")
    return info.st_ino, generation, start + physical // 512, sb[104:120], hashlib.sha256(mbr).digest()


def compressed_image(kernel):
    # Only the Pi OS packer needs liblz4. Keep the archive (already zstd)
    # and the independent observer in their existing Linux format.
    name = ctypes.util.find_library("lz4")
    check(name, "the qualification packer needs liblz4")
    compress = ctypes.CDLL(name).LZ4_compress_HC
    compress.argtypes = (ctypes.c_char_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int)
    compress.restype = ctypes.c_int
    data = ctypes.create_string_buffer(len(kernel) * 2)
    size = compress(kernel, data, len(kernel), len(data), 12)
    check(0 < size < len(kernel), "kernel did not compress")
    return struct.pack("<II", len(kernel), size) + hashlib.sha256(kernel).digest() + data.raw[:size]


def pack(loader, kernel, archive, line, witness, location):
    # Bind the unmodified bank to the ticket using standalone.shared_identity.
    check(len(loader) in range(1, 32769) and len(kernel) >= 64 and kernel[56:60] == b"ARMd"
          and witness and archive, "expected loader, arm64 Image, archive and witness")
    # The observer reopens next independently of the loader. Catch a stock
    # selector build before its observer can touch the personal ticket.
    check(witness.startswith(b"070701") and b"/sd/garden-qualif\0" in witness
          and b"/sd/garden-shared" not in witness, "expected the qualification witness")
    offset, reserve, flags = struct.unpack_from("<QQQ", kernel, 8)
    check(offset == 0 and len(kernel) <= reserve <= 16 << 20 and reserve % 4096 == 0
          and (flags & 9) == 8, "unsupported arm64 Image layout")
    command, sep, identity = line.rstrip(b"\n").rpartition(b" desktop=")
    content = hashlib.sha256(kernel).digest() + hashlib.sha256(archive).digest()
    check(sep and line.endswith(b"\n") and b"\0" not in line and b"\n" not in line[:-1]
          and hashlib.sha256(b"GRDNPI01" + content + command).hexdigest().encode() == identity,
          "changed foundation")
    command = line[:-1] + b" reboot=w"
    if b"pi5debug=1" in command.split():
        command += b" watchdog.open_timeout=15"
    command += b" rdinit=/witness"
    packed = compressed_image(kernel)
    archive_offset = (len(packed) + 4095) & ~4095
    image = packed.ljust(archive_offset, b"\0") + archive + bytes(-len(archive) % 4) + witness
    check(len(command) < 1024 and len(image) <= 128 << 20, "image too large")
    plan = struct.pack("<6I16s32s32s64s1024s", 1, len(image), archive_offset, *location,
                       hashlib.sha256(image).digest(), identity, command)
    code = loader.ljust(32768, b"\0") + plan + hashlib.sha256(plan).digest()
    return code.ljust(65536, b"\0"), image, command + b"\n"
