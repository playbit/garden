-- run: 24 bc
fn change xs view int = { xs[1] = 17 }
fn sum xs slice int -> int = {
  var n = 0
  for i in 0..xs.len { n = n + xs[i] }
  n
}
fn sub xs str -> str = xs[1..3]
type Entry = rec key int, name str

fn swap rows view Entry, words view str = {
  let saved = rows[1]
  rows[1] = rows[0]
  rows[0] = saved
  words[0] = words[1]
  assert words[0].len == 21 && words[0][20] == 120
}

fn main = {
  var rows = buffer Entry
  push rows Entry { 7, "small" }
  push rows Entry { 9, "abcdefghijklmnopqrstx" }
  var words = buffer str
  push words "short"
  push words rows[1].name
  swap rows words
  assert rows[1].key == 7 && rows[1].name.len == 5
  assert rows[0].key == 9 && rows[0].name.len == 21 && rows[0].name[20] == 120
  assert words[0].len == 21 && words[0][20] == 120
  var v = arr 5 int
  v[0] = 7
  change v[2..5]
  print (sum v) " " (sub "abcd") "\n"
}
