-- expect: ok
-- run: read early 0 0 0 0
-- run: written early 7 and 2, past fifteen bytes
-- run: replaced 4 1, copied 0
-- Every global has its storage, empty, before the first initializer runs
-- (docs/lang.md, "Declarations"). An earlier initializer can read a later
-- variable-size global, pass it on or write to it. What it writes stays in
-- a global without an initializer. One with an initializer is then replaced.
-- main names them in the order they are written, since a program in a source
-- tree initializes them in the order in which it reaches them.
type Row = rec n int, text str
fn first r Row -> int = r.n + r.text.len
fn count xs buffer int -> int = xs.len
fn early -> int = {
  written = Row { 7, "past fifteen bytes" }
  push grown 1
  push grown 2
  later = Row { 8, "replaced, and just as long" }
  push list 9
  push list 9
  1
}
fn row n int -> Row = Row { n, "past fifteen bytes" }
fn one n int -> buffer int = { var xs = buffer int; push xs n; xs }
global passed int = first empty
global counted int = count none
global length int = none.len
global unready int = first later
global wrote int = early ()
global empty Row
global none buffer int
global written Row
global grown buffer int
global later Row = row 4
global list buffer int = one 1
global copied Row = empty
fn main = {
  print "read early " passed " " counted " " length " " unready "\n"
  assert wrote == 1
  print "written early " written.n " and " grown.len ", " written.text "\n"
  print "replaced " later.n " " list.len ", copied " (first copied) "\n"
  assert list[0] == 1 && later.text.len == 18
  exit 0
}
