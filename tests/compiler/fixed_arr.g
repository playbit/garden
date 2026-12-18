-- run: 5 -123 0 456
-- run: 5 -123 -32768 456
-- run: 5 -123 0 456
fn change xs arr 5 i16, i int -> arr 5 i16 = {
  var ys = xs
  ys[i] = -32768
  ys
}

fn report xs arr 5 i16 = {
  print xs.len " " xs[0] " " xs[2] " " xs[4] "\n"
}

fn main = {
  var xs = arr 5 i16
  xs[0] = -123
  xs[4] = 456
  report xs
  let ys = change xs 2
  report ys
  report xs
  exit 0
}
