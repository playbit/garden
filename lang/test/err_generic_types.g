-- expect: E006 Dup:0 Duplicate parameter T is defined twice
-- expect: E008 Id:0 Type a named type takes no parameters: a rec or an enum does
-- expect: E008 Tight:0 Type packed needs an enum, got T
-- expect: E009 few:0 Arity Pair takes 2 type arguments, got 1
-- expect: E009 many:0 Arity Box takes 1 type argument, got 2
-- expect: E009 bare:0 Arity Pair takes 2 type arguments, got 0
-- expect: E009 plain:0 Arity Px takes no type arguments
-- expect: E009 letter:0 Arity T takes no type arguments
-- expect: E011 open:1 Generic E of Result is not determined by Ok or by what it is given to
-- expect: E011 open:2 Generic T of Result is not determined by Empty or by what it is given to
-- expect: E011 open:3 Generic B of Pair is not determined by Pair or by what it is given to
-- expect: E011 twice:1 Generic T is int and str
-- expect: E008 other:1 Type expected Box float, got Box int
-- expect: E008 named:1 Type expected Box int, got Box Px
-- expect: E010 wanted:1 Literal 2.5 is not int
-- expect: E008 word:1 Type a type argument is one word: write (opt ...) in parentheses
-- expect: E008 value:1 Type expected a type
-- expect: E010 count:0 Literal Box is a generic type where a count stands: write it and its arguments in parentheses
-- expect: E009 inner:0 Arity Box takes 1 type argument, got 0
-- expect: E008 fitted:1 Type expected Pair (opt int) T, got Pair int float
-- expect: E011 apart:1 Generic T is int and Px
-- expect: E004 grow:0 Limit the instances of Grow nest deeper than 32
-- Generic types (lang.md 2, "Definitions"): a name takes as many type
-- arguments as its type has parameters, a named type has none, and a
-- construction's parameters are bound by its values or by what the place
-- wants, each to one type; an instance is its own type, whose arguments
-- are themselves, to a generic function's pattern too: no value's
-- conversion reaches inside one.
type Pair A B = rec a A, b B
type Box T = rec v T
type Result T E = enum Ok value T | Err error E | Empty
type Same T = rec a T, b T
type Id T = int
type Dup T T = rec v T
type Tight T = rec v packed T
type Grow T = rec next opt link Grow (Box T)
type Px = int
const px Px = 1
fn few p Pair int -> int = 1
fn many p Box int str -> int = 1
fn bare p Pair -> int = 1
fn plain p Px int -> int = 1
fn letter x T int -> int = 1
fn open -> int = {
  let r = Ok { 1 }
  let e = Empty
  let p = Pair { a = 1 }
  match r { Ok v => v; Err x => x; Empty => 0 }
}
fn twice -> int = { let s = Same { 1, "x" }; s.a }
fn other x Box int -> Box float = x
fn named x Box Px -> Box int = x
fn wanted -> Box int = Box { 2.5 }
fn word -> int = { let tx, rx = channel (Pair opt int) 1; 0 }
fn value -> int = { let tx, rx = channel (Pair 5 int) 1; 0 }
fn grow g ref Grow int -> int = 1
fn count b ref buffer Box int -> int = 1
fn inner p Pair Box int str -> int = 1
fn take p Pair (opt int) T -> T = p.b
fn pair p Pair T T -> T = p.a
fn fitted -> float = take Pair { 7, 2.5 }
fn apart -> int = pair Pair { 1, 2px }
