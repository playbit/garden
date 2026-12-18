-- run: full:4 buffer full
-- run: (a fault record)
fn full = {
  var xs = buffer 2 int
  push xs 1
  push xs 2
  push xs 3
  assert false
}

fn main = { full () }
