-- expect: ok
-- A cell needs the stores that it reads itself. A cell that it spawns has
-- a table of its own, so child is given none, and is named because its own
-- child is (lang.md 4, "Cells"). A program that it spawns has one too.
persist p int in aa
fn grand = print p
fn child n int = {
  print n
  let g = try spawn cell grand "g" in aa
  drop g
  let k = try spawn prog grand "k" in aa
  drop k
}
fn main = {
  let d = try spawn cell child "x" 1
  drop d
}
