-- expect: E007 f:1 Unresolved g (pending)
-- expect: E005 h:0 UnknownType "Foo" is not a type
-- expect: E007 k:1 Unresolved Bar (pending)
-- Names that resolve to nothing.
fn f -> int = g 1
fn h a Foo = { }
fn k -> int = { let x = Bar { 1 }; 0; }
