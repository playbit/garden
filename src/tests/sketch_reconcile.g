-- run: sketch_reconcile: ok
fn append bytes str, stroke sketch.drawing.Stroke -> buffer byte = {
  var result = buffer byte
  for b in bytes { push result b }
  if bytes.len == std.session.SIZE then push result sketch.file.VERSION
  for b in encode stroke { push result b }
  result
}

fn main = {
  use sketch.reconcile sketch.drawing sys.home.drawings std.ap std.fs
  let hash = sha256 "one Sketch revision"
  let blank = encode std.session.Prefix { std.session.VERSION, hash }
  let first = drawing.Stroke { 8, 20, 16, 20, 3, 2 }
  let second = drawing.Stroke { 511, 511, 480, 511, 9, 0 }
  let a = append blank first
  let b = append blank second
  assert reconcile.valid a hash && reconcile.valid b hash
  assert !reconcile.valid a (sha256 "different Sketch")
  assert !reconcile.valid b[0..b.len - 1] hash
  assert !reconcile.valid (append blank drawing.Stroke { 512, 1, 2, 3, 4, 5 }) hash
  assert ap.equal (reconcile.combine blank a b hash) (append a second)
  let left = append a first
  let right = append a second
  assert ap.equal (reconcile.combine a left right hash) (append left second)
  assert (reconcile.combine "" left right hash).len == 0
  assert (reconcile.combine b left right hash).len == 0
  let erased = append a drawing.Stroke { 28, 20, 34, 20, 9, 7 }
  assert (reconcile.combine a left erased hash).len == 0
  let edge = append a drawing.Stroke { 511, 511, 511, 511, 1, 4 }
  assert (reconcile.combine a right edge hash).len == 0
  let aa = fs.blobinfo a.len 10 20 (sha256 a)
  let again = fs.blobinfo a.len 30 40 (sha256 a)
  let bb = fs.blobinfo b.len 10 20 (sha256 b)
  assert drawings.samebody aa again
  assert !drawings.samebody aa bb
  for i in 0..2 {
    sys.home.files.keepsecond = i == 1
    for j in 0..2 {
      let separate = j == 0
      let body, size = drawings.recovery.copybody separate true a b ""
      let memory = try body
      let bytes = map slice byte memory
      let expected = if i == j then b else a
      assert ap.equal bytes[0..size] expected
    }
  }
  print "sketch_reconcile: ok\n"
}
