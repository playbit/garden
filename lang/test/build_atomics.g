-- expect: ok
-- run: atomics 0 5 7 true false 9 1
-- run: order 2 1027 4 4
-- run: main:27 std.atomic.load misaligned
-- run: (a fault record)
-- The atomics over shared bytes (lang.md 2, "Atomics"): an integer at an
-- aligned address in a mapped object, read, written, added to, swapped
-- and compared in one sequentially consistent step, and the fence that
-- orders the accesses around it. Each width the processor has, one byte to
-- eight. The offset and the values are evaluated before the bytes, so a
-- view of a buffer that a value grew is taken at its new length, as a
-- store's is (lang/test/build_order.g). A misaligned address ends the cell.
fn growtworef xs ref buffer byte -> int = { push xs 3; push xs 4; 2 }
fn main = {
  let m = try memcreate 4096
  let bytes = try map m
  let zero = std.atomic.load u64 bytes 0
  std.atomic.store bytes 8 (u32 5)
  let five = std.atomic.add bytes 8 (u32 2)
  let seven = std.atomic.swap bytes 8 (u32 9)
  let swapped = std.atomic.cas bytes 8 (u32 9) (u32 1)
  let missed = std.atomic.cas bytes 8 (u32 9) (u32 3)
  std.atomic.fence ()
  std.atomic.store bytes 16 (byte 1)
  let _ = std.atomic.add bytes 18 (i16 (-1))
  let _ = std.atomic.swap bytes 24 (int 4)
  let one = std.atomic.load u32 bytes 8
  print "atomics " zero " " five " " seven " " swapped " " missed " " (std.atomic.load int bytes 24 + 5) " " one "\n"
  assert std.atomic.load byte bytes 16 == 1
  assert std.atomic.load i16 bytes 18 == -1
  var lb = buffer byte
  push lb 1
  push lb 2
  std.atomic.store lb[0..4] 0 (u16 (growtworef lb))
  let first = lb[0]
  trim lb
  push lb 1
  push lb 2
  let old = std.atomic.add lb[0..4] (growtworef lb) (u16 1)
  print "order " first " " old " " lb.len " " lb[2] "\n"
  let _ = std.atomic.load u32 bytes 2
  exit 0
}
