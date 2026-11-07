-- expect: E005 f:0 UnknownType "foo" is not a type
-- expect: E001 f:0 Unexpected expected a type, got ";"
-- expect: E001 f:0 Unexpected expected a count, got "int"
-- expect: E001 f:0 Unexpected expected a type, got ";"
-- expect: E001 f:0 Unexpected expected "fn", got "int"
-- expect: E001 f:0 Unexpected expected a type, got ")"
-- expect: E001 f:0 Unexpected expected a type, got ";"
-- expect: E001 f:0 Unexpected expected ")", got ";"
-- expect: E001 f:0 Unexpected expected ";", got "Int"
-- expect: E001 f:0 Unexpected expected a count, got "x"
-- Types: fixed-arity prefix words.
fn f a foo;
fn f a vec;
fn f a fix int;
fn f a fix 4;
fn f a (int);
fn f a (fn int -> );
fn f -> ;
fn f a (fn int;
fn f a Int Int;
fn f a bound x byte;
