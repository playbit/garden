-- expect: ok
-- Every cell of a program runs the initializers of its globals, so a root
-- that one of them reads gives each cell a table and a name of its own
-- (lang.md 4, "Cells"), a child that reads no root itself too.
persist p int
global h int = p
fn child n int = print n
fn main = {
  let d = try spawn cell child "x" 1
  drop d
  print h
}
