-- expect: E005 A:0 UnknownType "N" is not a type
-- expect: E010 B:0 Literal Item is not a count from 1 to 4294967295: a literal or a constant
-- expect: E005 C:0 UnknownType "N" is not a type
-- expect: E008 f:1 Type arr Item has no empty value: an arr without a count is sized where it is made
-- expect: E005 g:1 UnknownType "DEPTH" is not a type
-- expect: E008 h:1 Type expected a type
-- expect: E009 k:1 Arity channel has too many arguments
-- expect: E008 m1:2 Type buffer is not a function
-- expect: E010 D:0 Literal n is not a count from 1 to 4294967295: a literal or a constant
-- expect: E010 p:2 Literal n is not a count from 1 to 4294967295: a literal or a constant
-- expect: E010 q:2 Literal n is not a count from 1 to 4294967295: a literal or a constant
-- expect: E010 r:1 Literal ZERO is not a count from 1 to 4294967295: a literal or a constant
-- expect: E005 s:2 UnknownType "item" is not a type
-- expect: E010 t:2 Literal n is not a count from 1 to 4294967295: a literal or a constant
-- What a count after arr and buffer may not be (lang.md 2, "Types";
-- docs/lang_plan.md A11). In a type a constant with no type after it is
-- read as the element type, and a type with a type after it as the count;
-- where a type is written as an expression a constant is the count, so a
-- constant where the element type stands is none, and a type is the
-- element, so the depth after it is the channel's. An arr without a count
-- has no empty value, and a local named buffer, which a type leaves
-- alone, hides the empty value at a call's head as it hides a builtin.
-- A lower-case name that is no type word, with a type after it, is meant
-- as the count, since no type is such a name, and is refused as none, in
-- a type and in an expression, the type still ending at its element
-- (D, p, q), str among the type words (t); a constant refused as a count
-- ends there too (r). A constant
-- after such a name is no type but a depth, so the name is the element
-- type, a type's name mistyped, and refused as no type (s).
const N int = 3
const DEPTH int = 2
const ZERO int = 0
type Item = rec id int
type A = rec xs arr N
type B = rec xs arr Item Item
type C = rec xs buffer N deprecated
fn f = { let x = arr Item; }
fn g = { let tx, rx = channel arr N DEPTH; drop tx; drop rx; }
fn h = { let x = buffer N; }
fn k = { let tx, rx = channel arr Item N Item; drop tx; drop rx; }
fn m1 = { let buffer = 7; var b = buffer int; }
type D = rec xs arr n byte
fn p = { let n = 3; let tx, rx = channel arr n Item; drop tx; drop rx; assert n == 3; }
fn q = { let n = 3; var a = arr n Item; assert n == 3; }
fn r = { let tx, rx = channel arr ZERO Item; drop tx; drop rx; }
fn s = { let item = 3; let tx, rx = channel arr item DEPTH; drop tx; drop rx; assert item == 3; }
fn t = { let n = 3; var a = arr n str; assert n == 3; }
