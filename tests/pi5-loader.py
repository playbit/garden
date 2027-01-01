#!/usr/bin/env python3
"""Exercise the independent loader's envelope without a disk or Pi."""
import ctypes
import ctypes.util
import hashlib
from pathlib import Path
import struct
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, "host/pi5")
from loader.pack import pack
from standalone import shared_identity


def check_payload(payload, offset, kernel, archive, witness):
    decoded, size = struct.unpack_from("<II", payload)
    assert decoded == len(kernel) and 0 < size < decoded
    assert payload[8:40] == hashlib.sha256(kernel).digest()
    assert offset == (40 + size + 4095) & ~4095
    assert not any(payload[40 + size:offset])
    buf = ctypes.create_string_buffer(decoded)
    decompress = ctypes.CDLL(ctypes.util.find_library("lz4")).LZ4_decompress_safe
    assert decompress(payload[40:40 + size], buf, size, decoded) == decoded
    assert buf.raw == kernel
    assert payload[offset:] == archive + bytes(-len(archive) % 4) + witness


def main():
    loader = Path("_build/linux-pi5/loader.bin").read_bytes()
    kernel = bytes(8) + struct.pack("<QQQ", 0, 8192, 10) + bytes(24) + b"ARMd" + bytes(4100)
    archive = b"cpio!"
    witness = b"070701.../sd/garden-qualif\0"
    loc = (100, 42, 888, b"i" * 16, b"p" * 32)
    with TemporaryDirectory() as directory:
        bank = Path(directory)
        (bank / "garden8.img").write_bytes(kernel)
        (bank / "garden.cpio").write_bytes(archive)
        for debug in ("", " pi5debug=1"):
            command = "cachekey=saved" + debug
            identity = shared_identity(bank, command)
            line = f"{command} desktop={identity}\n".encode()
            installed = b"070701.../sd/garden-shared\0"
            for unsafe in (installed, witness + installed, b"070701.../sd/garden-qualif-extra\0"):
                try:
                    pack(loader, kernel, archive, line, unsafe, loc)
                except ValueError as e:
                    assert "qualification witness" in str(e)
                else:
                    raise AssertionError("accepted an observer for a different installation")
            code, payload, cmd = pack(loader, kernel, archive, line, witness, loc)
            assert len(code) == 65536 and code.startswith(loader)
            plan = code[32768:32768 + 1192]
            assert hashlib.sha256(plan).digest() == code[33960:33992]
            offset = struct.unpack_from("<I", plan, 8)[0]
            assert struct.unpack_from("<6I", plan) == (1, len(payload), offset, *loc[:3])
            assert plan[72:104] == hashlib.sha256(payload).digest()
            assert plan[104:168] == identity.encode()
            assert plan[168:].rstrip(b"\0") == cmd.rstrip(b"\n")
            assert cmd.startswith(line[:-1]) and cmd.endswith(b" rdinit=/witness\n")
            assert (b"watchdog.open_timeout=15" in cmd) == bool(debug)
            check_payload(payload, offset, kernel, archive, witness)
            for k, a, c in ((kernel + b"x", archive, line), (kernel, archive + b"x", line),
                            (kernel, archive, b"extra " + line), (kernel[:60], archive, line)):
                try:
                    pack(loader, k, a, c, witness, loc)
                except ValueError:
                    continue
                raise AssertionError("accepted a changed bank")
        # Only B changed. Keep the loader, retained bank and ticket allocation.
        newer = kernel[:16] + struct.pack("<Q", 12288) + kernel[24:]
        (bank / "garden8.img").write_bytes(newer)
        next_id = shared_identity(bank, command)
        assert next_id != identity
        updated, data, _ = pack(loader, newer, archive, f"{command} desktop={next_id}\n".encode(),
                                witness, loc)
        assert updated[:32768] == code[:32768]
        assert updated[32872:32936] == next_id.encode()
        check_payload(data, struct.unpack_from("<I", updated, 32768 + 8)[0], newer, archive, witness)
    print("Pi 5 loader envelope passed")


if __name__ == "__main__":
    main()
