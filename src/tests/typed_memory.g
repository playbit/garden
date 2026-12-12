-- A worker reads a live READ clone before and after publication. The
-- writer retains the same mapping throughout. Word zero is the flag.
-- run: typed_memory: ok
type Pair = rec x u32, y u32

fn read m cap Memory, ready wchan int = {
  let bytes = try map m
  let words = map slice u32 m
  let pairs = map slice Pair m
  assert words.len == 1024 && pairs.len == 512
  if let _ = map u32 m then panic "writable READ grant"
  let tail = words[1020..1024]
  assert std.atomic.load u32 bytes 0 == 1
  assert tail[0] == 7
  try send ready 1
  while std.atomic.load u32 bytes 0 == 1 { }
  var sum = u32 0
  for w in tail { sum = sum + w }
  let last = pairs[511]
  assert last.x == 12 && last.y == 13
  try send ready (int sum)
}

fn main = {
  let m = try memcreate 4096
  let bytes = try map m
  let p = try map u32 m
  p[1020] = 7
  std.atomic.store bytes 0 (u32 1)
  let tx, rx = channel int
  let _ = try spawn cell read (clone m) tx
  assert try recv rx == 1
  for i in 0..4 { p[1020 + i] = u32 (10 + i) }
  std.atomic.store bytes 0 (u32 2)
  assert try recv rx == 46
  for _ in rx { panic "extra message" }
  print "typed_memory: ok\n"
}
