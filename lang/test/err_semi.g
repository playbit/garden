-- expect: E001 other:2 Unexpected expected an expression, got the keyword "else"
-- expect: E001 written:2 Unexpected expected an expression, got the keyword "else"
-- expect: E001 argument:1 Unexpected a block argument with no parameters in an if's condition takes parentheses: if (f { ... }) then
-- expect: E001 variant:1 Unexpected after an upper-case name a "{" begins a construction: write then before the branch
-- expect: E001 sum:2 Unexpected expected an expression, got "+"
-- expect: E001 group:1 Unexpected expected ")", got the end of the line
-- expect: E001 call:3 Unexpected expected an expression, got ";"
-- expect: E001 Unit:0 Unexpected expected the end of the line or ";", got the keyword "fn"
-- expect: E001 two:1 Unexpected expected the end of the line or ";", got the keyword "fn"
-- Semicolons (lang.md 2): a line's end after a token that can end a
-- statement ends it, whatever the next line begins with but else. A ";"
-- the text writes ends an if before an else too. In an if's condition a
-- "{" ends it and begins the then branch, so a block argument with no
-- parameters there needs parentheses, but after an upper-case name it
-- begins a construction, an enum variant's too.
fn other x int -> int = {
  if x == 0 then { 1 };
  else { 2 }
}
fn written x int -> int = { if x == 0 then 1; else 2 }
fn argument -> bool = { if yes { true } then true else false }
fn yes f (fn -> bool) -> bool = f ()
type Kind = enum Ok | Bad
fn variant k Kind -> int = { if k == Ok { 1 } else { 2 } }
fn sum x int -> int = {
  x
    + 1
}
fn group x int -> int = (x
  + 1)
fn call x int -> int = {
  min x
    1
  ; x
}
type Unit = rec
fn skipped -> int = 1
fn two -> int = 1 fn three -> int = 2
fn last -> int = 1
