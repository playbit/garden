-- An app.

-- A helper that the name helper in a comment and a local named helper do
-- not refer to. Is that so?
fn helper -> int = 2

global total int = lib.scale 1

fn area s lib.Shape -> int = match s {
  lib.Circle r => r * lib.FACTOR
  lib.Dot => 0
}

-- The program. The helper of this comment is no reference, and the local
-- named helper in it is none.
fn main = {
  total = lib.scale (helper ()) + lib.deep.twice 1
  let n = {
    let helper = 3
    helper + 1
  }
  let w = lib.widen lib.Circle { 2 }
  exit (total + n + w.a + area w.d + base ())
}
