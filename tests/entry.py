#!/usr/bin/env python3
"""After gmake, check program arguments at both sides of the cell boundary."""
from pathlib import Path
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
            subprocess.run(["_build/lang", "build", tree, source], stdout=out, check=True)
    run("_build/app-backend", "--direct", "_build/app.env", main, directory)
    return directory / "app.bin"


def guest(caller, programs, marker):
    log = run("./run.sh", "incognito=1", *("prog=" + str(p) for p in programs), caller)
    assert marker in log and "cell 0: exit 0:" in log, log[-3500:]
    print(marker)
    return log


tests = Path("_build/tests")
with tempfile.TemporaryDirectory(dir="_build") as scratch:
    tmp = Path(scratch)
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
    (tree / "empty.g").write_text("fn main value arr byte = { assert value.len == 0 }\n")
    (tree / "number.g").write_text("fn main value int = exit value\n")
    (tree / "sender.g").write_text(r"""fn main = {
  let data = arr 1 byte
  let bytes = try spawn prog empty.main (copy data[0..0])
  assert try await bytes == 0
  let child = try spawn prog number.main 42
  assert try await child == 42
  print "entry: empty payload and scalar passed\n"
}
""")
    sender, empty, number = [build(tmp / name, name + ".main", tree)
                             for name in ("sender", "empty", "number")]
    guest(sender, [empty, number], "entry: empty payload and scalar passed")

    worker = build(tmp / "worker", "tests.entry.worker")
    note = tests / "entry_note.g.bin"
    guest(tests / "entry.g.bin", [worker, note, tests / "entry_empty.g.bin",
                                   tests / "entry_bytes.g.bin"], "entry: three workers and empty entry passed")
    guest(tests / "prog_spawn.g.bin", [tests / "prog_reader.g.bin", tests / "prog_writer.g.bin"],
          "prog_spawn: boot type mismatch refused")
    guest(tests / "channel_boot.g.bin", [tests / "channel_home.g.bin"], "channel_boot: ok")
    guest(tests / "proggrant.bin", [tests / "proggrant.bin"], "proggrant: SEND alone")

    image = note.read_bytes()
    trailer = image[-140:]
    assert trailer[:8] == b"GRNPRG4\0"
    key = ", ".join("{" + ",".join(map(str, d)) + "}" for d in (trailer[8:40], trailer[40:72]))
    (tmp / "target.h").write_text("static const struct sys_program_key target = {" + key + "};\n")
    caller = build(tmp / "raw", Path("tests/fixtures/entry.c"))
    log = guest(caller, [note], "entry: refusal retained, receiver fault released")
    assert "entry: attachment kind or direction mismatch" in log, log[-2400:]

    foreign = tmp / "foreign.bin"
    foreign.write_bytes(image[:-140] + b"GRNPRG1\0" + trailer[8:])
    log = run("./run.sh", "incognito=1", "first=0", "prog=" + str(worker),
              "prog=" + str(foreign), "_build/tests/hello.bin")
    assert "invalid program interface" in log and "hello from cell" not in log, log[-2000:]
    print("entry: incompatible catalog refused before start")
