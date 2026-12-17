-- run: memory 4096 1024 512 42
-- A read-only clone maps to a slice. A typed writable map needs
-- both rights and a whole number of elements.
fn main = {
  let m = try memcreate 4096
  let n = memsize m
  let words = try map u32 m
  words[0] = 42
  let other = clone m
  if let _ = map u32 other then panic "writable clone"
  let read = map slice u64 other
  assert read[0] == 42
  assert (map slice arr 3 byte other).len == 0
  assert memwrite m 1024 "abcd"
  assert !(memwrite other 1024 "xxxx")
  var dst = arr 4 byte
  assert memread other 1024 dst
  assert dst[0] == 97 && dst[3] == 100
  assert !(memread m 4094 dst) && !(memread m (-1) dst)
  print "memory " n " " words.len " " read.len " " read[0] "\n"
  let transient = try memcreate 4096
  drop transient
  exit 0
}
