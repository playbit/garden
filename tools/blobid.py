"""The Blob ID of a public blob and its base58 spelling.

The id is SHA-256 of the blob's 64-byte descriptor with both times zero
(docs/store.md, "descriptor v1"), so it follows from the bytes alone. Run
with file names to print each file's id, as `lang blob <file>` does."""
import hashlib
import struct
import sys

ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def blob_id(data: bytes) -> bytes:
    return public_id(len(data), hashlib.sha256(data).digest())


def public_id(size: int, digest: bytes) -> bytes:
    return hashlib.sha256(struct.pack("<8sQqq32s", b"GRDNBLB1", size, 0, 0, digest)).digest()


def base58(raw: bytes) -> str:
    number = int.from_bytes(raw, "big")
    digits = ""
    while number:
        number, digit = divmod(number, 58)
        digits = ALPHABET[digit] + digits
    return "1" * (len(raw) - len(raw.lstrip(b"\0"))) + digits


if __name__ == "__main__":
    for path in sys.argv[1:]:
        with open(path, "rb") as file:
            print(base58(blob_id(file.read())))
