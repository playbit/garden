-- Use the current compiler to execute the same bodies as the evaluator.
-- Each entry uses disjoint buffers and offsets from the native page corpus.
type Buffers = rec a arr 4160 byte, b arr 4160 byte, control arr 4160 byte

fn compare f ref sys.compiler.ssa.Func, a view byte, b str -> bool = {
  let result = sys.compiler.ssa.eval f a b 0
  result.trap == 0 && result.writes == 0 && result.result == sys.runtime.memcmp a b
}

fn unequal f ref sys.compiler.ssa.Func, a view byte, b view byte, i int -> bool = {
  b[i] = b[i] ^ 128
  let ok = compare f a b && compare f b a
  b[i] = b[i] ^ 128
  ok
}

fn sample f ref sys.compiler.ssa.Func, buffers ref Buffers, size int, left int, right int, seed u32, random bool, changed bool = {
  let i = 16 + left
  let j = 16 + right
  let a = buffers.a[i..i + size]
  let b = buffers.b[j..j + size]
  let expected = buffers.control[j..j + size]
  let fill = byte (seed & 255)
  for k in 0..size {
    a[k] = byte ((int fill + k) % 256)
    b[k] = if f.entry == 1 then a[k] else a[k] ^ 255
    expected[k] = b[k]
  }
  var ok = true
  if f.entry == 1 then {
    ok = compare f a b
    if size > 0 then {
      if !random then ok = ok && unequal f a b 0 && unequal f a b (size / 2) && unequal f a b (size - 1) else if seed & 1 != 0 then ok = ok && unequal f a b (int (seed >> 8) % size)
    }
  } else {
    if f.entry == 2 then {
      if changed then edited.memcpy expected a else sys.runtime.memcpy expected a
    } else sys.runtime.memset expected fill
    let result = sys.compiler.ssa.eval f b a fill
    ok = result.trap == 0 && result.result == 0 && result.writes == size + (if changed && f.entry == 2 && size == 31 && a[8] == 103 then 1 else 0)
  }
  for k in 0..size {
    if !ok || b[k] != expected[k] || a[k] != byte ((int fill + k) % 256) then {
      print "corpus entry " f.entry " seed " seed " size " size " offset " k " alignment " left "/" right "\n"
      panic "SSA mismatch"
    }
  }
  assert ok
}

fn run f ref sys.compiler.ssa.Func, changed bool = {
  var buffers = Buffers { }
  for k in 0..261 {
    let n = if k < 258 then k else 4095 + k - 258
    sample f buffers n 0 0 0x8000005f false changed
    sample f buffers n ((4096 - n % 16) % 16) ((4096 - n % 16) % 16) 0x8000005f false changed
    for i in 0..16 {
      for j in 0..16 { sample f buffers n i j (0xdeadbe00 | u32 (i * 16 + j)) false changed }
    }
  }
  var seed = u32 0x12345678
  for _ in 0..10000 {
    seed = seed ^ seed << 13
    seed = seed ^ seed >> 17
    seed = seed ^ seed << 5
    sample f buffers (int (seed % 4098)) (int (seed >> 16 & 15)) (int (seed >> 20 & 15)) seed true changed
  }
  print "corpus " f.entry " passed 77338 cases\n"
}

-- The shifted read fails before the third store. No access is allowed
-- on the path where the loop has no iterations.
fn fault f ref sys.compiler.ssa.Func = {
  use sys.compiler.ssa
  var b = arr 3 byte
  let empty = ssa.eval f b[0..0] "" 0
  assert empty.trap == 0 && empty.reads == 0 && empty.writes == 0
  let result = ssa.eval f b "abc" 0
  assert result.trap == 1 && result.reads == 2 && result.writes == 2
  assert b[0] == 98 && b[1] == 99 && b[2] == 0
}
