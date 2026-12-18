-- run: drops preserved
-- The caller transfers the only handle. The callee drops it on
-- both exits. Each path runs more times than the cell has handle slots.
fn consume m cap Memory, early bool = {
  if early then return
  assert memsize m == 4096
}
fn main = {
  for i in 0..131072 {
    let m = try memcreate 4096
    consume m (i % 2 == 0)
  }
  print "drops preserved\n"
  exit 0
}
