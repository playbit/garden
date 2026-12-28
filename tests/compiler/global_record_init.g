-- run: called 1 past fifteen bytes
-- run: written out 2 past fifteen bytes
-- run: slice 3 7, buffer 4 0, nested 5 past fifteen bytes
-- run: copied 0 0, handle 4096 past fifteen bytes
-- run: changed 9 past fifteen bytes, given 8 past fifteen bytes
-- run: more 40
-- A global record that needs a data stack takes its initializer's value,
-- whether a function returns it, it is written out or it names a global.
type Row = rec n int, text str
type Numbers = rec n int, xs slice int
type Grown = rec n int, xs buffer int
type Nested = rec n int, row Row
type Held = rec memory cap Memory, text str
fn row n int -> Row = Row { n, "past fifteen bytes" }
fn numbers n int -> Numbers = {
  var xs = buffer int
  push xs n
  push xs 7
  Numbers { n, xs }
}
fn hold n int -> Held = Held { try memcreate n, "past fifteen bytes" }
fn show r Row = print r.n " " r.text
global empty Row
global called Row = row 1
global written Row = Row { 2, "past fifteen bytes" }
global listed Numbers = numbers 3
global grown Grown = Grown { 4, buffer int }
global nested Nested = Nested { 5, Row { 5, "past fifteen bytes" } }
global copied Row = empty
global held Held = hold 4096
global changed Row = row 1
global given Row = row 1

-- The globals keep their stacks beside a function's own.
fn more n int -> int = {
  var rows = buffer Row
  for i in 0..n { push rows (row i) }
  rows.len
}

fn main = {
  let count = more 40
  print "called "
  show called
  print "\nwritten out "
  show written
  print "\nslice " listed.n " " listed.xs[1] ", buffer " grown.n " " grown.xs.len ", nested "
  show nested.row
  print "\ncopied " copied.n " " copied.text.len ", handle " (memsize held.memory) " " held.text
  changed.n = 9
  given = row 8
  print "\nchanged "
  show changed
  print ", given "
  show given
  print "\nmore " count "\n"
}
