-- expect: E009 g:1 Arity f takes 2 arguments, got 1
-- expect: E009 h:1 Arity Item takes 2 fields, got 1
-- expect: E009 k:1 Arity 2 values for 1 name
-- expect: E009 m:1 Arity Item needs field w
-- expect: E009 n:1 Arity the block takes 2 names, got 1
-- Counts: arguments, fields, results, block names.
type Item = rec id int, w float;
fn f a int, b int -> int = a + b;
fn g -> int = f 1;
fn h -> Item = Item { 1 };
fn two -> int, int = 1, 2;
fn k -> int = { let x = two (); x; };
fn m -> Item = Item { id = 1 };
fn fold xs view int, f (fn int, int -> int) -> int = 0;
fn n xs view int -> int = fold xs { a => a; };
