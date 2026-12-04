-- The size that exhausted the old shared archive on its second seal.
-- More retained children than the general replicator has watch slots.
fn main = {
  use sys.fs.blobs
  var zeros = arr 4096 byte
  var id = arr 32 byte
  let n = 268435456
  for attempt in 0..2 {
    assert blobs.begin n == blobs.Ok
    for _ in 0..n / zeros.len { assert blobs.append zeros == blobs.Ok }
    let result = blobs.seal 0 1
    assert result.status == blobs.Ok
    if attempt == 0 then id = result.pin.id else { assert blobs.same id result.pin.id }
  }
  assert recordedit 0 (blobs.HEADER + n - 1) zeros[0..1] == 0
  var phase = sys.fs.Idle
  let verified, retained = blobs.prepare 0 n 0 1 phase
  assert retained && verified.status == blobs.Ok && blobs.same id verified.pin.id
  assert recordadopt 0 0 == 0
  let max = 536870848
  assert blobs.begin max == blobs.Ok
  for _ in 0..max / zeros.len { assert blobs.append zeros == blobs.Ok }
  assert blobs.append zeros[0..max % zeros.len] == blobs.Ok
  let limit = blobs.seal 0 0
  assert limit.status == blobs.Ok
  assert (blobs.pin limit.pin.id).status == blobs.Ok
  for i in 0..70 {
    assert blobs.begin 0 == blobs.Ok
    assert (blobs.seal 0 i).status == blobs.Ok
  }
  print "blobs: repeated 256 MiB seal reused its retained body\n"
}
