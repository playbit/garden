"""Qualify native G with random programs over values that lie on stacks.

Buffers, records with strings, buffers or handles, arrays of strings, options,
enums and their views are made, chosen, matched, returned early from inlined
calls, pushed, changed and passed beside each other. Each program is compiled
from source by native G and by C, and both must print the same. A shape that
native G does not support is counted and not compared. Any other refusal is a
failure.

python3 -Bu tests/compiler/values.py [--count N] [--seed N] [--seconds N]
"""
import argparse
import collections
from concurrent.futures import ThreadPoolExecutor
from itertools import zip_longest
from pathlib import Path
import random
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time

import hello
import lex
import runtime
import snapshot
import test

BUILD = test.BUILD
OUT = BUILD / "suite/values"  # where hello.mk compiles C controls
FROM_SOURCE = 0xfffffff8
TURNS = 4  # how often a case runs, each with its own k
BATCH = 64  # cases that share a program, since building its C control is slow

SET = """fn set_{t} a ref {T}, n int -> int = {{
  a = {t} n
  n
}}
"""
PRELUDE = '''type Part = rec n int, xs arr 2 int, name str
type Row = rec n int, xs buffer int
type Own = rec n int, name str, tx wchan int
type Tap = rec n int, tx wchan int
type Pick = enum Num n int | Ints n int, xs buffer int
type Dot = rec x int, y int
type Fig = enum One n int | Two n int, m int
fn see_case a opt int = if let n = a then see_int n else print "ended"
fn twice f (fn int) = {
  f 1
  f 2
}
fn text n int -> str = if n % 3 == 0 then "a text past fifteen bytes" else if n % 3 == 1 then "short" else "another long text, longer than the first"
fn ints n int -> buffer int = {
  var xs = buffer int
  for i in 0..n % 4 + 1 { push xs (n * 10 + i) }
  xs
}
fn words n int -> buffer str = {
  var xs = buffer str
  for i in 0..n % 3 + 1 { push xs (text (n + i)) }
  xs
}
fn part n int -> Part = {
  var xs = arr 2 int
  xs[0] = n
  xs[1] = -n
  Part { n, xs, text n }
}
fn row n int -> Row = Row { n, ints n }
fn bytes n int -> buffer byte = {
  var xs = buffer byte
  for c in text n { push xs c }
  push xs 46
  xs
}
fn parts n int -> buffer Part = {
  var xs = buffer Part
  for i in 0..n % 2 + 1 { push xs (part (n + i)) }
  xs
}
fn trio n int -> arr 3 str = {
  var xs = arr 3 str
  for i in 0..3 { xs[i] = text (n + i) }
  xs
}
fn pick n int -> Pick = {
  if n % 3 == 0 then return Num { n }
  Ints { n, ints n }
}
fn dot n int -> Dot = Dot { n, -n }
fn fig n int -> Fig = if n % 2 == 0 then One { n } else Two { n, -n }
fn own n int, tap ref Tap -> Own = Own { n, text n, clone tap.tx }
fn m_ints n int -> opt buffer int = if n % 8 == 0 then None else Some (ints n)
fn m_part n int -> opt Part = if n % 8 == 0 then None else Some (part n)
fn m_row n int -> opt Row = if n % 8 == 0 then None else Some (row n)
fn m_own n int, tap ref Tap -> opt Own = if n % 8 == 0 then None else Some (own n tap)
fn m_int n int -> opt int = if n % 8 == 0 then None else Some n
fn m_dot n int -> opt Dot = if n % 8 == 0 then None else Some (dot n)
fn see_dot d Dot = print "<" d.x " " d.y ">"
fn see_fig f Fig = match f {
  One n => print "one " n
  Two n m => print "two " n " " m
}
fn see_m_int o opt int = if let v = o then see_int v else print "none"
fn see_m_dot o opt Dot = if let v = o then see_dot v else print "none"
fn see_bytes xs str = print "'" xs "'"
fn see_ints xs slice int = {
  print "["
  for x in xs { print x " " }
  print "]"
}
fn see_words xs view str = {
  print "["
  for x in xs { print x "|" }
  print "]"
}
fn see_part p Part = print "<" p.n " " p.xs[0] " " p.xs[1] " " p.name ">"
fn see_row r Row = {
  print "<" r.n " "
  see_ints r.xs
  print ">"
}
fn see_parts ps view Part = {
  print "["
  for p in ps { see_part p }
  print "]"
}
fn see_trio xs arr 3 str = see_words xs
fn see_pick p Pick = match p {
  Num n => print "num " n
  Ints n xs => {
    print "ints " n
    see_ints xs
  }
}
fn see_own o Own = print "<" o.n " " o.name " own>"
fn see_m_ints o opt buffer int = if let v = o then see_ints v else print "none"
fn see_m_own o opt Own = if let v = o then see_own v else print "none"
fn see_m_part o opt Part = if let v = o then see_part v else print "none"
fn see_m_row o opt Row = match o {
  None => print "none"
  Some v => see_row v
}
fn see_int n int = print n
fn see_str s str = print "\"" s "\""
fn see_byte b byte = print "." (int b)
fn edit_ints xs view int, n int -> int = {
  if xs.len != 0 then xs[xs.len - 1] = n
  n
}
fn edit_bytes xs view byte, n int -> int = {
  if xs.len != 0 then xs[0] = byte (64 + n)
  n
}
fn edit_words xs view str, n int -> int = {
  if xs.len != 0 then xs[0] = text n
  n
}
fn edit_parts xs view Part, n int -> int = {
  if xs.len != 0 then {
    xs[0].name = text n
    xs[0].xs[1] = n
  }
  n
}
fn grow_ints xs ref buffer int, n int -> int = {
  push xs n
  xs[0] = n + 1
  n
}
fn grow_bytes xs ref buffer byte, n int -> int = {
  push xs (byte (32 + n))
  xs[0] = byte (64 + n)
  n
}
fn grow_words xs ref buffer str, n int -> int = {
  push xs (text n)
  xs[0] = text (n + 1)
  n
}
fn grow_parts xs ref buffer Part, n int -> int = {
  push xs (part n)
  xs[0].name = text (n + 1)
  n
}
fn grow_part p ref Part, n int -> int = {
  p.name = text n
  p.xs[0] = n
  n
}
fn grow_row r ref Row, n int -> int = {
  push r.xs n
  r.xs[0] = n
  r.n = n
  n
}
fn grow_trio xs ref arr 3 str, n int -> int = {
  xs[0] = text n
  xs[2] = text (n + 1)
  n
}
fn grow_pick o ref Pick, n int -> int = {
  o = pick n
  n
}
fn grow_dot d ref Dot, n int -> int = {
  d.y = n
  n
}
'''
# name: G type
TYPES = {"ints": "buffer int", "bytes": "buffer byte", "words": "buffer str", "parts": "buffer Part", "part": "Part", "row": "Row", "trio": "arr 3 str",
         "pick": "Pick", "own": "Own", "m_ints": "opt buffer int", "m_part": "opt Part", "m_row": "opt Row",
         "m_own": "opt Own",
         # of a fixed size, and with no stack of their own
         "int": "int", "dot": "Dot", "fig": "Fig", "m_int": "opt int", "m_dot": "opt Dot"}
OWNERS = ("own", "m_own")  # moved, never copied
GENERIC = '''fn same_{t} a {T} -> {T} = a
fn give_{t} f (fn int -> {T}) -> {T} = f 1
fn keep_{t} n int, f (fn int -> {T}) -> {T} = {{
  let x = f n
  x
}}
fn early_{t} n int, f (fn int -> {T}) -> {T} = {{
  if n % 2 == 0 then return f n
  f (n + 1)
}}
fn around_{t} n int, f (fn int -> {T}) -> {T} = {{
  let m = n + 1
  give_{t} {{ f (it + m) }}
}}
'''
PLAIN = '''fn two_{t} a {T}, b {T}, c bool -> {T} = if c then a else b
fn found_{t} n int, f (fn int -> {T}) -> {T} = {{
  for i in 0..3 {{ if i == n then return f i }}
  {t} 91
}}
fn made_{t} n int, f (fn int -> {T}) -> {T} = {{
  if n == 1 then return {t} 92
  give_{t} {{ f it }}
}}
fn after_{t} a {T}, f (fn int) -> {T} = {{
  f 1
  a
}}
fn show2_{t} a {T}, b {T} = {{
  see_{t} a
  see_{t} b
}}
fn show3_{t} a {T}, n int, b {T} = {{
  see_{t} a
  print n
  see_{t} b
}}
'''
GROW = '''fn edited_{t} a {T}, n int -> {T} = {{
  var b = a
  let _ = grow_{t} (ref b) n
  b
}}
fn alter_{t} a {T}, b ref {T}, n int = {{
  let _ = grow_{t} b n
  see_{t} a
  see_{t} {b}
}}
'''
SEQ = {"ints": "int", "bytes": "byte", "words": "str", "parts": "Part"}
SEQF = '''fn write_{t} a {T}, n int = {{
  let _ = edit_{t} a n
  see_{t} a
}}
fn views_{t} a view {E}, b {L} {E}, n int = {{
  let _ = edit_{t} a n
  see_{t} a
  see_{t} b
}}
fn slices_{t} a {L} {E}, n int, b {L} {E} = {{
  see_{t} a
  print n
  see_{t} b
}}
'''
GROWS = ("ints", "bytes", "words", "parts", "part", "row", "pick", "trio", "dot")
OPT = {"m_ints": "ints", "m_part": "part", "m_row": "row", "m_own": "own", "m_int": "int", "m_dot": "dot"}


class Case:
    def __init__(self, seed):
        self.seed = seed
        self.r = random.Random(seed)
        self.n = 0
        self.deep = self.r.choice([0, 1, 1, 1, 2])  # native G refuses many deeper values
        self.types = self.r.sample([t for t in TYPES if t != "m_own"], 3)  # few, so that uses of one value meet
        self.mixes = set()
        self.within = 0  # blocks of inlined calls, which a try would leave
        body = "\n".join(self.statements([], self.r.randrange(4, 12), 0, False))
        self.text = f"fn case_{seed} k int, tap ref Tap -> opt int = {{\nsee_int tap.n; print k\n{body}\nSome 1\n}}\n"

    def pick(self, options):
        total = sum(w for _, w in options)
        at = self.r.random() * total
        for name, weight in options:
            at -= weight
            if at < 0:
                break
        return name

    def new(self, prefix="v"):
        self.n += 1
        return f"{prefix}{self.n}"

    def num(self):
        return self.r.randrange(1, 60)

    def cond(self):
        return self.r.choice(["k == 0", "k == 1", "k > 1", "k % 2 == 0", "k != 2"])

    def var(self, env, ty, mutable=False):
        names = [n for n, t, m in env if t == ty and (m or not mutable)]
        return self.r.choice(names) if names else None

    # An argument in parentheses, of the type ty. Native G refuses most
    # choices of these types where none is bound, so make few of those.
    def value(self, env, ty, depth=0, bound=False):
        flat = not bound and (ty in ("pick", *OWNERS) or ty in SEQ) and self.r.random() < .99
        name = self.var(env, ty) if ty not in OWNERS else None
        deep = depth > self.deep
        options = [("make", 3 if deep else 2)]
        if name:
            options.append(("name", 8 if deep else 12))
        if not deep:
            options += [("same", 1), ("give", 3), ("keep", 2), ("early", 3), ("around", 2)]
            if not flat:
                options += [("if", 3), ("match", 2), ("block", 2), ("let_block", 2), ("iflet", 4), ("matchopt", 6), ("push_block", 4)]
            if ty not in OWNERS:
                options += [("two", 1), ("found", 2), ("made", 2), ("after", 2)]
                options += [("edited", 1 if ty in GROWS else 0), ("loop_block", 0 if flat else 1)]
            if self.var(env, ty, True) and ty not in OWNERS:
                options += [("copy", 2)]
        if ty == "ints" and (self.var(env, "row") or self.var(env, "pick")):
            options.append(("field", 3))
        if ty == "part" and not flat:
            options.append(("element", 2))
        if ty in OPT and not deep:
            options.append(("some", 4))
        if ty in OPT.values() and not deep and not flat and not self.within:
            options.append(("try", 1))
        kind = self.pick(options)
        V = lambda t=ty, e=None: self.value(env if e is None else e, t, depth + 1)
        if kind == "make":
            return f"({ty} {self.num()} tap)" if ty in OWNERS else f"({ty} ({self.r.choice(['k + ', ''])}{self.num()}))"
        if kind == "name":
            return name
        if kind == "copy":
            return f"(copy (ref {self.var(env, ty)}))"
        if kind == "field":
            row = self.var(env, "row")
            if row and self.r.random() < .7:
                return f"{self.r.choice([row, V('row')])}.xs"
            source, a = self.var(env, "pick"), self.new("x")
            if not source:
                return f"{row}.xs"
            body = self.r.choice([a, a, f"{{ see_ints {a}; {V(ty, env + [(a, 'ints', False)])} }}"])
            arms = [f"Ints _ {a} => {body}", f"_ => {V()}"]
            return f"(match {source} {{ {'; '.join(arms)} }})"
        if kind == "element":
            return f"{self.r.choice([self.var(env, 'parts') or V('parts'), V('parts')])}[0]"
        if kind == "some":
            return f"(Some {V(OPT[ty])})"
        if kind == "try":
            return f"(try {V('m_' + ty)})"
        if kind == "if":
            return f"(if {self.cond()} then {V()} else {V()})"
        if kind == "match":
            return f"(match k {{ 0 => {V()}; 1 => {V()}; _ => {V()} }})"
        if kind in ("iflet", "matchopt"):
            source = self.r.choice([o for o, t in OPT.items() if t == ty] or list(OPT))
            a = self.new("p")
            inner = env + [(a, OPT[source], False)]
            some = a if OPT[source] == ty and self.r.random() < .6 else V(ty, inner)
            if some != a:
                some = f"{{ see_{OPT[source]} {a}; {some} }}"
            other = self.r.choice([self.var(env, ty) or V(), V()])
            if kind == "iflet":
                return f"(if let {a} = {V(source)} then {some} else {other})"
            arms = [f"None => {other}", f"Some {a} => {some}"]
            if self.r.random() < .4:
                arms.reverse()
            return f"(match {V(source)} {{ {'; '.join(arms)} }})"
        if kind == "block":
            return f"(if {self.cond()} then {{ {self.simple(env, depth + 1)}; {V()} }} else {V()})"
        if kind == "push_block":
            t = self.new("b")
            return (f"(if {self.cond()} then {{ var {t} = words {self.num()}; {self.push(env, t, depth + 1)}; see_words {t}; {V()} }} "
                    f"else {V()})")
        if kind == "let_block":
            t = self.new("t")
            inner = env + [(t, ty, False)]
            more = "" if ty in OWNERS else self.simple(inner, depth + 1) + "; "
            return f"(if {self.cond()} then {{ let {t} = {V()}; {more}{t} }} else {V()})"
        if kind == "loop_block":
            t, i = self.new("t"), self.new("i")
            inner = env + ([] if ty in OPT else [(t, ty, False)])
            return f"(if {self.cond()} then {{ var {t} = {V()}; for {i} in 0..2 {{ {self.assign(t, V(ty, inner), ty)}; if {i} == k then break }}; {t} }} else {V()})"
        if kind == "same":
            return f"(same_{ty} {V()})"
        if kind == "two":
            return f"(two_{ty} {V()} {V()} ({self.cond()}))"
        if kind == "edited":
            return f"(edited_{ty} {V()} {self.num()})"
        self.within += 1
        try:
            return self.inlined(env, ty, depth, kind, V)
        finally:
            self.within -= 1

    def inlined(self, env, ty, depth, kind, V):
        """A call whose block can return early too."""
        if kind == "after":
            i = self.new("i")
            return f"(after_{ty} {V()} {{ {i} => see_int {i}; {self.simple(env, depth + 1)} }})"
        body, i = self.value(env, ty, depth + 1, self.r.random() < .3), self.new("i")
        if self.r.random() < .5:
            body = f"if {i} % 2 == {self.r.randrange(2)} then return {V()}; {body}"
        elif self.r.random() < .4:
            body = f"see_int {i}; {self.simple(env, depth + 1)}; {body}"
        if i not in body.replace(i + "0", ""):
            body = f"see_int {i}; {body}"
        lead = "" if kind == "give" else f" {self.r.choice(['k', '(k + 1)', '1'])}"
        return f"({kind}_{ty}{lead} {{ {i} => {body} }})"

    def beside(self, env, ty, name):
        """The names for a new value of the variable. C sets an option's tag
        before that value has run, so the value cannot read an option's name, and
        no value assigns its own variable."""
        return [(n, t, mutable and n != name) for n, t, mutable in env if n != name or ty not in OPT]

    def assign(self, name, value, ty):
        """An assignment, but never of a name to itself, which clang refuses."""
        return f"{name} = {value if value != name else f'{ty} {self.num()}'}"

    def push(self, env, name, depth):
        """Push a string that is built in place, chosen or returned."""
        source = self.r.choice(["(text k)", '"a literal past fifteen"', "(encode k)", "(encode k)", "(encode (part k))", "(part k).name",
                                f"(if {self.cond()} then text k else \"b\")"])
        return f"push {name} {source}"

    def simple(self, env, depth):
        """A statement with no binding of its own."""
        options = [("see", 3)]
        ty = self.r.choice([t for t in self.types if t not in OWNERS])
        name = self.var(env, ty, True)
        if name:
            options += [("grow", 4 if ty in GROWS else 0), ("assign", 2)]
        seq = self.r.choice([t for t in self.types if t in SEQ] or list(SEQ))
        edit = self.var(env, seq, True)
        if edit:
            options += [("edit", 2), ("pushed", 3)]
        kind = self.pick(options)
        if kind == "see":
            t = self.r.choice(list(TYPES))
            return f"see_{t} {self.value(env, t, max(depth, self.deep))}"
        if kind == "grow":
            return f"see_int (grow_{ty} (ref {name}) {self.num()})"
        if kind == "assign":
            rest = self.beside(env, ty, name)
            return self.assign(name, self.value(rest, ty, max(depth, 1), self.r.random() < .3), ty)
        if kind == "edit":
            return f"see_int (edit_{seq} {edit} {self.num()})"
        if seq == "words":
            return self.push(env, edit, depth)
        return f"push {edit} {self.value(env, 'part', max(depth, 1)) if seq == 'parts' else self.num()}"

    def part(self, env, ty, whole=False):
        """An argument for a view or a slice, or for a whole buffer."""
        if not whole and self.r.random() < .2:
            return f"{self.value(env, ty)}[0..1]"
        if ty == "ints" and self.r.random() < .3:
            return f"{self.value(env, 'row')}.xs"
        if ty == "words" and not whole and self.r.random() < .3:
            return self.value(env, "trio")
        name = self.var(env, ty, True)
        if name and self.r.random() < .3:
            return self.r.choice([f"(copy (ref {name}))", name, name if whole else f"(ref {name})"])
        while True:
            value = self.value(env, ty)
            if value.startswith("("):  # a view cannot name what is a let
                return value

    def number(self, env):
        """An int argument whose evaluation can change the values beside it."""
        names = [(n, t) for n, t, mutable in env if mutable]
        return self.change(*self.r.choice(names)) if names and self.r.random() < .8 else str(self.num())

    def change(self, name, ty):
        verb = self.r.choice(["set"] + ["grow"] * (ty in GROWS) + ["edit"] * 2 * (ty in SEQ))
        return f"({verb}_{ty} {name if verb == 'edit' else f'(ref {name})'} {self.num()})"

    def reached(self, env, name, ty):
        """The value of a variable, some of the ways that name it or copy it."""
        i = self.new("i")
        lead = self.r.choice([f"give_{ty}", f"keep_{ty} k", f"early_{ty} 1", f"around_{ty} k"])
        call = f"({lead} {{ {i} => see_int {i}; {name} }})"
        return self.r.choice([call, f"(copy (ref {name}))", f"(if {self.cond()} then {call} else {name})",
                              f"(match k {{ 0 => {name}; 1 => {call}; _ => {{ {self.simple(env, 1)}; {call} }} }})"])

    def changed(self, env):
        """A variable that changes between the evaluation of its value and the use."""
        name, ty = self.r.choice([(n, t) for n, t, mutable in env if mutable])
        value, change = self.reached(env, name, ty), self.change(name, ty)
        place = self.r.choice([value, value, f"({{ see_int k; {name} }})"])  # a block is no argument by itself
        beside = lambda t, v: f"show3_{t} {v} {change} {self.value(env, t, self.deep)}"
        uses = [beside(ty, value)]
        if ty in SEQ:
            element = {"ints": "int", "bytes": "byte", "words": "str", "parts": "part"}[ty]
            item, rest = self.new("e"), self.value(env, ty, self.deep)
            uses += [f"slices_{ty} {value} {change} {rest}", f"slices_{ty} {place}[0..1] {change} {rest}",
                     f"for {item} in {place} {{ see_{element} {item}; see_int {change} }}"]
        if ty == "parts":
            uses.append(beside("part", place + "[0]"))
        if ty == "row":
            uses.append(f"slices_ints {place}.xs {change} (ints {self.num()})")
        if ty in OPT and not self.within:
            uses.append(beside(OPT[ty], f"(try {value})"))
        return self.r.choice(uses)

    def statements(self, env, count, depth, loop):
        out = []
        env = list(env)
        for _ in range(count):
            ty = self.r.choice(self.types)
            options = [("let", 6), ("var", 5 if ty not in OWNERS else 0), ("show", 3), ("show2", 9 if ty not in OWNERS else 0), ("simple", 2), ("mix", 5)]
            if depth < 2:
                options += [("ifs", 1), ("matches", 1), ("for", 1), ("inlined", 1)]
            seq = self.r.choice([t for t in self.types if t in SEQ] or list(SEQ))
            if any(mutable for _, _, mutable in env):
                options.append(("changed", 8))
            options += [("write", 2), ("views", 3), ("slices", 3), ("each", 2), ("spread", 1)]
            if self.var(env, ty, True) and ty not in OWNERS:
                options += [("alter", 3), ("grow", 1)] if ty in GROWS else []
            if not env and depth == 0:
                options = options[:2]  # so that later values have names to choose
            kind = self.pick(options)
            V = lambda t=ty, bound=False: self.value(env, t, 0, bound)
            if kind in ("let", "var"):
                name = self.new("a")
                out.append(f"{kind} {name} = {self.strip(V(ty, True))}")
                out.append(f"see_{ty} {name}")
                if ty not in OWNERS:
                    env.append((name, ty, kind == "var"))
            elif kind == "show":
                out.append(f"see_{ty} {V()}")
            elif kind == "show2":
                out.append(self.r.choice([f"show2_{ty} {V()} {V()}"] + 2 * [f"show3_{ty} {V()} {self.number(env)} {V()}"]))
            elif kind == "mix":
                a, b, c = (self.r.choice(self.types) for _ in range(3))
                out.append(f"mix_{a}_{b}_{c} {V(a)} {V(b)} {V(c)}")
                self.mixes.add((a, b, c))
            elif kind == "simple":
                out.append(self.simple(env, 0))
            elif kind == "changed":
                out.append(self.changed(env))
            elif kind == "alter":
                out.append(f"alter_{ty} {V()} (ref {self.var(env, ty)}) {self.num()}")
            elif kind == "grow":
                out.append(f"see_int (grow_{ty} (ref {self.var(env, ty)}) {self.num()})")
            elif kind == "write":
                out.append(f"write_{seq} {self.part(env, seq, True)} {self.num()}")
            elif kind == "views":
                out.append(f"views_{seq} {self.part(env, seq)} {self.part(env, seq)} {self.num()}")
            elif kind == "slices":
                out.append(f"slices_{seq} {self.part(env, seq)} {self.number(env)} {self.part(env, seq)}")
            elif kind == "each":
                item = self.new("e")
                edit = self.var(env, seq, True)
                change = f"see_int (edit_{seq} {edit} {self.num()})" if edit and self.r.random() < .6 else self.simple(env, 1)
                out.append(f"for {item} in {V(seq)} {{ see_{ {'ints': 'int', 'bytes': 'byte', 'words': 'str', 'parts': 'part'}[seq] } {item}; {change} }}")
            elif kind == "spread":
                out.append(self.r.choice([f"see_ints {V('row')}.xs", f"see_str {V('part')}.name", f"see_int {V('ints')}.len",
                                          f"see_int {V('ints')}[0]", f"see_str {V('words')}[0]", f"see_str {V('part')}.name[0..2]"]))
            elif kind == "ifs":
                out.append(f"if {self.cond()} then {{\n{self.block(env, depth + 1, loop)}\n}} else {{\n{self.block(env, depth + 1, loop)}\n}}")
            elif kind == "matches":
                source = self.r.choice(list(OPT))
                a = self.new("p")
                inner = env + [(a, OPT[source], False)]
                out.append(f"match {V(source)} {{\nNone => {{\n{self.block(env, depth + 1, loop)}\n}}\nSome {a} => {{\nsee_{OPT[source]} {a}\n{self.block(inner, depth + 1, loop)}\n}}\n}}")
            elif kind == "for":
                i = self.new("i")
                end = self.r.choice(["", f"\nif {i} == k then {self.r.choice(['break', 'continue'])}"])
                out.append(f"for {i} in 0..3 {{\nsee_int {i}{end}\n{self.block(env, depth + 1, True)}\n}}")
            elif kind == "inlined":
                i = self.new("i")
                out.append(f"twice {{ {i} =>\nsee_int {i}\n{self.block(env, depth + 1, False)}\n}}")
            if out[-1].startswith("see") or kind in ("show2", "mix"):
                out.append('print "\\n"')
        for name, ty, mutable in env:
            if mutable and depth == 0:
                out.append(f"see_{ty} {name}")
        return out

    def block(self, env, depth, loop):
        return "\n".join(self.statements(env, self.r.randrange(1, 3), depth, loop))

    @staticmethod
    def strip(text):
        if not text.startswith("("):
            return text
        level = 0
        for i, c in enumerate(text):
            level += (c == "(") - (c == ")")
            if level == 0:
                return text[1:-1] if i == len(text) - 1 else text
        return text



def program(cases):
    """A program that runs the cases one after another."""
    text = PRELUDE
    for t, T in TYPES.items():
        text += GENERIC.format(t=t, T=T) + (PLAIN.format(t=t, T=T) if t not in OWNERS else "")
        if t not in OWNERS:
            text += SET.format(t=t, T=T if " " not in T else f"({T})")
        if t in GROWS:
            text += GROW.format(t=t, T=T, b="b" if t in SEQ else "(copy b)")
        if t in SEQ:
            text += SEQF.format(t=t, T=T, E=SEQ[t], L="slice" if t in ("ints", "bytes") else "view")
    for a, b, c in sorted(set().union(*(case.mixes for case in cases))):
        text += f"fn mix_{a}_{b}_{c} a {TYPES[a]}, b {TYPES[b]}, c {TYPES[c]} = {{\n  see_{a} a\n  see_{b} b\n  see_{c} c\n}}\n"
    calls = "".join(f'  for k in 0..{TURNS} {{\n    print "\\n== {case.seed} "\n    see_case (case_{case.seed} k (ref tap))\n  }}\n'
                    for case in cases)
    return text + "".join(case.text for case in cases) + f"""fn main = {{
  let tx, rx = channel int
  var tap = Tap {{ 1, tx }}
{calls}  drop tap
  if recv rx then panic "a handle is left"
}}
"""


def prepare(name, cases):
    """The program's source for native G, or why C refuses it."""
    tree = OUT / name
    shutil.rmtree(tree, ignore_errors=True)
    tree.mkdir()
    (tree / (name + ".g")).write_text(program(cases))
    shutil.copy("src/prelude.g", tree)
    built = subprocess.run(["_build/lang", "build", tree, name + ".main"], capture_output=True)
    if built.returncode:
        return None, built.stderr.decode().partition("\n")[0]
    (OUT / (name + ".control.c")).write_bytes(built.stdout)
    root, pack, _ = snapshot.source(tree, name + ".main")
    return root + lex.unit(pack), None


def control(name):
    path = OUT / (name + ".control")
    subprocess.run([*hello.MAKE, f"NATIVE_OBJ={path}.o", "NATIVE_CONTROL=1", "native-link"], check=True)
    subprocess.run([hello.LLVM / "llvm-objcopy", "-O", "binary", f"{path}.elf", f"{path}.bin"], check=True)
    return Path(f"{path}.bin").read_bytes()


def compile_native(peer, source):
    """The program's binary, or why native G refuses it."""
    target, sdk, page = [(BUILD / name).read_bytes() for name in ("target.bin", "guest/sdk", "linker/runtime.bin")]
    peer.sendall(lex.unit(struct.pack("<I", FROM_SOURCE) + source + target + lex.unit(page) + sdk))

    def reply():
        size, = struct.unpack("<I", test.receive(peer, 4))
        return test.receive(peer, size)

    error = reply()
    return (None, error.decode()) if error else (reply(), None)


def run(console, garden, push, binary):
    """What a program prints, and how its cell ends."""
    start = console.stat().st_size
    garden("start", "-w", "10", push(binary), "values")
    seen = b""

    def started():
        return re.search(rb"^bedrock: cell (\d+): values, .*\n", seen, re.M)

    def ended():
        nonlocal seen
        seen = console.read_bytes()[start:].replace(b"\r", b"")
        cell = started()
        end = cell and re.search(rb"bedrock: cell " + cell[1] + rb": (exit \d+|fault: [^\n]*)", seen)
        if not end:
            return False
        seen = seen[cell.end():end.start()] + end[1]
        return True

    try:
        runtime.wait(ended, "the end of the program", timeout=20)
    except RuntimeError:  # such as a loop over a wrong length
        garden("stop", "-w", "5", started()[1].decode())
        return seen[started().end():] + b"\nstill running"
    return seen


def sections(output):
    """What each case printed, by its seed and turn."""
    found = collections.defaultdict(list)
    for part in re.split(rb"^== ", output, flags=re.M)[1:]:
        seed, _, text = part.partition(b" ")
        found[seed.decode()].append(text)
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--count", type=int, help="stop after this many cases, whatever time that takes")
    parser.add_argument("--seed", type=int, default=1, help="the first case's")
    parser.add_argument("--seconds", type=int, default=60, help="start no program after this time")
    parser.add_argument("--driver", default="_build/tests/compiler/scan.g.bin", help="the native compiler, under the checkout")
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("stopped"))  # through the ends of the two VMs
    OUT.mkdir(parents=True, exist_ok=True)
    began = time.monotonic()
    done = ran = 0
    waiting = collections.deque()
    unchecked, refusals, failed = collections.Counter(), collections.Counter(), []

    def accepted(peer, case):
        """Whether both compilers build the case alone."""
        source, error = prepare("alone", [case])
        if error:
            unchecked[re.sub(r"\d+", "N", error)] += 1
            return False
        binary, error = compile_native(peer, source)
        if error:
            refusals[error] += 1
            if not re.search("unsupported|capacity|^E0", error):
                failed.append(case.seed)
        return binary is not None

    def build(peer, name, cases):
        source, error = prepare(name, cases)
        assert not error, error
        binary, error = compile_native(peer, source)
        assert not error, (name, error)
        (OUT / (name + ".bin")).write_bytes(binary)
        return name, cases, binary, pool.submit(control, name)

    def compare(peer, name, cases, binary, expected):
        nonlocal ran
        expected, actual = [sections(run(console, garden, push, data)) for data in (expected.result(), binary)]
        for i, case in enumerate(cases):
            c, native = expected[str(case.seed)], actual[str(case.seed)]
            assert c, f"{name}: C did not run case {case.seed}"
            ran += 1
            if c != native:
                failed.append(case.seed)
                a, b = next(pair for pair in zip_longest(c, native, fillvalue=b"") if pair[0] != pair[1])
                print(f"{name}, case {case.seed}:\n  C      {a[:300]!r}\n  native {b[:300]!r}", flush=True)
            if min(len(c), len(native)) < TURNS or b"fault: " in c[-1] + native[-1]:  # the program ended here
                if cases[i + 1:]:
                    waiting.append(build(peer, f"{name}_{case.seed}", cases[i + 1:]))
                break

    def qualify(peer):
        nonlocal done
        while done < args.count if args.count else time.monotonic() - began < args.seconds:
            size = min(BATCH, args.count - done) if args.count else BATCH
            cases = [Case(args.seed + done + i) for i in range(size)]
            cases = [case for case in cases if accepted(peer, case)]
            if cases:
                waiting.append(build(peer, f"p{args.seed + done}", cases))
            done += size
            if len(waiting) > 4:
                compare(peer, *waiting.popleft())
        while waiting:
            compare(peer, *waiting.popleft())

    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, runtime.instance(Path(tmp)) as (_, console, garden, _, push), \
            ThreadPoolExecutor(1) as pool:  # two makes at once can remake one file
        test.session(qualify, parent=args.driver, batch=True)
    print(f"{ran} of {done} cases from seed {args.seed} ran in {time.monotonic() - began:.0f} s, {len(failed)} failed")
    for what, counts in ("C refused", unchecked), ("native G refused", refusals):
        for why, count in counts.most_common():
            print(f"{what} {count}: {why}")
    if failed:
        raise SystemExit(f"see {OUT} for {' '.join(map(str, failed))}")
    assert ran * 2 > done, "too few cases were compared"


if __name__ == "__main__":
    main()
