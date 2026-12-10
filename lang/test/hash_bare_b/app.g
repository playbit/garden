-- hash_bare_a with the constructions' type names left out: each is the
-- lib.Box its parameter names, not app's own Box, and the full form writes
-- @lib.Box.

type Box = rec q int

fn main = {
  var n = 0
  let x = lib.boxed { w = 2, h = 3 } { n = n + 1 }
  let y = lib.area { gap = 1 }
  exit (x + y + n)
}
