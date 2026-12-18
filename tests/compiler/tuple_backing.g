-- run: tuple backing: 6 17 19
fn worker -> int = {
  {
    var rows = buffer int
    for i in 0..4096 { push rows i }
    assert rows[4095] == 4095
  }
  var saved = Some ({
    var tag = buffer int
    push tag 17
    var xs = buffer int
    for i in 0..4096 { push xs (i + 3) }
    { xs, tag[0] }, 19
  })
  var scratch = buffer int
  for i in 0..4096 { push scratch (-i) }
  let pair, count = try saved
  let xs, seed = pair
  assert xs.len == 4096
  for i in 0..xs.len { assert xs[i] == i + 3 }
  saved = None
  let dst = ref saved
  dst = Some ({ { scratch, 20 }, 30 })
  scratch[0] = 12
  let new_pair, new_count = try saved
  let ys, tag = new_pair
  assert tag == 20 && new_count == 30 && ys[0] == 0 && ys[10] == -10
  print "tuple backing: " xs[3] " " seed " " count "\n"
  1
}

fn main = {
  let job = spawn coro worker
  assert try await job == 1
}
