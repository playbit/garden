-- expect: E017 f:1 Recursion f -> g -> f
-- expect: E017 h:1 Recursion h -> h
-- expect: E017 outer:1 Recursion outer -> each -> outer
-- expect: E017 repeat:1 Recursion repeat -> repeat
-- No recursion (lang.md 3): a cycle in the call graph, through a call, a
-- spawn coro, or a block passed to another function.
fn f n int -> int = g n
fn g n int -> int = f n
fn h n int -> int = { let t = spawn coro h n; try await t; }
fn each xs view int, body (fn int) = { for x in xs { body x; }; }
fn outer xs view int = { each xs { outer xs; }; }
fn repeat f (fn) = { repeat { f () } }
fn start = { repeat { print 1 } }
