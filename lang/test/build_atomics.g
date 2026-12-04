-- expect: ok
-- run: atomics 0 5 7 true false 9 1
-- The atomics over shared bytes (lang.md 2, "Atomics"): an integer at an
-- aligned offset into a mapped object, read, written, added to, swapped
-- and compared in one sequentially consistent step, and the fence that
-- orders the accesses around it. Each width the processor has, one byte to
-- eight. The offset and the values are evaluated before the bytes.
fn main = {
  let m = try memcreate 4096
  let bytes = try map m
  let zero = atomicload u64 bytes 0
  atomicstore bytes 8 (u32 5)
  let five = atomicadd bytes 8 (u32 2)
  let seven = atomicswap bytes 8 (u32 9)
  let swapped = atomiccas bytes 8 (u32 9) (u32 1)
  let missed = atomiccas bytes 8 (u32 9) (u32 3)
  fence ()
  atomicstore bytes 16 (byte 1)
  let _ = atomicadd bytes 18 (i16 (-1))
  let _ = atomicswap bytes 24 (int 4)
  let one = atomicload u32 bytes 8
  print "atomics " zero " " five " " seven " " swapped " " missed " " (atomicload int bytes 24 + 5) " " one "\n"
  assert atomicload byte bytes 16 == 1
  assert atomicload i16 bytes 18 == -1
  exit 0
}
