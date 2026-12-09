#!/usr/bin/env python3
"""The Mac's side of tests.fsblobread (src/tests/fsblobread.g): a file's
SHA-256 and the SHA-256 of the SHA-256s of its 2 MiB ranges in order, which
the read-back prints for the blob garden fs put sealed from the file.

    python3 tools/fs-ranges.py <file>
"""
import hashlib
import sys

WINDOW = 2 << 20  # std.fs.WINDOW


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__.strip())
    whole = hashlib.sha256()
    ranges = hashlib.sha256()
    length = 0
    with open(sys.argv[1], "rb") as f:
        while chunk := f.read(WINDOW):
            whole.update(chunk)
            ranges.update(hashlib.sha256(chunk).digest())
            length += len(chunk)
    print(f"{length} bytes, sha256 {whole.hexdigest()}")
    print(f"ranges sha256 {ranges.hexdigest()}")


if __name__ == "__main__":
    main()
