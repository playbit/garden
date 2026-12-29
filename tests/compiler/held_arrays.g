-- run: strings
-- run: 1 3 past fifteen bytes one
-- run: 2 3 past fifteen bytes two
-- run: 3 3 local past fifteen bytes
-- run: 4 3 past fifteen bytes one
-- run: 5 past fifteen bytes two, past fifteen bytes one
-- run: 6 local past fifteen bytes, past fifteen bytes one
-- run: 7 3 past fifteen bytes one
-- run: 8 3 past fifteen bytes two
-- run: 9 3 past fifteen bytes two
-- run: 10 3 past fifteen bytes two
-- run: element other past fifteen bytes
-- run: loop short;past fifteen bytes one;changed inside of the loop;
-- run: assigned past fifteen bytes two, copy past fifteen bytes one
-- run: records
-- run: 1 3 past fifteen bytes one 1
-- run: 2 3 past fifteen bytes two 2
-- run: 3 3 local past fifteen bytes 3
-- run: 4 3 past fifteen bytes one 1
-- run: 5 past fifteen bytes two 2, past fifteen bytes one 1
-- run: 6 local past fifteen bytes 3, past fifteen bytes one 1
-- run: 7 3 past fifteen bytes one 1
-- run: 8 3 past fifteen bytes two 2
-- run: 9 3 past fifteen bytes two 2
-- run: element other past fifteen bytes 4
-- run: loop past fifteen bytes one;changed inside of the loop;
-- run: assigned past fifteen bytes two 2, copy past fifteen bytes one 1
-- run: field changed by its field 9, field past fifteen bytes two 2
-- An array of strings, or of records with a string in them, keeps the
-- strings on a data stack of its own. It has to arrive whole through a
-- parameter, a result, a field, a choice and a view. A string of more than
-- fifteen bytes shows a copy of the array's slots without that stack.
type Row = rec text str, n int
type Words = rec items arr 3 str, n int
type Rows = rec items arr 3 Row, n int

fn given make (fn -> arr 3 str) -> arr 3 str = make ()
fn words k int, v view str = print k " " v.len " " v[1] "\n"
fn both k int, a arr 3 str, b arr 3 str = print k " " a[1] ", " b[1] "\n"
fn same a arr 3 str -> arr 3 str = a
fn pick a arr 3 str, b arr 3 str, first bool -> arr 3 str = if first then a else b
fn local other bool -> arr 3 str = {
  var x = arr 3 str
  x[1] = "local past fifteen bytes"
  x[2] = if other then "other past fifteen bytes" else x[1]
  x
}

fn strings n int = {
  let yes = n == 1
  var a = arr 3 str
  var b = arr 3 str
  a[0] = "short"
  a[1] = "past fifteen bytes one"
  b[0] = "short"
  b[1] = "past fifteen bytes two"
  words 1 (if yes then a else b)
  words 2 (if !yes then same a else b)
  words 3 (local yes)
  words 4 (match n { 1 => a; _ => b })
  both 5 (same b) (same a)
  both 6 (local yes) (pick a b yes)
  words 7 (copy (ref a))
  words 8 (given { b })
  words 9 (if !yes then a else given { b })
  words 10 (match n { 2 => a; _ => given { b } })
  print "element " (local yes)[2] "\nloop "
  for s in a {
    a[2] = "changed inside of the loop"
    if s.len != 0 then print s ";"
  }
  let w = Words { a, 7 }
  a = pick b a yes
  b[1] = "changed after the assignment"
  assert w.n == 7
  print "\nassigned " a[1] ", copy " w.items[1] "\n"
}

fn show r Row = print r.text " " r.n
fn given_rows make (fn -> arr 3 Row) -> arr 3 Row = make ()
fn rows k int, v view Row = {
  print k " " v.len " "
  show v[1]
  print "\n"
}
fn both_rows k int, a arr 3 Row, b arr 3 Row = {
  print k " "
  show a[1]
  print ", "
  show b[1]
  print "\n"
}
fn same_rows a arr 3 Row -> arr 3 Row = a
fn pick_rows a arr 3 Row, b arr 3 Row, first bool -> arr 3 Row = if first then a else b
fn local_rows other bool -> arr 3 Row = {
  var x = arr 3 Row
  x[1] = Row { "local past fifteen bytes", 3 }
  x[2] = if other then Row { "other past fifteen bytes", 4 } else x[1]
  x
}
fn change a ref arr 3 Row = {
  a[1].text = "changed by its field"
  a[1].n = 9
}

fn records n int = {
  let yes = n == 1
  var a = arr 3 Row
  var b = arr 3 Row
  a[0] = Row { "short", 0 }
  a[1] = Row { "past fifteen bytes one", 1 }
  b[0] = Row { "short", 0 }
  b[1] = Row { "past fifteen bytes two", 2 }
  rows 1 (if yes then a else b)
  rows 2 (if !yes then same_rows a else b)
  rows 3 (local_rows yes)
  rows 4 (match n { 1 => a; _ => b })
  both_rows 5 (same_rows b) (same_rows a)
  both_rows 6 (local_rows yes) (pick_rows a b yes)
  rows 7 (copy (ref a))
  rows 8 (given_rows { b })
  rows 9 (match n { 2 => a; _ => given_rows { b } })
  print "element "
  show (local_rows yes)[2]
  print "\nloop "
  for r in a {
    a[2] = Row { "changed inside of the loop", 5 }
    if r.n != 0 then print r.text ";"
  }
  let w = Rows { a, 7 }
  a = pick_rows b a yes
  assert w.n == 7
  print "\nassigned "
  show a[1]
  print ", copy "
  show w.items[1]
  change (ref a)
  print "\nfield "
  show a[1]
  print ", field "
  show b[1]
  print "\n"
}

fn main = {
  let input = arr 1 byte
  print "strings\n"
  strings (input.len)
  print "records\n"
  records (input.len)
}
