-- expect: E008 a:1 Type expected a block for (fn T -> T)
-- expect: E008 b:1 Type expected a block for (fn T -> T)
-- expect: E008 c:1 Type expected a block for (fn T -> T)
-- expect: E009 d:1 Arity app takes 2 arguments, got 1
-- A call whose block argument is no block, or whose count is wrong, fails
-- before its arguments are read: "it" outside a block (a) and an unknown
-- name (b, d) are not told beside it.
fn app x T, f (fn T -> T) -> T = f x
fn a = { let _ = app 1 it }
fn b = { let _ = app 1 nope }
fn c = { let _ = app 1 2 }
fn d -> int = app nope
fn main = { a (); b (); c (); print (d ()) }
