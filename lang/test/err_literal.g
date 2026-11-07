-- expect: E010 g:1 Literal 300 does not fit byte
-- expect: E010 h:1 Literal 1.5 is not int
-- expect: E010 k:1 Literal None fits no context
-- expect: E010 m:1 Literal -1 does not fit u64
-- A literal that fits no context (lang.md 2, "Lexical").
fn f a byte -> byte = a;
fn g -> byte = f 300;
fn h -> int = 1.5;
fn k = { let x = None; };
fn m -> u64 = -1;
