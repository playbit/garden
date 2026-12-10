-- Definitions to show at a width.

-- A capability: three fields, which a file keeps on one line.
type Capability = rec handle int, kind buffer 64 byte, rights buffer 64 byte

-- A shape.
type Shape = enum Dot | Circle radius int | Rect width int, height int

type Item = rec id int, weight int

-- The area of a shape, scaled and moved.
fn area shape Shape, scale int, offset int -> int = match shape {
  Dot => offset
  Circle radius => radius * radius * scale + offset
  Rect width height => width * height * scale + offset
}

fn make id int, weight int -> Item = Item { id = id, weight = weight + BASE }

-- A sum of a, b and c, or 0 when it is out of range.
fn total a int, b int, c int -> int = {
  let sum = a * 1000 + b * 100 + c * 10 + a * b * c
  if sum > 1000000 && sum < 2000000 || sum == 42 then return sum else return 0
}

-- A variant with more fields than a narrow line holds.
type Wide = enum Small | Big alpha int, beta int, gamma int, delta int

fn pick item Item, limit int -> int = if item.weight > limit then item.id else 0

-- A construction among a call's arguments, not the last.
fn first -> int = pick { id = 12345, weight = 2000000 } 100
