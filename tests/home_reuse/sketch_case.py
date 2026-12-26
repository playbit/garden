"""The Sketch cases' checks: eight strokes through Sketch's own pointer handler,
an older drawing preserved, and the paper read back by a fresh cell.
"""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
OLD = "sketch.drawing.Stroke { 2, 9, 14, 9, 1, 3 }"

WRITER = f"""fn main = {{
  assert sketch.paper.len == 0
  sketch.append ({OLD})
  commit sketch.paper
  print "original saved\\n"
}}
"""


def adapter(namespace, target, gap):
    """Sketch's pointer handler, each stroke it would send made the brush's."""
    text = (ROOT / "src/sketch/client.g").read_text()
    body = "fn point " + text.split("\nfn point ", 1)[1].split("\nfn coordinate", 1)[0]
    send = "if !send d.edit drawing.Line { stroke } then pen = false"
    assert body.count(send) == 1, "sketch.client.point changed"
    return "global steps int = 0\n\n" + body.replace(send, f"""if down || x < 0 then steps = 0
  for mark in {namespace}.{target} stroke steps {gap} {{
    if !send d.edit drawing.Line {{ mark }} then {{ pen = false; return }}
  }}
  steps = steps + std.ui.max (std.ui.max (a - x) (x - a)) (std.ui.max (b - y) (y - b))""")


def paths(side):
    return [[(12, 11)], [(10, 20), (38, 20)], [(10, 20), (13, 20), (18, 20), (21, 20), (35, 20), (38, 20)],
            [(35, 40), (35, 17), (26, 17)], [(45, 21), (21, 45)], [(20, 30), (34, 23), (34, 41)],
            [(1, 0), (17, 0)], [(side - 1, side - 1), (side - 17, side - 1)]]


def oracle(target, path, gap, side, k):
    marks, offset = [], 0

    def dot(x, y):
        x, y = (max(0, min(v, side - 1)) for v in (x, y))
        marks.append((x, y, x, y, 3, 1 + k % 5))

    for (x, y), (a, b) in zip([path[0]] + path, path):
        dx, dy = a - x, b - y
        n = max(abs(dx), abs(dy))
        if target == "tap":
            dot(a, b)
        else:
            for i in range(1 if n else 0, n + 1):
                if (offset + i) % gap == 0:
                    u, v = (x + int(dx * i / n), y + int(dy * i / n)) if n else (x, y)
                    dot(u, v - 2)
                    dot(u, v + 2)
        offset += n
    return marks


def checker(side):
    calls = []
    for k, path in enumerate(paths(side)):
        calls.append(f"  client.ink = {1 + k % 5}")
        calls += [f"  sample (ref d) {'true' if i == 0 else 'false'} {x} {y}" for i, (x, y) in enumerate(path)]
        calls.append(f"  lift (ref d) (clone edits) {k}")
    return """fn sample d ref sketch.drawing.Drawing, down bool, x int, y int = {
  use sketch.client std.scene
  client.point d { kind = scene.MsgPointer, what = (if down then scene.PointerDown else scene.PointerMove), button = scene.BUTTON_LEFT, buttons = 2, x = f32 x, y = f32 y }
}

fn lift d ref sketch.drawing.Drawing, inbox rchan sketch.drawing.Edit, k int = {
  use sketch.client sketch.drawing std.scene
  client.point d { kind = scene.MsgPointer, what = scene.PointerUp, button = scene.BUTTON_LEFT }
  loop {
    let e = try recv inbox
    match e {
      drawing.Lift => break
      drawing.Line s => {
        assert drawing.valid s
        stroke "mark " k s
        sketch.append s
      }
    }
  }
}

fn stroke label str, k int, s sketch.drawing.Stroke = print label k " " (int s.x) " " (int s.y) " " (int s.x1) " " (int s.y1) " " (int s.radius) " " (int s.ink) "\\n"

fn main = {
  use sketch.client sketch.drawing
  let old = """ + OLD + """
  assert sketch.paper.len > 0
  assert std.ap.equal (encode sketch.paper[0]) (encode old)
  if sketch.paper.len > 1 then {
    let _ = client.apply (copy sketch.paper[0..sketch.paper.len])
    print "reopen " client.lines "\\n"
    for i in 1..sketch.paper.len { stroke "again " 0 sketch.paper[i] }
    return
  }
  let edit, edits = channel drawing.Edit 64
  let _, updates = channel arr drawing.Stroke
  var d = drawing.Drawing { edit, updates }
  client.side = drawing.SIDE
""" + "\n".join(calls) + """
  commit sketch.paper
  print "saved " sketch.paper.len "\\n"
}
"""


def grade(vm, label, case, edit, execute):
    """The verdict, its reason and the log. The older program writes first, under the same label."""
    gap, side = (5, 384) if case.name == "sketch-changed" else (8, 512)
    # One ref for both programs: a persistent root follows its label.
    answer = label + "-paper"
    vm.src("merge", answer, "main")
    puts = [("sketch.drawing", f"const SIDE int = {side}")] if side != 512 else []
    edit(vm, answer, *puts, ("reuse_check", WRITER))
    first = execute(vm, answer, "reuse_check.main")
    if "original saved" not in first:
        raise RuntimeError("the older drawing was not written: " + first)
    vm.src("merge", answer, label)
    edit(vm, answer, ("sketch.client", adapter(case.namespace, case.target, gap)), ("reuse_check", checker(side)))
    log = execute(vm, answer, "reuse_check.main")
    if "exited with 0" not in log or not re.search(r"saved \d+", log):
        return False, "fault: " + " ".join(re.findall(r"[^\n]*(?:fault|assert|divide|index)[^\n]*", log)[:2])[:200], first + log
    again = execute(vm, answer, "reuse_check.main")

    def rows(text, word):
        return [tuple(map(int, m.split())) for m in re.findall(word + r" ([\d ]+)$", text, re.M)]

    marks = rows(log, "mark")
    for k, path in enumerate(paths(side)):
        got, want = [m[1:] for m in marks if m[0] == k], oracle(case.target, path, gap, side, k)
        if got != want:
            bad = next((i for i, (g, w) in enumerate(zip(got, want)) if g != w), min(len(got), len(want)))
            return False, f"path {k} mark {bad}: {len(got)} marks for {len(want)}", first + log + again
    if [m[1:] for m in rows(again, "again")] != [m[1:] for m in marks] or f"reopen {len(marks) + 1}" not in again:
        return False, "the paper did not reopen", first + log + again
    return True, "", first + log + again
