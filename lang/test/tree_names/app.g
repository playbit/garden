type Pair = rec a int, b int

-- A qualified type, and arms that name another namespace's constructors.
fn area s lib.Shape -> int = match s {
  lib.Circle r => r * r * lib.FACTOR
  lib.Dot => 0
}

fn helper -> int = 2

-- Qualified names of every kind, a sibling through the enclosing namespace
-- (lib is the root's), and a local named as a namespace: inside the block
-- lib is the Pair and lib.a its field.
fn main = {
  var buf = arr lib.FACTOR byte
  buf[0] = 7
  lib.count = lib.scale (helper ()) + lib.deep.twice 1 + area lib.Circle { 2 } + area lib.Dot
  let n = {
    let lib = Pair { 1, 2 }
    lib.a + lib.b
  }
  exit (lib.count + n + int buf[0] + base ())
}
