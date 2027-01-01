"""What keeping each file's parse on its own would cost and save.

Parses each G file of a tree both after the files before it and alone,
derives what each field of a node counts, moves the parse that stands alone
and compares it with the other. Prints any kind of node whose field counts
more than one thing, the tokens and nodes that differ and the three times.
"""
import argparse
from pathlib import Path
import re
import struct
import sys
import tempfile

import batch
import prepare
import test


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tree", type=Path, default=Path("src"))
    parser.add_argument("--count", type=int, default=3)
    args = parser.parse_args()
    frames = prepare.driver.frames(args.tree)

    def measure(peer):
        for _ in range(args.count):
            peer.sendall(struct.pack("<I", len(frames)) + frames)
            assert test.receive(peer, 1) == b"D"

    with tempfile.TemporaryDirectory(dir=test.BUILD) as path:
        cell = "tests.compiler.local.main"
        batch.build(Path(path) / "cell", [cell])
        console = prepare.session(batch.image(Path(path) / "local.cpio", Path(path) / f"cell/{cell}.bin"), measure, log=True)
    lines = re.findall(r"^(?:local|mixed) .*", console, re.M)
    print("\n".join(lines))
    return 0 if lines and all("mixed 0 wrong 0" in line for line in lines if " files " in line) else 1


if __name__ == "__main__":
    sys.exit(main())
