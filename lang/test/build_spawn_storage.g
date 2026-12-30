-- expect: ok
-- A cell needs the stores that it reads itself. A cell that it spawns has
-- a table of its own, so child is given none, and is named because its own
-- child is (lang.md 4, "Cells"). A program that it spawns has one too.
persist p int in aa
fn grand n int = print n p
fn child n int = {
  let g = try spawn cell grand "g" n in aa
  drop g
  let k = try spawn prog grand "k" n in aa
  drop k
}
fn main = {
  let d = try spawn cell child "x" 1
  drop d
}
