-- run: value
-- run: index
-- run: fail:2 index out of bounds
-- run: (a fault record)
-- The value side effect precedes computing and checking the place.
fn index x int -> int = { write "index\n"; x }
fn value -> i16 = { write "value\n"; 15 }

fn fail i int = {
  var xs = arr 2 i16
  xs[index i] = value ()
  write "after\n"
}

fn main = { fail 2 }
