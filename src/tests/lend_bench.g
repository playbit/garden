-- Same RGBA inversion and round trip in all three cases. Start the
-- worker, allocate, fill and warm up once before starting the clock.
const MASK u32 = 0x00FFFFFF

fn invert p view u32 = { for i in 0..p.len { p[i] = p[i] ^ MASK } }

fn blit dst view u32, src slice u32 = {
  assert dst.len == src.len
  for i in 0..dst.len { dst[i] = src[i] }
}

fn fill p view u32 = { for i in 0..p.len { p[i] = u32 i } }
fn verify p view u32 = { for i in 0..p.len { assert p[i] == u32 i ^ MASK } }
fn borrower jobs rchan cap Memory = { for m in jobs { invert (try map u32 m) } }

fn lending size int, rounds int -> int = {
  let tx, rx = channel cap Memory
  let _ = try spawn cell borrower rx
  let m = try memcreate size
  fill (try map u32 m)
  var start = cpuTicks ()
  for i in 0..rounds + 1 {
    if i == 1 then start = cpuTicks ()
    try send tx (lend m)
    await m
    assert (try map u32 m).len == size / 4
  }
  let elapsed = cpuTicks () - start
  verify (try map u32 m)
  elapsed
}

type Slot = rec mem opt cap Memory

fn mover jobs rchan cap Memory, done wchan cap Memory = {
  for m in jobs {
    invert (try map u32 m)
    try send done m
  }
}

fn moving size int, rounds int -> int = {
  let tx, rx = channel cap Memory
  let done, result = channel cap Memory
  let _ = try spawn cell mover rx done
  var slot = Slot { mem = memcreate size }
  fill (try map u32 (try slot.mem))
  var start = cpuTicks ()
  for i in 0..rounds + 1 {
    if i == 1 then start = cpuTicks ()
    let old = slot.mem
    try send tx (try old)
    slot.mem = recv result
    assert (try map u32 (try slot.mem)).len == size / 4
  }
  let elapsed = cpuTicks () - start
  verify (try map u32 (try slot.mem))
  elapsed
}

-- Copy through two long-lived mappings. Each writer grants the other
-- cell a READ clone once. Only the start and finish signals cross per job.
fn copier input cap Memory, output cap Memory, jobs rchan int, done wchan int = {
  let src = map slice u32 input
  let dst = try map u32 output
  for i in jobs {
    blit dst src
    invert dst
    try send done i
  }
}

fn copying size int, rounds int -> int = {
  let tx, rx = channel int
  let done, result = channel int
  let input = try memcreate size
  let output = try memcreate size
  let back = clone output
  let _ = try spawn cell copier (clone input) output rx done
  let src = map slice u32 back
  let dst = try map u32 input
  fill dst
  var start = cpuTicks ()
  for i in 0..rounds + 1 {
    if i == 1 then start = cpuTicks ()
    try send tx i
    assert try recv result == i
    blit dst src
  }
  let elapsed = cpuTicks () - start
  verify dst
  elapsed
}

fn measure size int, rounds int = {
  let lendticks = lending size rounds
  let moveticks = moving size rounds
  let copyticks = copying size rounds
  let divisor = cpuHz () * rounds
  print "lend_bench: " size " bytes " rounds " rounds ns lend " (lendticks * 1000000000 / divisor) " move " (moveticks * 1000000000 / divisor) " copy " (copyticks * 1000000000 / divisor) "\n"
}

fn main = {
  measure 4096 128
  measure 65536 64
  measure 262144 32
  measure 1048576 16
  measure 4194304 8
  print "lend_bench: ok\n"
}
