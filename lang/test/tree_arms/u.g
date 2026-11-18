fn good k lib.Kind -> int = match k {
  lib.One => 1
  lib.Two n => n + 1
}

fn main = { exit (good lib.Two { 41 }) }

-- No Two is in sight of u.
fn none k lib.Kind -> int = match k {
  lib.One => 1
  Two n => n
}

-- A qualified Some is no opt constructor.
fn some o opt int -> int = match o {
  lib.Some v => v
  None => 0
}
