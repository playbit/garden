-- expect: E005 area:0 UnknownType "Missing" is not a type
-- expect: E007 main:1 Unresolved nope (pending)
-- expect: E008 main:2 Type a construction names its type here: only a function's argument at a parameter of a named type leaves it out
-- A construction that names no type, at a callee or a parameter's type
-- that names nothing: that name's error is said where it stands, before
-- anything about the braces.
fn area b Missing -> int = 0

fn main = {
  let a = nope { w = 1, h = 2 }
  let b = area { w = 1, h = 2 }
  exit (a + b)
}
