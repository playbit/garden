-- expect: E014 f:2 Immutable x is a let
-- expect: E014 g:1 Immutable a is a parameter
-- expect: E014 h:2 Immutable s is a let
-- expect: E014 k:2 Immutable xs is a let
-- expect: E014 m:2 Immutable x is a let
-- A let and a parameter are immutable, through fields too, and are not
-- referenced; a ref parameter takes a writable place (lang.md 2).
type Item = rec id int, w float;
fn f = { let x = 1; x = 2; };
fn g a int = { a = 2; };
fn h = { let s = Item { 1, 0 }; s.w = 2; };
fn grow xs ref buffer int = { push xs 1; };
fn k = { let xs = buffer int; grow xs; };
fn m = { let x = 1; let r = ref x; };
