-- run: lo
-- run: hi
-- run: base
-- run: fail:1 slice out of bounds
-- run: (a fault record)
-- Evaluate both bounds before the length check. Discarding the range
-- must preserve its failure ahead of the second possible failure.
fn bound tag str, x int -> int = { write tag; x }

fn base -> str = { write "base\n"; "garden" }
fn fail i int, j int = {
  let _ = (base ())[(bound "lo\n" i)..(bound "hi\n" j)]
  assert false
}

fn main = { fail 5 3 }
