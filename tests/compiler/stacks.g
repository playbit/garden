-- run: 5000 3 5002
-- run: 5001 77 5002 5000
-- run: 0 1 233
-- run: garden gardens
-- run: 2 1 2
-- Check slot lifetime across a nested call. The two calls to make use
-- the same slots. Each result must be copied before the next call.
fn make n int -> buffer int = {
  var xs = buffer int
  for i in 0..n { push xs (i + 3) }
  xs
}

fn append xs buffer int -> buffer int = {
  var ys = xs
  push ys 77
  ys
}

fn extend n int -> buffer int = append (make n)

fn edit xs ref arr byte = { xs[0] = 103 }

-- The value expression pushes before the outer push takes its slot.
fn first xs ref buffer int -> int = { push xs 1; 2 }

fn reset xs ref buffer int = { xs = buffer int }

fn main = {
  var a = make 5000
  let b = extend 5000
  print a.len " " a[0] " " a[4999] "\n"
  let tail = copy b[4999..5001]
  print b.len " " b[5000] " " tail[0] " " a.len "\n"
  reset a
  assert a.len == 0
  push a 23
  assert a[0] == 23
  trim a
  print a.len " "
  push a 233
  print a.len " " a[0] "\n"
  var text = copy "Garden"
  edit text
  write text
  print " " text "s\n"
  order ()
  exit 0
}

fn order = {
  var v = buffer int
  push v (first v)
  print v.len " " v[0] " " v[1] "\n"
}
