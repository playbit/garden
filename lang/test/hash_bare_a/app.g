-- hash_bare_a and hash_bare_b are one program, its constructions written
-- with their type's name here and without it in b: one full form, so one
-- text hash, one code hash and one C. The short form leaves the name out.

fn main = {
  var n = 0
  let x = lib.boxed lib.Box { w = 2, h = 3 } { n = n + 1 }
  let y = lib.area lib.Box { gap = 1 }
  exit (x + y + n)
}
