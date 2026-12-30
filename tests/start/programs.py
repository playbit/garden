#!/usr/bin/env python3
"""Run two Music Box selections in one receiver. See tests/start/programs.c."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from check import BUILD, ROOT, boot, build, fresh


def compile_entries(directory, tree, *programs):
    subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", directory, "--inputs", BUILD / "native",
                    "--tree", tree, *programs], cwd=ROOT, check=True)


def prepare(directory):
    tree = directory / "music"
    shutil.copytree(ROOT / "tools/share-study/music", tree)
    shutil.copyfile(ROOT / "src/prelude.g", tree / "prelude.g")
    (tree / "gain.g").write_text("fn main reply wchan int = try send reply 3\n")
    # Keep both workers alive until the receiver can inspect their backing.
    worker = tree / "exporter.g"
    source = worker.read_text().replace("fn main report wchan int", """type Request = rec report wchan int, gate rchan int

fn main q Request""").replace("try send report (note * level)", """try send q.report (note * level)
  assert try recv q.gate == 1""")
    worker.write_text(source)
    asset = ROOT / "src/tests/wgpu_limits.wgsl"
    blob = subprocess.check_output([BUILD / "lang", "blob", asset], cwd=ROOT, text=True).strip()
    (tree / "player.g").write_text(f'const TEST str = blob "{blob}"\n' + """persist plays int

fn replay expected int = {
  assert TEST.len > 0
  let reply, notes = channel int
  let voice = try spawn prog tone.main reply
  assert try recv notes == expected
  assert try await voice == 0
}

fn main q exporter.Request = {
  replay 440
  plays = plays + 1
  commit plays
  let c = try spawn prog exporter.main "exporter" q
  assert try await c == 0
  -- The starter has dropped its Program by the time the gate opens.
  let last = try spawn cell replay 440
  assert try await last == 0
}
""")
    compile_entries(directory, tree, *(f"{name}.main={name}.bin" for name in ("player", "exporter", "gain", "tone")))
    worker.write_text(source.replace("Count", "Total"))
    compile_entries(directory, tree, "exporter.main=alternate.bin")
    build(directory, "recipient")
    # Compile the typed receiver before adding any of its targets.
    shutil.copytree(ROOT / "src/std", tree / "std")
    shutil.copyfile(ROOT / "tests/start/typed.g", tree / "typed.g")
    compile_entries(directory, tree, "typed.main=typed.bin")
    targets = ("editor", "quiet", "data", "model")
    for name in targets:
        path = tree / (name + ".g")
        if name == "quiet":
            path.write_text("fn main = { }\n")
        elif name == "data":
            shutil.copyfile(ROOT / "src/tests/entry_bytes.g", path)
        else:
            shutil.copyfile(ROOT / "tests/start" / path.name, path)
    compile_entries(directory, tree, *(f"{name}.main={name}.bin" for name in targets))
    build(directory, "programs")
    return tree


def run(directory, disk):
    fresh(disk)
    boot(directory, disk, "first=11 -- /garden/player.bin /garden/exporter.bin "
         "/garden/gain.bin /garden/tone.bin /garden/alternate.bin /garden/recipient.bin "
         "/garden/typed.bin /garden/editor.bin /garden/quiet.bin /garden/data.bin /garden/model.bin "
         "/garden/programs.bin", "programs: typed starts and cancellation verified",
         "programs: both workers and survivor verified")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as scratch:
        directory = Path(scratch)
        prepare(directory)
        run(directory, directory / "test.img")
