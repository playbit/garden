-- expect: ok
-- run: 1 4 1 0 5 1 4 3 4 0 4 4 3 4 3 7
-- An opt of a reference is the reference, null for None (lang.md 3), and a
-- value becomes its Some by the conversion that makes the reference
-- (lang.md 2): an arr or a buffer where an opt view T is wanted is a view
-- of the whole, and a writable place at an opt ref T parameter its ref. At
-- a block's result, a return in the block, a part of a block's two
-- results, a function's result, a branch, an argument, a field, an
-- assigned value, a pushed element and a return from the function.
type Hold = rec v opt view byte, n int
global gbuf arr 3 byte
fn size v opt view byte -> int = if let w = v then w.len else 0
fn sb body (fn int -> opt view byte) -> int = size (body 1)
fn sb2 body (fn int -> int, opt view byte) -> int = {
  let n, v = body 1
  n + size v
}
fn sbg body (fn int -> opt view byte, T) -> int = {
  let v, _ = body 1
  size v
}
fn sbt body (fn int -> T, opt view byte) -> int = {
  let _, v = body 1
  size v
}
fn whole -> opt view byte = gbuf
fn pick c bool, a ref arr 4 byte -> opt view byte = if c then a else None
fn once body (fn int) = body 0
fn early a ref arr 3 byte -> opt view byte = {
  once { return a from early }
  None
}
fn set r opt ref int = { if let p = r then p = 7 }
fn main = {
  var buf = buffer byte
  push buf 1
  var a = arr 4 byte
  print (sb { buf }) " " (sb { a }) " " (sb { return buf }) " " (sb { None }) " "
  print (sb2 { it, a }) " " (sbg { buf, it }) " " (sbt { it, a }) " " (size (whole ())) " "
  print (size (pick true a)) " " (size (pick false a)) " " (size a) " "
  var h = Hold { a, 1 }
  print (size h.v) " "
  h.v = gbuf
  print (size h.v) " "
  var vs = buffer opt view byte
  push vs a
  print (size vs[0]) " " (size (early gbuf)) " "
  var x = 1
  set x
  print x "\n"
  exit 0
}
