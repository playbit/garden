-- expect: E009 g:1 Arity f takes 2 arguments, got 1
-- expect: E009 h:1 Arity Item takes 2 fields, got 1
-- expect: E009 k:1 Arity 2 values for 1 name
-- expect: E009 n:1 Arity the block takes 2 names, got 1
-- expect: E009 p:1 Arity print takes at most 32 arguments, got 33
-- Counts: arguments, fields, results, block names, a print's arguments.
type Item = rec id int, w float;
fn f a int, b int -> int = a + b;
fn g -> int = f 1;
fn h -> Item = Item { 1 };
fn two -> int, int = 1, 2;
fn k -> int = { let x = two (); x; };
fn fold xs view int, f (fn int, int -> int) -> int = 0;
fn n xs view int -> int = fold xs { a => a; };
fn p = { print 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33; };
