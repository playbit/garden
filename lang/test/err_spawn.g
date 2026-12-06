-- expect: E008 f:1 Type spawn cell starts a function with no result, got int
-- expect: E008 g:2 Type spawn cell starts a function with no block parameter
-- expect: E008 h:1 Type spawn cell starts a function of the program; a prog is started by spawn prog
-- spawn's refusals in the checker (lang.md 4, "Actors"): the function is
-- the main of a cell, so it has no result, which nobody could await, and
-- takes no block, which could not run in another cell; and it is a
-- function of the program, not a builtin.
fn one -> int = 1
fn each xs view int, f (fn int) = { for x in xs { f x; }; }
fn f = { let c = try spawn cell one; }
fn g = { let xs = arr 4 int; let c = try spawn cell each xs { print it "\n"; }; }
fn h = { let c = try spawn cell exit 0; }
