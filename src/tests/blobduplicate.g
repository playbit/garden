-- The size that exhausted the old shared archive on its second seal.
-- More retained children than the general replicator has watch slots.
fn main = {
  var zeros = arr 4096 byte
  var id = arr 32 byte
  let n = 268435456
  for attempt in 0..2 {
    assert sys.fs.blobs.begin n == sys.fs.blobs.Ok
    for i in 0..n / zeros.len { assert sys.fs.blobs.append zeros == sys.fs.blobs.Ok }
    let result = sys.fs.blobs.seal 0 1
    assert result.status == sys.fs.blobs.Ok
    if attempt == 0 then id = result.pin.id else { assert sys.fs.blobs.same id result.pin.id }
  }
  let max = 536870848
  assert sys.fs.blobs.begin max == sys.fs.blobs.Ok
  for i in 0..max / zeros.len { assert sys.fs.blobs.append zeros == sys.fs.blobs.Ok }
  assert sys.fs.blobs.append zeros[0..max % zeros.len] == sys.fs.blobs.Ok
  let limit = sys.fs.blobs.seal 0 0
  assert limit.status == sys.fs.blobs.Ok
  assert (sys.fs.blobs.pin limit.pin.id).status == sys.fs.blobs.Ok
  for i in 0..70 {
    assert sys.fs.blobs.begin 0 == sys.fs.blobs.Ok
    assert (sys.fs.blobs.seal 0 i).status == sys.fs.blobs.Ok
  }
  print "blobs: repeated 256 MiB seal reused its retained body\n"
}
