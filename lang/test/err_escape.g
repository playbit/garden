-- expect: E015 f:1 Escape a block with parameters is a function value, which is only an argument
-- expect: E015 g:1 Escape keep is a function, not a value
-- expect: E015 i:1 Escape f is a function, not a value
-- A block is a function value that cannot escape (lang.md 2): it is only an
-- argument, a fn-typed parameter is only called, and a function is not a
-- value. g is checked when h calls it, so its line comes before i's.
fn f -> int = { let k = { a => a + 1; }; 0; };
fn g keep (fn int -> bool) -> int = { let k = keep; 0; };
fn h -> int = g { it > 0; };
fn i -> int = { let m = f; 0; };
