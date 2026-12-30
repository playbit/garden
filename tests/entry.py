#!/usr/bin/env python3
"""After gmake full, check program arguments at both sides of the cell boundary."""
from pathlib import Path
import hashlib
import shutil
import subprocess
import tempfile


def run(*cmd):
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    log = result.stdout.decode(errors="replace")
    assert not result.returncode, log[-2500:]
    return log


def build(directory, source, tree="src"):
    directory.mkdir()
    main = directory / "main.c"
    if isinstance(source, Path):
        shutil.copyfile(source, main)
        shutil.copyfile(directory.parent / "target.h", directory / "target.h")
    else:
        with main.open("wb") as out:
            subprocess.run(["_build/lang", "build", tree, source, directory / "app.deps"], stdout=out, check=True)
    run("_build/app-backend", "--direct", "_build/app.env", main, directory)
    return directory / "app.bin"


def guest(caller, marker, *choices):
    options = []
    if choices:
        options.append(run("python3", "tools/selection.py", "0", caller, *choices).strip())
    log = run("./run.sh", "incognito=1", *options, caller)
    assert marker in log and "cell 0: exit 0:" in log, log[-3500:]
    print(marker)
    return log


tests = Path("_build/tests")
with tempfile.TemporaryDirectory(dir="_build") as scratch:
    tmp = Path(scratch).resolve().relative_to(Path.cwd())
    invalid = tmp / "invalid"
    invalid.mkdir()
    for kind, code in [("ref int", "E008"), ("cap Any", "E025"), ("rchan task int", "E025")]:
        (invalid / "reject.g").write_text("fn main arg " + kind + " = { }\n")
        result = subprocess.run(["_build/lang", "build", invalid, "reject.main"],
                                capture_output=True, text=True, timeout=15)
        assert result.returncode and code in result.stderr, result.stderr
    print("entry: nontransferable parameters rejected")
    # A zero-byte array is one present argument, unlike a parameterless call.
    tree = tmp / "src"
    tree.mkdir()
    # The initializer's ordinary call needs a data stack of its own.
    (tree / "empty.g").write_text("""type Bytes = arr byte
fn allocate n int -> int = {
  let scratch = encode n
  scratch.len
}
global size int = allocate 31
fn main value Bytes = { assert size == 8 && value.len == 0 }
""")
    (tree / "optional.g").write_text(
        "fn main out opt wchan int = {\n  let tx = try out\n  try send tx 17\n}\n")
    (tree / "again.g").write_text("""global waiting bool
global service task int = spawn coro begin
fn begin -> int = {
  let worker = spawn coro main (encode (int 66))
  try await worker
  1
}
fn main value arr byte = {
  if waiting then {
    assert try decode int value == 66
  } else {
    waiting = true
    assert try decode int value == 59
    assert try await service == 1
    assert try decode int value == 59
  }
}
""")
    (tree / "linked.g").write_text("""type Note = rec name str, next opt link Note
fn main note Note = { assert note.name.len == 41 }
""")
    # Reusing main in a new cell must not reserve the same 33 of 64 stacks twice.
    (tree / "number.g").write_text(
        "fn main value int = {\n"
        "  if value > 0 then {\n"
        "    let worker = try spawn cell main 0\n"
        "    assert try await worker == 0\n  }\n"
        "  body value\n}\n"
        "fn body value int = {\n  yield ()\n"
        + "".join(f"  let a{i} = encode value\n" for i in range(33))
        + "".join(f"  assert a{i}.len == 8\n" for i in range(33))
        + "  exit value\n}\n")
    (tree / "sender.g").write_text(r"""global ready bool
fn begin -> int = {
  ready = true
  1
}
global service task int = spawn coro begin
fn main = {
  assert ready
  assert try await service == 1
  let tx, rx = channel int
  let writer = try spawn prog optional.main tx
  assert try recv rx == 17
  assert try await writer == 0
  let data = arr 1 byte
  let bytes = try spawn prog empty.main (copy data[0..0])
  assert try await bytes == 0
  let second = try spawn prog again.main (encode (int 59))
  assert try await second == 0
  let msg = linked.Note { "an out-of-line string that must be packed", None }
  let linkedchild = try spawn prog linked.main msg
  assert try await linkedchild == 0
  let child = try spawn prog number.main 42
  assert try await child == 42
  print "entry: empty payload and scalar passed\n"
}
""")
    sender, *targets = [build(tmp / name, name + ".main", tree)
                        for name in ("sender", "empty", "number", "optional", "linked", "again")]
    bindings = [arg for target in targets for arg in ("--bind", f"{target.parent.name}.main={target}")]
    guest(sender, "entry: empty payload and scalar passed", *bindings)

    # This root needs both init's public blob and its own checked workers.
    shutil.copyfile("src/std/text/inter.g", tree / "inter.g")
    (tree / "assets.g").write_text(r"""fn main = {
  assert inter.FONT.len == inter.SIZE && inter.FONT[0] == 0
  sender.main ()
  print "entry: root blob and workers passed\n"
}
""")
    assets = build(tmp / "assets", "assets.main", tree)
    guest(assets, "entry: root blob and workers passed", *bindings)

    worker = build(tmp / "worker", "tests.entry.worker")
    note = tests / "entry_note.g.bin"
    guest(tests / "entry.g.bin", "entry: three workers and empty entry passed",
          "--bind", f"tests.entry.worker={worker}")
    guest(tests / "prog_spawn.g.bin", "prog_spawn: boot type mismatch refused")
    guest(tests / "channel_boot.g.bin", "channel_boot: ok")
    # Init supplies text's blobs. Its presence must not remove another
    # root's checked worker.
    mixed = run("./run.sh", "incognito=1", tests / "channel_boot.g.bin", tests / "text.g.bin")
    assert "channel_boot: ok" in mixed and "cell 11: exit 0:" in mixed, mixed[-2500:]
    print("entry: mixed asset and worker roots passed")
    grant = tests / "proggrant.bin"
    guest(grant, "proggrant: SEND alone", "--fixture", grant)

    (tree / "port.g").write_text("""fn finish port cap Mailbox = { drop port }
fn main port cap Mailbox = {
  let child = try spawn cell finish port
  assert try await child == 0
}
""")
    port = build(tmp / "port", "port.main", tree)

    def key(name, image):
        trailer = image[-140:]
        assert trailer[:8] == b"GRNPRG4\0"
        data = ", ".join("{" + ",".join(map(str, d)) + "}" for d in (trailer[8:40], trailer[40:72]))
        return "static const struct sys_program_key " + name + " = {" + data + "};\n"

    image = note.read_bytes()
    trailer = image[-140:]
    (tmp / "target.h").write_text(key("target", image) + key("port", port.read_bytes()))
    caller = build(tmp / "raw", Path("tests/fixtures/entry.c"))
    log = guest(caller, "entry: refusal retained, receiver fault released", "--fixture", note, "--fixture", port)
    assert "entry: attachment kind or direction mismatch" in log, log[-2400:]

    foreign = tmp / "foreign.bin"
    foreign.write_bytes(image[:-140] + b"GRNPRG1\0" + trailer[8:])
    # Supply the correct byte digest even for the malformed interface.
    root = hashlib.sha256(caller.read_bytes()).hexdigest()
    digest = hashlib.sha256(foreign.read_bytes()).hexdigest()
    log = run("./run.sh", "incognito=1", f"select0=b2:{root},p0:{digest}:/garden/{foreign}", caller)
    assert "invalid program interface" in log and "entry: refusal retained" not in log, log[-2000:]
    print("entry: incompatible selection refused before start")
