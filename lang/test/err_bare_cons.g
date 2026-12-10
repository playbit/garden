-- expect: E008 main:1 Type a construction names its type here: only a function's argument at a parameter of a named type leaves it out
-- expect: E008 main:2 Type a construction names its type here: only a function's argument at a parameter of a named type leaves it out
-- expect: E008 main:3 Type a construction names its type here: only a function's argument at a parameter of a named type leaves it out
-- expect: E008 main:4 Type a construction names its type here: only a function's argument at a parameter of a named type leaves it out
-- expect: E008 main:5 Type a construction names its type here: only a function's argument at a parameter of a named type leaves it out
-- A construction that names no type is a function's argument where the
-- parameter's declared type is a name (lang.md 2, "Expressions and
-- statements"), which it constructs; anywhere else it names its type:
-- bound by let, at a parameter of a type word or a type variable, where
-- a parameter takes a block, and as a field's value.
type Box = rec w int, h int

fn count n int -> int = n

fn same x T -> T = x

fn each body (fn) = { body () }

fn area b Box -> int = b.w * b.h

fn main = {
  let b = { w = 1, h = 2 }
  let c = count { w = 1, h = 2 }
  let d = same { w = 1, h = 2 }
  each { w = 1, h = 2 }
  let e = area Box { w = { w = 1, h = 2 } }
  print b.w + c + d.w + e
}
