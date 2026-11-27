-- A delete authored independently of both moves covers only its captured
-- members. Reaffirming an ancestor is never a direct survival witness.
fn cycle three bool = {
  reset ()
  let e = edit 0 1 "Owner"
  var base = buffer sys.fs.resolver.Fact
  push base (birth e 2 1 "A" "a")
  push base (birth e 3 1 "B" "b")
  push base (birth e 4 1 "D" "d")
  assert sys.fs.resolver.receive log facts e base
  checkout 1
  move (edit 1 1 "Owner") 2 3 "A moved"
  move (edit 1 2 "Anne") 3 (if three then 4 else 2) "B moved"
  if three then move (edit 1 3 "Cy") 4 2 "D moved"
  assert permutations () > 0
  expect 2 1 "A" "a"
  if three then {
    expect 4 2 "D moved" "d"
    expect 3 4 "B moved" "b"
  } else expect 3 2 "B moved" "b"
  let mask = all ()
  if !three then {
    let moving = edit mask 2 "Anne"
    var edges = sys.fs.resolver.edit.move rows (file 3) (file 4) "after" moving.stamp
    assert edges.len == 2
    for i in 0..2 {
      var groups = log
      var effects = facts
      var incomplete = buffer sys.fs.resolver.Fact
      push incomplete edges[i]
      assert sys.fs.resolver.receive groups effects moving incomplete
      assert sys.fs.resolver.project 1 groups effects rows heads work && work.rejected == 1
      expect 2 1 "A" "a"
      expect 3 2 "B moved" "b"
    }
  }
  move (edit mask 2 "Anne") (if three then 4 else 3) (if three then 1 else 4) "after"
  checkout (all ())
  expect 2 1 "A" "a"
  if three then expect 4 1 "after" "d" else expect 3 4 "after" "b"
  checkout 1
  remove (edit 1 4 "D") 2
  checkout (all ())
  expect 2 1 "A" "a"
  invariants rows
  checkout mask
  remove (edit mask 5 "Del") 2
  checkout (all ())
  absent 2
  if three then expect 4 1 "after" "d" else expect 3 4 "after" "b"
}

fn cases = {
  cycle false
  cycle true
  reset ()
  let a = edit 0 1 "Anne"
  submit a (birth a 2 1 "report.pdf" "A")
  let b = edit 0 2 "Anne"
  submit b (birth b 3 1 "report.pdf" "B")
  let c = edit 0 3 "Anne"
  var batch = buffer sys.fs.resolver.Fact
  push batch (birth c 4 1 "report.pdf" "C")
  push batch (birth c 5 1 "report [conflict: Anne].pdf" "literal")
  assert sys.fs.resolver.receive log facts c batch
  assert permutations () == 6
  expect 2 1 "report.pdf" "A"
  expect 3 1 "report [conflict: Anne 2].pdf" "B"
  expect 4 1 "report [conflict: Anne 3].pdf" "C"
  let rename = edit 7 1 "Anne"
  var noop = sys.fs.resolver.edit.move rows (file 3) (file 1) (get 3).name rename.stamp
  assert noop.len == 0
  var invalid = arr 1 byte
  invalid[0] = 255
  let bad = edit 7 1 invalid
  var broken = buffer sys.fs.resolver.Fact
  push broken (birth bad 8 1 "report.pdf" "bad")
  assert !sys.fs.resolver.receive log facts bad broken && log.len == 3
  move rename 2 1 "moved"
  assert permutations () == 24
  expect 3 1 "report.pdf" "B"
  expect 4 1 "report [conflict: Anne 2].pdf" "C"
  var long = buffer byte
  for i in 0..84 { for v in "界" { push long v } }
  push long 46
  push long 120
  reset ()
  let left = edit 0 1 "A"
  submit left (birth left 2 1 long "A")
  let right = edit 0 2 "a/\0\t"
  submit right (birth right 3 1 long "B")
  assert permutations () == 2
  let suffix = " [conflict: a___].x"
  let entry = get 3
  let got = entry.name
  assert got.len <= 255 && got.len > 252 && sys.fs.resolver.equal got[got.len - suffix.len..got.len] suffix
  assert (got.len - suffix.len) % 3 == 0 && sys.fs.resolver.equal long[0..got.len - suffix.len] got[0..got.len - suffix.len]
  let empty = edit 0 0x9abc ""
  assert sys.fs.resolver.equal (sys.fs.resolver.names.conflict ".hidden" empty 1) ".hidden [conflict: 9abc]"
  assert sys.fs.resolver.equal (sys.fs.resolver.names.conflict "end." empty 2) "end. [conflict: 9abc 2]"
  let label = edit 0 1 long
  let trimmed = sys.fs.resolver.names.conflict "a.x" label 1
  assert trimmed.len <= 255 && trimmed[0] == 32 && trimmed[trimmed.len - 1] == 93
  print "fsresolver: cycles and conflict names passed\n"
}
