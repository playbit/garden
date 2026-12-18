"""Follow direct checked program edges. Keep code hashes distinct from
binary pins and require the installed bytes for any pin."""
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path
import subprocess


@dataclass(frozen=True)
class Program:
    name: str
    digest: bytes
    boot: bytes


def closure(root, tree="src", export=Path("_build/native/export"), binaries=()):
    pinned = {sha256(path.read_bytes()).digest() for path in binaries}
    programs = {}
    todo = [(root, None)]
    while todo:
        name, expected = todo.pop(0)
        if expected in programs:
            continue
        rows = subprocess.check_output([export, "--dependencies", tree, name], text=True).splitlines()
        code, boot = map(bytes.fromhex, rows[0].split())
        if expected is not None and code != expected:
            raise ValueError(f"changed program edge to {name}")
        programs[code] = Program(name, code, boot)
        if len(programs) > 32:
            raise ValueError("exceeds SYS_PROGRAMS_MAX")
        edges = set()
        for row in rows[1:]:
            kind, value, child = row.split()
            digest = bytes.fromhex(value)
            if (kind, digest) in edges:
                continue
            edges.add((kind, digest))
            if len(edges) > 64:
                raise ValueError(f"{name} exceeds BUILD_EDGES_MAX")
            if kind == "prog":
                todo.append((child, digest))
            elif kind != "binary" or digest not in pinned:
                raise ValueError(f"{name} requires {row}")
    return list(programs.values())


def verify(program, image):
    trailer = image[-140:]
    if trailer[:72] != b"GRNPRG4\0" + program.digest + program.boot:
        raise ValueError(f"{program.name} program or boot key mismatch")
