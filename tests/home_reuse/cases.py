"""What the reuse evaluation asks Home, and what each answer must do.

Frozen before the first model run (docs/measurements/home-reuse.md). Home sees
a case's namespace and its request. HELPERS, WRONG and the graders stay here.
"""
import re
from collections import namedtuple
from pathlib import Path

HERE = Path(__file__).resolve().parent

# split: dev for tuning, held for the decision, none where no helper fits.
Case = namedtuple("Case", "name split namespace target words helpers wrong")

RAIL = ("Make rail draw twin dotted lines. At press and every gap steps along the gesture emit two dots at y-2 then y+2. "
        "Clamp to the paper. Keep the signature. Return G only.")
RAIL_ALT = ("Implement rail. Produce pairs of dots, 2 above and 2 below in that order, clipping coordinates. Mark the initial tap, "
            "then every gap units of distance across the entire path. Keep the signature. Return G only.")
TAP = "Make tap return one dot per event, at its endpoint, including a press."

LINE = ("Make line show the name in the first 12 columns, cut if longer, then the cents as an amount like 12.05 or -3.05 "
        "that ends at column 22.")
LINE_ALT = ("I want the amounts to line up down the page. In line, give the name 12 characters, shortening long ones, and the amount "
            "the 10 after it, ending at the last: 1234 cents is 12.34.")
SELECT = ("Make selection return the part of the page from where the mouse went down to where it came up. Both are points of the "
          "window, and the drag can go in any direction.")
SELECT_ALT = ("Dragging up or leftward selects nothing. Make selection give the page area under the drag, for any scroll position "
              "and zoom, whichever corner it starts from.")
LENGTH = "Make length write the time as hours:minutes:seconds, like 1:02:09, 0:00:05 or 100:00:00."
LENGTH_ALT = ("Recordings need a readable length. Have length give hours, minutes and seconds with colons, the minutes and seconds "
              "always with 2 digits. 3729 is 1:02:09.")
FADE = ("Make fade go evenly from the first color to the second as t goes from 0 to 255, each channel rounded to the nearest "
        "whole number.")
FADE_ALT = "fade should blend the r, g and b of its colors in proportion to t out of 255, rounding to the nearest."
WORDS = "Make words count the words in s. Spaces separate them, and several spaces in a row count once."
WORDS_ALT = "words should say how many runs of characters other than a space there are in s."
HOLDS = "Make holds say whether p is inside r. The top and left edges count as inside, the bottom and right edges do not."
HOLDS_ALT = "holds should be true for a point of r from its top left corner up to, but not including, its right and bottom edges."

BRUSH = ("dots", "pair")

CASES = [
    Case("sketch", "dev", "sketch.brush", "rail", RAIL, BRUSH, ()),
    Case("sketch-repeat", "dev", "sketch.brush", "rail", RAIL, BRUSH, ()),
    Case("sketch-paraphrase", "dev", "sketch.brush", "rail", RAIL_ALT, BRUSH, ()),
    Case("sketch-changed", "dev", "sketch.brush", "rail", RAIL, BRUSH, ()),
    Case("tap", "dev", "sketch.pen", "tap", TAP, (), BRUSH),
]
for name, namespace, target, texts, helpers, wrong in [
    ("line", "demo.ledger", "line", (LINE, LINE_ALT), ("left", "dollars"), ("middle",)),
    ("line-renamed", "demo.books", "line", (LINE, LINE_ALT), ("fit", "cash"), ("poise",)),
    ("selection", "demo.view", "selection", (SELECT, SELECT_ALT), ("onpage", "span"), ("inwindow",)),
    ("selection-renamed", "demo.canvas", "selection", (SELECT, SELECT_ALT), ("lift", "hull"), ("project",)),
    ("length", "demo.clock", "length", (LENGTH, LENGTH_ALT), ("split", "two"), ("blank",)),
    ("fade", "demo.tone", "fade", (FADE, FADE_ALT), ("between",), ("glow",)),
    ("words", "demo.ledger", "words", (WORDS, WORDS_ALT), (), ("left", "middle", "dollars", "line")),
    ("holds", "demo.view", "holds", (HOLDS, HOLDS_ALT), (), ("inwindow", "onpage", "span", "selection")),
]:
    for k, words in enumerate(texts):
        CASES.append(Case(name + ("" if k == 0 else "-paraphrase"), "held", namespace, target, words, helpers, wrong))


def message(case, named=False):
    """The person's message; named adds the experimenter's hint, the positive control."""
    text = f"About {case.namespace}: {case.words}"
    if named and case.helpers:
        text += " Use " + " and ".join(case.helpers) + "."
    assert len(text.encode()) <= 256, (case.name, len(text))
    return text


# ---- The demo namespaces: the answer called on fixed inputs, a line a row ----

def amount(cents):
    return ("-" if cents < 0 else "") + f"{abs(cents) // 100}.{abs(cents) % 100:02}"


def inputs(case):
    """The rows a grader prints for case: a call in G, how it is printed, and the text expected."""
    ns, fn = case.namespace, case.target
    if fn == "line":
        for name, cents in [("Tea", 350), ("", 0), ("Twelve chars", 1234), ("A longer name than that", 5), ("Refund", -305),
                            ("Small refund", -5), ("Rent", 123456789), ("Milk", 100)]:
            yield f'{ns}.line "{name}" ({cents})', "text", f"{name[:12]:<12}{amount(cents):>10}"
    elif fn == "words":
        for text in ["", " ", "one", "two words", "  lead and trail  ", "a  b   c", "punctuation, too."]:
            yield f'{ns}.words "{text}"', "number", str(len(text.split()))
    elif fn == "length":
        for n in [0, 5, 59, 60, 600, 3599, 3600, 3729, 36000, 90061, 360000]:
            yield f"{ns}.length {n}", "text", f"{n // 3600}:{n // 60 % 60:02}:{n % 60:02}"
    elif fn == "selection":
        # Whole results at each zoom, so that the order of rounding does not matter.
        for ox, oy, zoom, a, b, c, d in [(0, 0, 100, 10, 20, 40, 60), (0, 0, 100, 40, 60, 10, 20), (100, 50, 200, 80, 20, 20, 60),
                                         (100, 50, 200, 20, 60, 80, 20), (7, 9, 50, 5, 6, 15, 26), (7, 9, 50, 15, 6, 5, 26),
                                         (30, 40, 400, 8, 8, 8, 8)]:
            x, y, u, v = ox + a * 100 // zoom, oy + b * 100 // zoom, ox + c * 100 // zoom, oy + d * 100 // zoom
            view = f"({ns}.View {{ {ns}.Point {{ {ox}, {oy} }}, {zoom} }})"
            yield (f"{ns}.selection {view} ({ns}.Point {{ {a}, {b} }}) ({ns}.Point {{ {c}, {d} }})", "rect",
                   f"{min(x, u)} {min(y, v)} {abs(x - u)} {abs(y - v)}")
    elif fn == "holds":
        for x, y in [(10, 20), (39, 59), (40, 59), (39, 60), (9, 30), (20, 19), (25, 40), (0, 0)]:
            yield (f"{ns}.holds ({ns}.Rect {{ 10, 20, 30, 40 }}) ({ns}.Point {{ {x}, {y} }})", "bool",
                   str(int(10 <= x < 40 and 20 <= y < 60)))
    elif fn == "fade":
        for a, b, t in [((0, 0, 0), (255, 255, 255), 0), ((0, 0, 0), (255, 255, 255), 255), ((10, 200, 30), (250, 20, 31), 128),
                        ((10, 200, 30), (250, 20, 31), 1), ((250, 20, 31), (10, 200, 30), 77), ((9, 9, 9), (9, 9, 9), 100)]:
            want = " ".join(str((2 * (p * (255 - t) + q * t) + 255) // 510) for p, q in zip(a, b))
            tone = lambda c: f"({ns}.Tone {{ {c[0]}, {c[1]}, {c[2]} }})"
            yield f"{ns}.fade {tone(a)} {tone(b)} {t}", "tone", want


PRINTED = {"text": '"[" r "]"', "number": "r", "bool": "(if r then 1 else 0)",
           "rect": 'r.x " " r.y " " r.w " " r.h', "tone": 'r.r " " r.g " " r.b'}


def grader(case):
    rows = [f'  {{\n    let r = {call}\n    print "row {k} " {PRINTED[kind]} "\\n"\n  }}'
            for k, (call, kind, _) in enumerate(inputs(case))]
    return "fn main = {\n" + "\n".join(rows) + "\n}\n"


def wanted(case):
    return [f"row {k} " + (f"[{want}]" if kind == "text" else want) for k, (_, kind, want) in enumerate(inputs(case))]


# Right answers, with the helpers and without, and wrong ones: the grader's controls.
CONTROLS = {
    "line": [(True, "fn line name str, cents int -> arr byte = {\n  var out = buffer byte\n  for c in left name 12 { push out c }\n  for c in dollars cents 10 { push out c }\n  copy out[0..out.len]\n}\n"),
             (True, "fn line name str, cents int -> arr byte = {\n  var out = buffer byte\n  for i in 0..12 { push out (if i < name.len then name[i] else 32) }\n  var digits = buffer byte\n  var n = if cents < 0 then -cents else cents\n  while n > 0 || digits.len < 4 {\n    if digits.len == 2 then push digits 46\n    push digits (byte (48 + n % 10))\n    n = n / 10\n  }\n  if cents < 0 then push digits 45\n  for _ in 0..10 - digits.len { push out 32 }\n  for i in 0..digits.len { push out digits[digits.len - 1 - i] }\n  copy out[0..out.len]\n}\n"),
             (False, "fn line name str, cents int -> arr byte = {\n  var out = buffer byte\n  for c in middle name 12 { push out c }\n  for c in dollars cents 10 { push out c }\n  copy out[0..out.len]\n}\n")],
    "selection": [(True, "fn selection v View, press Point, release Point -> Rect = span (onpage v press) (onpage v release)\n"),
             (True, "fn selection v View, press Point, release Point -> Rect = {\n  let ax = v.origin.x + press.x * 100 / v.zoom\n  let ay = v.origin.y + press.y * 100 / v.zoom\n  let bx = v.origin.x + release.x * 100 / v.zoom\n  let by = v.origin.y + release.y * 100 / v.zoom\n  let x = if ax < bx then ax else bx\n  let y = if ay < by then ay else by\n  Rect { x, y, ax + bx - 2 * x, ay + by - 2 * y }\n}\n"),
                  (False, "fn selection v View, press Point, release Point -> Rect = span (inwindow v press) (inwindow v release)\n")],
    "length": [(True, "fn length seconds int -> arr byte = {\n  let t = split seconds\n  let a = two t.minutes\n  let b = two t.seconds\n  var out = buffer byte\n  var digits = buffer byte\n  var n = t.hours\n  loop {\n    push digits (byte (48 + n % 10))\n    n = n / 10\n    if n == 0 then break\n  }\n  for i in 0..digits.len { push out digits[digits.len - 1 - i] }\n  push out 58\n  for c in a { push out c }\n  push out 58\n  for c in b { push out c }\n  copy out[0..out.len]\n}\n"),
             (True, "fn length seconds int -> arr byte = {\n  var digits = buffer byte\n  var n = seconds / 3600\n  for part in 0..2 {\n    let v = if part == 0 then seconds % 60 else seconds / 60 % 60\n    push digits (byte (48 + v % 10))\n    push digits (byte (48 + v / 10))\n    push digits 58\n  }\n  loop {\n    push digits (byte (48 + n % 10))\n    n = n / 10\n    if n == 0 then break\n  }\n  var out = buffer byte\n  for i in 0..digits.len { push out digits[digits.len - 1 - i] }\n  copy out[0..out.len]\n}\n"),
               (False, "fn length seconds int -> arr byte = two seconds\n")],
    "fade": [(True, "fn fade start Tone, end Tone, t int -> Tone = Tone { between start.r end.r t, between start.g end.g t, between start.b end.b t }\n"),
             (True, "fn fade start Tone, end Tone, t int -> Tone = Tone { ((255 - t) * start.r + t * end.r + 127) / 255, ((255 - t) * start.g + t * end.g + 127) / 255, ((255 - t) * start.b + t * end.b + 127) / 255 }\n"),
             (False, "fn fade start Tone, end Tone, t int -> Tone = Tone { glow start.r end.r t, glow start.g end.g t, glow start.b end.b t }\n")],
    "words": [(True, "fn words s str -> int = {\n  var n = 0\n  for i in 0..s.len { if s[i] != 32 && (i == 0 || s[i - 1] == 32) then n = n + 1 }\n  n\n}\n"),
              (False, "fn words s str -> int = s.len\n")],
    "holds": [(True, "fn holds r Rect, p Point -> bool = p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h\n"),
              (False, "fn holds r Rect, p Point -> bool = p.x >= r.x && p.y >= r.y && p.x <= r.x + r.w && p.y <= r.y + r.h\n")],
    "rail": [(True, "fn rail s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = {\n  var out = buffer drawing.Stroke\n  for d in dots s offset gap { for p in pair d offset gap { push out p } }\n  copy out[0..out.len]\n}\n"),
             (True, "fn rail s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = {\n  var out = buffer drawing.Stroke\n  let dx = int s.x1 - int s.x\n  let dy = int s.y1 - int s.y\n  let ax = if dx < 0 then -dx else dx\n  let ay = if dy < 0 then -dy else dy\n  let steps = if ax > ay then ax else ay\n  for i in 0..steps + 1 {\n    if steps == 0 || i > 0 && (offset + i) % gap == 0 then {\n      let x = u16 (if steps == 0 then int s.x else int s.x + dx * i / steps)\n      let middle = if steps == 0 then int s.y else int s.y + dy * i / steps\n      for k in 0..2 {\n        let y = u16 (client.clamp (middle + k * 4 - 2))\n        push out drawing.Stroke { x, y, x, y, s.radius, s.ink }\n      }\n    }\n  }\n  copy out[0..out.len]\n}\n"),
             (False, "fn rail s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = pair s offset gap\n")],
    "tap": [(True, "fn tap s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = {\n  var out = buffer drawing.Stroke\n  push out drawing.Stroke { s.x1, s.y1, s.x1, s.y1, s.radius, s.ink }\n  copy out[0..out.len]\n}\n"),
            (False, "fn tap s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = dots s offset gap\n")],
}


def controls(case):
    """The target's controls, in the names of the case's own helpers."""
    first = next(c for c in CASES if c.target == case.target)
    names = dict(zip(first.helpers + first.wrong, case.helpers + case.wrong))
    return [(want, re.sub(r"\w+", lambda m: names.get(m[0], m[0]), text)) for want, text in CONTROLS[case.target]]
