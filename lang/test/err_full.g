-- expect: E001 ?:0 Unexpected expected a name, got "@"
-- expect: E001 g:0 Unexpected expected a type's full name, got "int"
-- expect: E001 h:1 Unexpected expected a name, got "@"
-- expect: E002 i:1 Lexical bad character "@"
-- expect: E002 j:1 Lexical bad character "@"
-- expect: E001 k:1 Unexpected expected a field name, got "@"
-- expect: E001 l:1 Unexpected expected a name, got the keyword "fn"
-- expect: E002 m:0 Lexical bad character "@"
-- expect: E001 n:1 Unexpected expected "," or "}", got "="
-- An "@" stands directly before a full name where a reference to a
-- definition may (lang.md 2, "A full name is the language's") and nowhere
-- else: not where a name is defined or bound, not before a primitive type,
-- a field, a keyword or a number, not apart from its name, and not before
-- a field's name in a construction.
fn @f = 1;
fn g x @int = 1;
fn h = { let @x = 1; x; };
fn i -> int = @ g;
fn j -> int = @1;
fn k -> int = g.@h;
fn l -> int = @fn;
fn m x arr @4 byte = 1;
type Pair = rec a int, b int;
fn n -> int = Pair { @a = 1, b = 2 }.a;
