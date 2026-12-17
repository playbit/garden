-- run: 24 bc
fn change xs view int = { xs[1] = 17 }
fn sum xs slice int -> int = {
  var n = 0
  for i in 0..xs.len { n = n + xs[i] }
  n
}
fn sub xs str -> str = xs[1..3]
fn main = {
  var v = arr 5 int
  v[0] = 7
  change v[2..5]
  print (sum v) " " (sub "abcd") "\n"
}
