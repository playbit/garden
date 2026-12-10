-- The short form writes a construction without its type's name where it is
-- a function's argument at a parameter of that type and its fields are
-- named, which is how braces read back there (docs/lang.md 2, "Expressions
-- and statements"); the full form writes the name. After an upper-case
-- name the braces are in parentheses, since "N {" begins a construction of
-- N. One with a positional field, and one that is no argument, keep it.

type Box = rec w int, h int

type Pair A B = rec a A, b B

const N int = 2

fn area b Box -> int = b.w * b.h

fn scaled n int, b Box -> int = n * area b

fn first p Pair int int -> int = p.a + p.b

fn main = {
  let a = area Box { w = 2, h = 3 }
  let b = area Box { 2, 3 }
  let c = scaled N Box { w = 1, h = 1 }
  let box = Box { w = 4, h = 1 }
  let d = area Box { w = area Box { w = 1, h = 1 }, h = 2 }
  let e = first Pair { a = 1, b = 2 }
  let f = area Box { w = 5 }
  let g = area Box { }
  exit (a + b + c + area box + d + e + f + g)
}
