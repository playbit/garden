-- A tree whose prelude declares no builtin has them all the same, and one
-- with no type MonoTime has monotime as the int it is stored as: the
-- product that a MonoTime would refuse.

fn main = {
  let t = monotime () * 2 + nop ()
  write "x"
  exit t
}
