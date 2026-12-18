#!/usr/bin/env python3
"""Run two Music Box selections in one receiver. See tests/start/programs.c."""
from pathlib import Path
import shutil
import subprocess
import tempfile
from check import BUILD, ROOT, boot, build, fresh


def compile_entry(directory, tree, entry, name):
    out = directory / name
    out.mkdir()
    source = out / "main.c"
    with source.open("wb") as f:
        subprocess.run([BUILD / "lang", "build", tree, entry + ".main"], cwd=ROOT, stdout=f, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, out], cwd=ROOT, check=True)
    shutil.copyfile(out / "app.bin", directory / (name + ".bin"))


with tempfile.TemporaryDirectory() as scratch:
    directory = Path(scratch)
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
    (tree / "player.g").write_text("""persist plays int

fn main q exporter.Request = {
  let reply, notes = channel int
  let voice = try spawn prog tone.main reply
  assert try recv notes == 440
  assert try await voice == 0
  plays = plays + 1
  commit plays
  let c = try spawn prog exporter.main "exporter" q
  assert try await c == 0
}
""")
    for name in ("player", "exporter", "gain", "tone"):
        compile_entry(directory, tree, name, name)
    worker.write_text(source.replace("Count", "Total"))
    compile_entry(directory, tree, "exporter", "alternate")
    build(directory, "recipient")
    build(directory, "programs")
    disk = directory / "test.img"
    fresh(disk)
    boot(directory, disk, "first=6 -- /garden/player.bin /garden/exporter.bin "
         "/garden/gain.bin /garden/tone.bin /garden/alternate.bin /garden/recipient.bin /garden/programs.bin",
         "programs: both workers and survivor verified")
