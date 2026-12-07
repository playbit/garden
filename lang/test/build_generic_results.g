-- expect: ok
-- run: 2 1 1 2 4 3 5 6 7 1
-- A block's results at a generic fn type (lang.md 2, "Definitions"): each
-- is a value where it stands and takes a value's implicit conversions,
-- here an int as an opt int, after the last type variable as before it, at
-- the block's end and at a return in the block.
fn after body (fn int -> T, opt int) -> T = {
  let x, o = body 1
  if let n = o then print n " "
  x
}
fn before body (fn int -> opt int, T) -> T = {
  let o, y = body 1
  if let n = o then print n " "
  y
}
fn around body (fn int -> opt int, T, opt int, opt int) -> T = {
  let a, x, b, c = body 1
  if let n = a then print n " "
  if let n = b then print n " "
  if let n = c then print n " "
  x
}
fn main = {
  print (after { it, 2 }) " "
  print (before { it, 2 }) " "
  print (after {
    if it > 0 then { return it + 2, 4 }
    it, 0
  }) " "
  print (around { 5, it, 6, 7 }) "\n"
  exit 0
}
