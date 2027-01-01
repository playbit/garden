#!/usr/bin/env python3
"""Run from the direct worktree after building both images. No source edits."""
import argparse
from pathlib import Path
import re
import shutil
import statistics
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("base", type=Path)
parser.add_argument("--runs", type=int, default=5)
starts = 32
parser.add_argument("--build-only", action="store_true")
parser.add_argument("--reuse", action="store_true")
parser.add_argument("--only", default="AC")
parser.add_argument("--memory", action="store_true")
args = parser.parse_args()
cases = ("quiet", "reader", "writer", "mixed", "maximum")
roots = {"A": args.base, "C": Path.cwd()}
build = Path("_build/entry-trial")
schema = """
type Grant = rec code int, window wchan int, events rchan int,
  edits wchan int, strokes rchan int, audio opt wchan int
type Full = rec a wchan int, b wchan int, c wchan int, d wchan int,
  e wchan int, f wchan int, g wchan int, h wchan int, tail arr 3936 byte
"""

def sources(mode, case):
    incoming = case in ("mixed", "maximum")
    record = "Grant" if case == "mixed" else "Full"
    direct = mode == "C" and incoming
    empty = case == "quiet" and mode != "A"
    kind = "wchan" if case == "writer" else "rchan"
    msg = "bench." + record if incoming else "int"
    arg = "" if empty or mode == "A" else " input " + (msg if direct else kind + " " + msg)
    child = "fn main" + arg + " = {\n"
    if mode == "A" and case != "quiet":
        names = "input, _" if case == "writer" else "_, input"
        child += f"  let {names} = endpoint {msg}\n"
    setup = ""
    value = "input"
    if incoming:
        child += "  var data = " + ("input" if direct else "try recv input") + "\n"
        if case == "mixed":
            child += '  assert data.code == 73\n  if let _ = data.audio then { } else panic "audio"\n'
            setup = """    let window, _ = channel int
    let _, events = channel int
    let edits, _ = channel int
    let _, strokes = channel int
    let audio, _ = channel int
    let data = Grant { 73, window, events, edits, strokes, Some audio }
"""
        else:
            child += "  assert data.tail[3935] == 73\n"
            setup = "".join(f"    let {x}, _ = channel int\n" for x in "abcdefgh")
            setup += """    var tail = arr 3936 byte
    tail[3935] = 73
    let data = Full { a, b, c, d, e, f, g, h, tail }
"""
        if direct:
            value = "data"
        else:
            setup += f"    let sendto, input = channel {record} 1\n    try send sendto data\n    drop sendto\n"
    elif empty:
        value = "()"
    else:
        setup = "    let " + ("input, _" if case == "writer" else "_, input") + " = channel int\n"
        if case != "quiet":
            child += "  drop input\n"
    if mode == "A" and case == "quiet":
        setup = "    let _, input = channel arr byte\n"
    child += "  exit 0\n}\n"
    parent = schema + f"""
fn main = {{
  var start = monotime ()
  for i in 0..{starts + 1} {{
    if i == 1 then start = monotime ()
{setup}    let owner = try spawn prog trial.main {value}
    assert try await owner == 0
  }}
  print "trial {case} " ((monotime () - start) / 1ns) "\\n"
}}
"""
    return parent, child

def compile_entry(root, tree, name, path):
    (root / path).mkdir(parents=True, exist_ok=True)
    source = path / "entry.c"
    with (root / source).open("wb") as out:
        subprocess.run(["_build/lang", "build", tree, name], stdout=out, check=True, cwd=root)
    if root == roots["C"]:
        subprocess.run(["_build/lang", "check", tree, name, path / "app.deps"], check=True, cwd=root)
    subprocess.run(["_build/app-backend", "--direct", "_build/app.env", source, path],
                   cwd=root, check=True, stdout=subprocess.DEVNULL)

def make(mode):
    root = roots[mode]
    tree = build / "src"
    shutil.copytree(root / "src", root / tree, dirs_exist_ok=True)
    for case in cases:
        casepath = build / case
        parent, child = sources(mode, case)
        for name, text in (("bench", parent), ("trial", child)):
            (root / tree / (name + ".g")).write_text(text)
        for name in ("trial", "bench"):
            compile_entry(root, tree, name + ".main", casepath / name)
        print(mode, case, "target / caller bytes", *[(root / casepath / name / "app.bin").stat().st_size
              for name in ("trial", "bench")], flush=True)

def choice(mode, path, parent, child):
    target = path / child / "app.bin"
    if mode == "A":  # historical checkout
        return f"prog={target}"
    return subprocess.check_output(["python3", "tools/selection.py", "0", path / parent / "app.bin",
                                    "--bind", f"{child}.main={target}"], text=True).strip()


def measure(mode, case):
    path = build / case
    cmd = ["./run.sh", "incognito=1", choice(mode, path, "bench", "trial"), path / "bench/app.bin"]
    run = subprocess.run(cmd, cwd=roots[mode], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    log = run.stdout.decode(errors="replace")
    match = re.search(r"trial " + case + r" (\d+)", log)
    if (run.returncode or not match or "bedrock: all cells exited" not in log
            or "cell 0: exit 0:" not in log or "panic" in log):
        raise RuntimeError(log[-2200:])
    return int(match[1]) / starts / 1000


def memory(mode):
    root = roots[mode]
    tree = build / "src"
    source = schema + """
fn sample instance ref cap Instance, phase int = {
  var page = arr 4096 byte
  assert std.instance.inspect instance std.instance.CELLS 11 0 page[0..256] == 1
  let held = load u64 page 240
  let caps = std.instance.inspect instance std.instance.CAPS 11 0 page
  print "sample " phase " " held " " caps "\\n"
}
fn launch instance ref cap Instance = {
  let window, frame = channel int
  let release, events = channel int
  let edits, _ = channel int
  let _, strokes = channel int
  let audio, _ = channel int
  let resources = Grant { 73, window, events, edits, strokes, Some audio }
  sample instance 1
  PREPARE
  sample instance 2
  let owner = try spawn prog watch.main VALUE
  assert try recv frame == 73
  sample instance 3
  try send release 41
  assert try recv frame == 74
  sample instance 4
  try send release 42
  assert try await owner == 0
}
ENTRY
  loop {
    var msg = try recv events
    if msg.kind == 7 then {
      var authority = if let h = msg.instance then h else panic "no authority"
      sample authority 0
      launch authority
      sample authority 5
      return
    }
  }
}
"""
    prepare = "let tx, input = channel Grant 1\n  try send tx resources\n  drop tx"
    if mode == "A":
        entry = "fn main = {\n  let _, events = endpoint std.instance.Boot"
        child = "fn main = {\n  let _, input = endpoint usage.Grant\n  let value = try recv input"
    else:
        entry = "fn main events rchan std.instance.Boot = {"
        child = "fn main value usage.Grant = {"
    child += """
  try send value.window value.code
  assert try recv value.events == 41
  DROP_READER
  try send value.window (value.code + 1)
  assert try recv value.events == 42
}
"""
    child = child.replace("DROP_READER", "" if mode == "C" else "drop input")
    source = source.replace("ENTRY", entry).replace("PREPARE", "" if mode == "C" else prepare)
    source = source.replace("VALUE", "resources" if mode == "C" else "input")
    (root / tree / "usage.g").write_text(source)
    (root / tree / "watch.g").write_text(child)
    for name in ("usage", "watch"):
        compile_entry(root, tree, name + ".main", build / name)
    result = subprocess.run(["./run.sh", "incognito=1", "first=0", choice(mode, build, "usage", "watch"),
                             build / "usage/app.bin"], cwd=root, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=40)
    points = re.findall(r"sample (\d+) (\d+) (\d+)", result.stdout)
    assert len(points) == 6 and "cell 11: exit 0:" in result.stdout, result.stdout[-2200:]
    print(mode, "phase, share charge, local caps", points, flush=True)

if args.memory:
    for mode in args.only:
        memory(mode)
    raise SystemExit

if not args.reuse:
    for mode in args.only:
        make(mode)
if not args.build_only:
    for case in cases:
        samples = {mode: [] for mode in args.only}
        for i in range(args.runs):
            shift = i % len(args.only)
            for mode in args.only[shift:] + args.only[:shift]:
                samples[mode].append(round(measure(mode, case), 2))
        for mode, values in samples.items():
            print(case, mode, "us", values, "median", statistics.median(values), flush=True)
