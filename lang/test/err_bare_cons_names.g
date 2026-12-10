-- expect: E005 area:0 UnknownType "Missing" is not a type
-- expect: E009 wide:0 Arity T takes no type arguments
-- expect: E005 third:0 UnknownType "N" is not a type
-- expect: E007 main:1 Unresolved nope (pending)
-- A construction that names no type, at a callee or a parameter's type
-- that names nothing: that name's error is said where it stands, and
-- nothing about the braces. A letter alone is a type variable, where
-- braces name their type (err_bare_cons); with type arguments, or a
-- definition that is no type, it is the signature's error.
const N int = 2

fn area b Missing -> int = 0

fn wide b T int -> int = 0

fn third b N -> int = 0

fn main = {
  let a = nope { w = 1, h = 2 }
  let b = area { w = 1, h = 2 }
  let c = wide { w = 1, h = 2 }
  let d = third { w = 1, h = 2 }
  exit (a + b + c + d)
}
