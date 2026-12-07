-- expect: E001 Long:0 Unexpected a type parameter is one upper-case letter, got "Item"
-- expect: E001 Lower:0 Unexpected expected "=", got "t"
-- expect: E001 f:0 Unexpected a type argument is one word: write (opt ...) in parentheses
-- expect: E001 g:0 Unexpected expected ")", got the end of the line
-- expect: E001 h:0 Unexpected expected a type, got ")"
-- Generic types, the syntax (lang.md 2, "Types"): a parameter is one
-- upper-case letter, and an argument one word or a type in parentheses.
type Long Item = rec v Item
type Lower t = rec v int
fn f a Pair opt int
fn g a Pair (opt int
fn h a Pair ()
