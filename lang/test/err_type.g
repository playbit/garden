-- expect: E005 f:0 UnknownType "foo" is not a type
-- expect: E001 f:0 Unexpected expected a type, got the end of the line
-- expect: E001 f:0 Unexpected expected a type, got the end of the line
-- expect: E001 f:0 Unexpected expected "fn", got "int"
-- expect: E001 f:0 Unexpected expected a type, got ")"
-- expect: E001 f:0 Unexpected expected a type, got ";"
-- expect: E001 f:0 Unexpected expected ")", got the end of the line
-- expect: E001 f:0 Unexpected expected the end of the line or ";", got "Int"
-- Types: fixed-arity prefix words.
fn f a foo
fn f a buffer
fn f a arr 4
fn f a (int)
fn f a (fn int -> )
fn f -> ;
fn f a (fn int
fn f a Int Int
