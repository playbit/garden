-- expect: E002 bad:1 Lexical bad character "@"
-- expect: E002 num:1 Lexical bad number "12aB"
-- expect: E002 key:1 Lexical bad number "12then"
-- expect: E002 hexunit:1 Lexical bad number "0x12px"
-- expect: E002 hexfull:1 Lexical a hexadecimal number takes no unit
-- expect: E002 count:0 Lexical a number takes a unit in an expression alone
-- expect: E002 Tagged:0 Lexical a number takes a unit in an expression alone
-- expect: E002 hex:1 Lexical bad number "0x"
-- expect: E002 word:1 Lexical bad word "camelCase"
-- expect: E002 under:1 Lexical bad character "_"
-- expect: E002 tilde:1 Lexical bad character "~"
-- expect: E002 str:1 Lexical unterminated string
-- Lexical errors (lang.md 2, "Lexical"): one per definition. A word
-- directly after a decimal number is its unit, so only what is no name
-- there is a bad number: a word that runs into a capital, a keyword, and
-- anything after hex digits. An "@" after hex digits is no unit either,
-- and a count or a tag takes none.
fn bad = a @ b
fn num = 12aB
fn key = 12then
fn hexunit = 0x12px
fn hexfull = 0x12@px
global count arr 4Foo
type Tagged = enum u32 One#1x
fn hex = 0x
fn word = camelCase
fn under = snake_case
fn tilde = ~a
fn str = "unterminated;
fn after = 1
