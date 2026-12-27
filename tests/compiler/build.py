"""Compile programs from source with the native compiler, in a cell.

python3 -B tests/compiler/build.py [--tree src] [--out _build/native/programs] tests.hello.main ...
./run.sh _build/native/programs/tests.hello.main.bin
"""
import argparse
from pathlib import Path
import struct
import subprocess

import lex
import linker
import snapshot
import source
import test

BUILD = test.BUILD
FROM_SOURCE = 0xfffffff8


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tree", default="src")
    parser.add_argument("--out", type=Path, default=BUILD / "programs")
    parser.add_argument("--driver", default="_build/tests/compiler/scan.g.bin", help="the compiler, a binary under the checkout")
    parser.add_argument("program", nargs="+")
    args = parser.parse_args()
    subprocess.run([*source.MAKE, "guest-input"], check=True)
    args.out.mkdir(parents=True, exist_ok=True)
    target, sdk, page = [(BUILD / name).read_bytes() for name in ("target.bin", "guest/sdk", "linker/runtime.bin")]
    refused = 0

    def build(peer):
        nonlocal refused
        for name in args.program:
            root, pack, _ = snapshot.source(args.tree, name)
            request = struct.pack("<I", FROM_SOURCE) + root + lex.unit(pack) + target + lex.unit(page) + sdk
            peer.sendall(lex.unit(request))
            error = reply(peer)
            if error:
                refused += 1
                print(f"{name}: refused: {error.decode()}", flush=True)
                continue
            data = reply(peer)
            assert len(data) <= linker.PROGRAM_MAX
            (args.out / f"{name}.bin").write_bytes(data)
            print(f"{name}: {len(data)} bytes", flush=True)

    test.session(build, parent=args.driver, batch=True)
    return refused != 0


def reply(peer):
    size, = struct.unpack("<I", test.receive(peer, 4))
    return test.receive(peer, size)


if __name__ == "__main__":
    raise SystemExit(main())
