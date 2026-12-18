#!/usr/bin/env python3
"""Build two independent diamonds and run them on one bare line."""
from pathlib import Path
import shutil
import subprocess
import tempfile

from check import BUILD, ROOT, boot, command, fresh


def compile_entry(name, marker=None):
    out = directory / (marker or name)
    out.mkdir()
    source = out / "main.c"
    with source.open("wb") as f:
        if marker:
            f.write(b"#define cell_main start_worker\n")
            f.flush()
        subprocess.run([BUILD / "lang", "build", tree, name + ".main", out / "app.deps"],
                       cwd=ROOT, stdout=f, check=True)
    if marker:
        # Instrument each build before linking. Both have the same checked
        # program and interface. Neither binary nor trailer is edited.
        with source.open("a") as f:
            f.write(f'\n#undef cell_main\nvoid cell_main(const struct sys_boot_info* b) {{\n'
                    f'    cell_write("worker {marker}\\n", 9);\n    start_worker(b);\n}}\n')
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, out],
                   cwd=ROOT, check=True)
    return (out / "app.bin").relative_to(ROOT)


def select(index, app, leaf, ok=True):
    args = ["python3", "tools/selection.py", str(index), app]
    for name, path in [("left", left), ("right", right), ("leaf", leaf)]:
        args.extend(["--bind", f"{name}.main={path}"])
    result = subprocess.run(args, cwd=ROOT, text=True, capture_output=True)
    assert (result.returncode == 0) == ok, result
    return result.stdout.strip() if ok else result.stderr


def refused(words, marker):
    log = subprocess.check_output(command(ROOT, disk, words), cwd=ROOT, text=True,
                                  stderr=subprocess.STDOUT, timeout=45)
    assert marker in log and "worker A" not in log and "worker B" not in log, log[-1600:]
    print(marker)


with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
    directory = Path(tmp)
    tree = directory / "src"
    tree.mkdir()
    shutil.copyfile(ROOT / "src/prelude.g", tree / "prelude.g")
    (tree / "leaf.g").write_text("fn main out wchan int = try send out 17\n")
    for name, value in [("left", 1), ("right", 2)]:
        (tree / (name + ".g")).write_text(f"""fn main result wchan int = {{
  let tx, rx = channel int
  let worker = try spawn prog leaf.main tx
  try send result ((try recv rx) + {value})
  assert try await worker == 0
}}
""")
    for name, repeats in [("one", 1), ("two", 2)]:
        (tree / (name + ".g")).write_text(f"""fn main = {{
  for _ in 0..{repeats} {{
    let a, x = channel int
    let b, y = channel int
    let l = try spawn prog left.main a
    let r = try spawn prog right.main b
    assert try recv x == 18 && try recv y == 19
    assert try await l == 0 && try await r == 0
  }}
  print "diamond {name} passed\\n"
}}
""")
    left, right, one, two = map(compile_entry, ("left", "right", "one", "two"))
    a, b = compile_entry("leaf", "A"), compile_entry("leaf", "B")
    assert (ROOT / a).read_bytes()[-140:] == (ROOT / b).read_bytes()[-140:]
    assert "changed program" in select(0, one, right, ok=False)
    first, second = select(0, one, a), select(1, two, b)
    for choice in (first, second):
        masks = [row.split(":")[0] for row in choice.split("=")[1].split(",")]
        assert masks == ["b6", "p8", "p8", "p0"], masks
    disk = directory / "store.img"
    fresh(disk)
    line = f"{first} {second} cellshare=2 -- /garden/{one} /garden/{two}"
    log = boot(ROOT, disk, line, "diamond one passed", "diamond two passed")
    assert log.count("worker A") == 2 and log.count("worker B") == 4, log
    refused(line.replace(str(a), str(b)), "select: binary digest mismatch")
    refused(line.replace("b6:", "b2:", 1), "select: invalid or oversized selection")
    refused(line.replace("p8:", "p9:", 1), "select: invalid or oversized selection")
    for word in (first, f"prog0=/garden/{a}"):
        refused("slot=0 " + word, "cannot add a test program to an installed root")
