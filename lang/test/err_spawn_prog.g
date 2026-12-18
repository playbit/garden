-- expect: E008 cellprog:1 Type spawn cell starts a function of the program; a prog is started by spawn prog
-- expect: E009 noend:1 Arity a program spawn takes one argument
-- expect: E008 notprog:2 Type spawn prog takes a main function, a prog or a program capability
-- expect: E008 coroprog:1 Type spawn coro starts a function of the program
-- expect: E008 reversed:2 Type expected wchan int, got rchan int
-- What follows spawn prog (lang.md 4, "Cells"): the name of a program's
-- main, which stands for prog f, or a value of type prog T, told apart by
-- name lookup, then its argument; a prog goes after spawn prog alone.
fn reader w wchan int = { try send w 1 }
fn cellprog p prog wchan int = { let _ = try spawn cell p }
fn noend = { let _ = try spawn prog reader }
fn notprog = { let x = 1; let _ = try spawn prog x }
fn coroprog p prog wchan int = { let t = spawn coro p; await t }
fn reversed = { let _, input = channel int; let _ = try spawn prog reader input }
