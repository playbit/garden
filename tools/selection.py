"""Bind one host launch from the compiler's direct requirements.

Names locate candidates. A checked code identity chooses the row, and a
digest of the whole file fixes the bytes Bedrock may actually load.
"""
import argparse
from hashlib import sha256
from pathlib import Path


def key(image):
    trailer = image[-140:]
    if trailer[:8] != b"GRNPRG4\0":
        raise ValueError("missing program trailer")
    return trailer[8:40].hex(), trailer[40:72].hex()


def selection(root, programs, fixtures, bindings):
    """Return the root first, then its requirements in discovery order."""
    todo = []
    indexes = {}
    unused = set(bindings)
    programs = {**programs, **bindings}

    def reserve(kind, identity, path):
        if identity in indexes:
            index = indexes[identity]
            if todo[index][0] != kind:
                raise ValueError(f"conflicting kinds for {identity}")
            if path and path != todo[index][2] and path.read_bytes() != todo[index][2].read_bytes():
                raise ValueError(f"conflicting choices for {identity}")
            return 1 << index
        if len(todo) == 64:
            raise ValueError("exceeds SYS_SELECTION_MAX")
        if path is None:
            raise ValueError(f"missing {kind} {identity}")
        indexes[identity] = len(todo)
        todo.append((kind, identity, path))
        return 1 << indexes[identity]

    source = root.read_bytes()
    native = set()
    if fixtures:
        native = {p for p in (*fixtures, root) if not p.with_suffix(".deps").exists()}
    if root in native and source[-140:-132] != b"GRNPRG4\0":
        # A raw C caller grants no callable identity to descendants.
        reserve("native", sha256(source).hexdigest(), root)
    else:
        reserve("prog", key(source)[0], root)
    rows = []
    for kind, identity, path in todo:
        image = path.read_bytes() if rows else source
        binary = sha256(image).hexdigest()
        direct = 0
        if kind == "binary":
            if identity != binary:
                raise ValueError(f"{path}: changed binary pin")
        elif kind == "prog":
            code, boot = key(image)
            if code != identity:
                raise ValueError(f"{path}: changed program")
            if path not in native:
                header, *edges = path.with_suffix(".deps").read_text().splitlines()
                if header != f"{code} {boot}":
                    raise ValueError(f"{path}: changed program or boot key")
                for line in edges:
                    target, digest, name = line.split()
                    if target not in ("prog", "binary"):
                        raise ValueError(f"{path}: unknown edge {target}")
                    unused.discard(name)
                    direct |= reserve(target, digest, programs.get(name))
        if not rows:
            for fixture in fixtures:
                child = key(fixture.read_bytes())[0]
                direct |= reserve("prog", child, fixture)
        rows.append((path, binary, direct, kind))
    if unused:
        raise ValueError(f"unused binding for {min(unused)}")
    # A fixture caller is just the scope owner unless another row
    # requires it as a program. Init still binds its own root resources.
    if fixtures and not any(row[2] & 1 for row in rows):
        rows[0] = (*rows[0][:3], "native")
    return rows


def word(index, rows):
    if len(rows) == 1 and not rows[0][2]:
        return ""
    values = []
    for path, binary, direct, kind in rows:
        if path.is_absolute() or ".." in path.parts or any(c in str(path) for c in ',: "\t\n'):
            raise ValueError(f"invalid share path {path}")
        pin = "p" if kind == "prog" else "b"
        suffix = f":/garden/{path}" if values else ""
        values.append(f"{pin}{direct:x}:{binary}{suffix}")
    return f"select{index}=" + ",".join(values)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("index", type=int)
    parser.add_argument("root", type=Path)
    parser.add_argument("--fixture", type=Path, action="append", default=[])
    parser.add_argument("--bind", action="append", default=[], metavar="NAME=PATH")
    args = parser.parse_args()
    try:
        build = Path("_build")
        programs = {name: build / path for name, path in
                    (line.split() for line in (build / "programs.mk.list").read_text().splitlines())}
        bound = {}
        for binding in args.bind:
            name, path = binding.split("=", 1)
            if name in bound:
                raise ValueError(f"duplicate binding for {name}")
            bound[name] = Path(path)
        rows = selection(args.root, programs, args.fixture, bound)
        print(word(args.index, rows))
    except (ValueError, OSError) as error:
        parser.error(str(error))
