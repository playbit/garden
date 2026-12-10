-- expect: E008 main:1 Type Kind is an enum: construct one of its variants
-- expect: E006 main:2 Duplicate field w is given twice
-- expect: E008 main:3 Type no field nope in Box
-- expect: E008 main:4 Type expected Box, got a block
-- A construction that names no type is checked as one that names the type
-- its parameter's declared type names, and its messages name that type:
-- an enum, a field given twice, a field the record lacks. Braces of more
-- than one statement at a parameter that takes a value are a block.
type Box = rec w int, h int

type Kind = enum A | B

fn kind k Kind -> int = 0

fn area b Box -> int = b.w * b.h

fn main = {
  let e = kind { w = 1, h = 2 }
  let f = area { w = 1, w = 2 }
  let g = area { nope = 1 }
  let h = area { w = 1; h }
  print (e + f + g + h)
}
