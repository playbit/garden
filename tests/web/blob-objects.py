"""Write the immutable object fixtures for tests.web_blob to a new directory."""
import hashlib
from pathlib import Path
import struct
import sys


def key(digest):
    alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    number = int.from_bytes(digest, "big")
    digits = ""
    while number:
        number, remainder = divmod(number, 58)
        digits = alphabet[remainder] + digits
    return "1" * (len(digest) - len(digest.lstrip(b"\0"))) + digits


def main(directory):
    directory.mkdir()
    for body in (b"", bytes(i % 251 for i in range(4099)), b"damaged", b"short", b"bad descriptor"):
        digest = hashlib.sha256(body).digest()
        descriptor = struct.pack("<8sQqq32s", b"GRDNBLB1", len(body), 0, 0, digest)
        encoded = descriptor if body != b"bad descriptor" else descriptor[:-1] + bytes([descriptor[-1] ^ 1])
        (directory / key(hashlib.sha256(descriptor).digest())).write_bytes(encoded)
        payload = {b"damaged": b"garbled", b"short": b"shor"}.get(body, body)
        (directory / key(digest)).write_bytes(payload)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
