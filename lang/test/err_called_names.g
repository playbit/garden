-- expect: E008 alias:1 Type Whole is a type, not a function
-- expect: E008 record:1 Type Pair is a type, not a function
-- expect: E008 variant:1 Type Words is constructed with { }
-- expect: E008 bare:1 Type Words is constructed with { }
-- expect: E008 empty:1 Type Blank is constructed with { }
-- expect: E008 generic:1 Type Leaf is constructed with { }
-- expect: E008 generic_bare:1 Type Leaf is constructed with { }
-- expect: E008 constant:1 Type COUNT is a type, not a function
-- expect: E008 value:1 Type Pair is a type, not a value
-- expect: E008 alias_value:1 Type Whole is a type, not a value
-- What a call or a value names that is a type or a variant with fields.
type Whole = int
type Pair = rec a int
type Text = enum Words s str | Blank
type Tree T = enum Leaf v T | Empty
const COUNT int = 3
fn alias -> int = Whole 2
fn record -> Pair = Pair 2
fn variant -> Text = Words "x"
fn bare -> Text = Words
fn empty -> Text = Blank 1
fn generic -> Tree int = Leaf 1
fn generic_bare -> Tree int = Leaf
fn constant -> int = COUNT 1
fn value -> Pair = Pair
fn alias_value -> int = Whole
