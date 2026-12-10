-- expect: ok
-- run: 6 3 0 30 2 11 7 4
-- A construction as a function's argument may leave out its type's name
-- where the parameter's declared type is a name (lang.md 2, "Expressions
-- and statements"): the callee's signature makes the braces a construction
-- of that type, "{ }" and "{ f = x }" too, which a parameter that takes a
-- fn reads as a block. At an instance of a generic type; after an argument
-- that is an upper-case name, in parentheses; over lines, each field ending
-- in a comma; a field's value that is such an argument itself.
type Box = rec w int, h int, gap int

type Pair A B = rec a A, b B

const N int = 2

fn area b Box -> int = b.w * b.h + b.gap

fn boxed b Box, body (fn) -> int = {
  body ()
  area b
}

fn scaled n int, b Box -> int = n * area b

fn first p Pair int str -> int = p.a + p.b.len

fn main = {
  var total = 0
  let a = boxed { w = 2, h = 3 } { total = total + 1 }
  let b = boxed { gap = 3 } { total = total + 1 }
  let c = boxed { } { }
  let d = scaled N ({ w = 3, h = 5 })
  let e = boxed {
    w = 1,
    h = 7,
  } { }
  let f = boxed { w = area { w = 2, h = 2 }, h = 1 } { }
  print a " " b " " c " " d " " total " " (first { a = 7, b = "four" }) " " e " " f "\n"
  exit 0
}
