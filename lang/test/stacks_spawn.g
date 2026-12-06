-- expect: ok
-- stacks: stacks 1
-- stacks: fn fill 0..0 v=0
-- stacks: fn helper 0..1 v=0 w=1
-- stacks: fn main none
-- A spawn is no call (lang.md 3, "Stacks are a coroutine's"): a function
-- that spawn coro starts and that is also spawned runs on stacks of its own in
-- this cell, and its callees begin where it does, as if it were not
-- spawned; a spawn's record sits beside the calls (lang/check.c).
fn fill n int -> int = { var v = buffer int; for i in 0..n { push v i }; v.len }
fn helper n int = { var v = buffer int; push v n; var w = buffer int; push w n; print (fill n) v.len w.len "\n" }
fn main = { let t = spawn coro helper 3; let _ = await t; let _ = try spawn cell helper 4; exit 0 }
