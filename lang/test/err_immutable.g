-- expect: E014 f:2 Immutable x is a let
-- expect: E014 g:1 Immutable a is a parameter
-- expect: E014 h:2 Immutable s is a let
-- expect: E014 k:2 Immutable xs is a let
-- expect: E014 m1:2 Immutable x is a let
-- expect: E014 m2:2 Immutable x is a let
-- expect: E014 m3:1 Immutable x is a parameter
-- expect: E014 received:1 Immutable item is a let
-- expect: E008 range:1 Type for var needs a receive channel
-- A let and a parameter are immutable, through fields too, and are not
-- referenced; a ref parameter, and an opt ref one, takes a writable place
-- (lang.md 2).
type Item = rec id int, w float
fn f = { let x = 1; x = 2; }
fn g a int = { a = 2; }
fn h = { let s = Item { 1, 0 }; s.w = 2; }
fn grow xs ref buffer int = { push xs 1; }
fn k = { let xs = buffer int; grow xs; }
fn m1 = { let x = 1; let _ = ref x; }
fn maybe p opt ref int = { if let q = p then q = 2 }
fn m2 = { let x = 1; maybe x; }
fn nested p opt opt ref T = { }
fn m3 x int = nested x
fn writable = { var x = 1; nested x; }
fn take x opt opt ref int = { }
fn both c bool = take (if c then { return } else { return })
fn divergent = take (loop { })
fn received rx rchan Item = { for item in rx { item.id = 1 } }
fn range = { for var i in 0..1 { assert i == 0 } }
