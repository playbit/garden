-- run: atomics -128 0 -7 true false
-- run: main:15 std.atomic.load misaligned
-- run: (a fault record)
-- The address can be unaligned even when the offset is aligned.
-- Include a signed compare-exchange and wrapping narrow additions.
fn main = {
  var data = arr 32 byte
  std.atomic.store data 0 (i8 127)
  let _ = std.atomic.add data 0 (i8 1)
  let min = std.atomic.load i8 data 0
  std.atomic.store data 2 (u16 65535)
  let _ = std.atomic.add data 2 (u16 1)
  let zero = std.atomic.load u16 data 2
  std.atomic.store data 4 (i32 (-7))
  let old = std.atomic.swap data 4 (i32 (-1))
  let yes = std.atomic.cas data 4 (i32 (-1)) (i32 8)
  let no = std.atomic.cas data 4 (i32 (-1)) (i32 9)
  std.atomic.fence ()
  assert std.atomic.load i32 data 4 == 8
  print "atomics " min " " zero " " old " " yes " " no "\n"
  let _ = std.atomic.load u64 data[1..17] 0
}
