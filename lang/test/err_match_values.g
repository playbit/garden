-- expect: E012 nodefault:1 NonExhaustive int missing _
-- expect: E006 twice:1 Duplicate 2 is matched twice
-- expect: E006 hex:1 Duplicate 0x10 is matched twice
-- expect: E006 constant:1 Duplicate K is matched twice
-- expect: E006 useless:1 Duplicate _ is matched twice: every case of Kind has an arm
-- expect: E006 joined:1 Duplicate Two is matched twice
-- expect: E009 binds:1 Arity a value binds no name
-- expect: E008 floats:1 Type match on float
-- expect: E008 strs:1 Type match on str
-- expect: E008 bools:1 Type match on bool
-- expect: E008 number:1 Type 1 is not a variant of Kind
-- expect: E008 variant:1 Type expected int, got Kind
-- expect: E008 wrongtype:1 Type expected int, got u32
-- expect: E010 range:1 Literal 300 does not fit byte
-- expect: E008 typename:1 Type Kind is a type, not a value
-- expect: E009 fields:1 Arity the arm binds 0 names, the variant has 1 fields
-- A match on a number (lang.md 2, "Expressions and statements"): it has
-- _, each value once, its heads literals and constants of the number's
-- type that bind no names; a float, a str or a bool is no number to
-- match. On an enum a _ stands for some case, and an arm of several heads
-- names variants without fields.
type Kind = enum One | Two | Three
type Shape = enum Dot | Circle r float
const K int = 2
const U u32 = 3
fn nodefault i int -> int = match i {
  0 => 1
  1 => 2
}
fn twice i int -> int = match i {
  2 => 1
  2 => 2
  _ => 0
}
fn hex i int -> int = match i {
  16 => 1
  0x10 => 2
  _ => 0
}
fn constant i int -> int = match i {
  2 => 1
  K => 2
  _ => 0
}
fn useless k Kind -> int = match k {
  One => 1
  Two | Three => 2
  _ => 0
}
fn joined k Kind -> int = match k {
  One | Two => 1
  Two | Three => 2
}
fn binds i int -> int = match i {
  K x => x
  _ => 0
}
fn floats f float -> int = match f { _ => 0 }
fn strs s str -> int = match s { _ => 0 }
fn bools b bool -> int = match b { _ => 0 }
fn number k Kind -> int = match k {
  1 => 1
  _ => 0
}
fn variant i int -> int = match i {
  One => 1
  _ => 0
}
fn wrongtype i int -> int = match i {
  U => 1
  _ => 0
}
fn range b byte -> int = match b {
  300 => 1
  _ => 0
}
fn typename i int -> int = match i {
  Kind => 1
  _ => 0
}
fn fields s Shape -> int = match s { Dot | Circle => 1 }
