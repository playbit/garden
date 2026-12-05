-- expect: E008 cellprog:1 Type spawn cell starts a function of the program; a prog is started by spawn prog
-- expect: E009 noend:1 Arity a program spawn takes one channel end
-- expect: E008 notprog:2 Type spawn prog takes the main function of a program or a prog
-- expect: E008 coroprog:1 Type spawn coro starts a function of the program
-- What follows spawn prog (lang.md 4, "Actors"): the name of a program's
-- main, which stands for prog f, or a value of type prog T, told apart by
-- name lookup, then one channel end; a prog goes after spawn prog alone.
fn reader = { let w, _ = endpoint int; try send w 1 }
fn cellprog p prog int = { let _ = try spawn cell p }
fn noend = { let _ = try spawn prog reader }
fn notprog = { let x = 1; let _ = try spawn prog x }
fn coroprog p prog int = { let t = spawn coro p; await t }
