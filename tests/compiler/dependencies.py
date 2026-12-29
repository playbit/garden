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


def requirements(tree, name):
    """The program's identity and direct requirements, checked without output."""
    return subprocess.check_output(["_build/lang", "check", tree, name, "/dev/stdout"])


def closure(root, tree="src", binaries=()):
    pinned = {sha256(path.read_bytes()).digest() for path in binaries}
    programs = {}
    todo = [(root, None)]
    while todo:
        name, expected = todo.pop(0)
        if expected in programs:
            continue
        rows = requirements(tree, name).decode().splitlines()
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
                raise ValueError(f"{name} repeats requirement {row}")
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


def check(directory):
    tree = directory / "src"
    tree.mkdir()
    file = tree / "app.g"
    deps = directory / "deps"
    source = """fn worker = { }
fn helper = { let _ = prog worker }
fn main = helper ()
fn observer = { let _ = sourceof worker }
fn received child cap prog int = { let _ = child }
"""

    def rows(name):
        subprocess.run(["_build/lang", "build", tree, name, deps], stdout=subprocess.DEVNULL, check=True)
        probe = requirements(tree, name)
        assert probe == deps.read_bytes(), (name, probe, deps.read_bytes())
        return probe.decode().splitlines()

    file.write_text(source)
    worker, = rows("app.worker")
    code, _ = worker.split()
    main, edge = rows("app.main")
    assert edge == f"prog {code} app.worker"
    assert len(rows("app.received")) == 1
    observer, = rows("app.observer")
    file.write_text("-- edited\n" + source)
    assert rows("app.main") == [main, edge]
    changed, = rows("app.observer")
    assert changed.split()[0] != observer.split()[0]

    # Two distinct definitions pin identical bytes. Keep both kinds of
    # requirement, even when the code digest has those same bytes.
    file.write_text(source + f"""const A str = "{code}"
const B str = "{code}"
fn mixed = {{
  helper ()
  let _ = binary A
  let _ = binary B
}}
""")
    _, program, pin = rows("app.mixed")
    assert program == edge and pin == f"binary {code} app.A"
    print("host and native probe agree on direct program and binary requirements")
