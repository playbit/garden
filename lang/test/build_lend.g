-- expect: ok
-- suspends: fn call
-- suspends: fn worker need 0
-- suspends: fn wide
-- suspends: fn sized need 0
-- suspends: fn main
-- run: lend ok
type Report = rec size int, note arr byte
type Job = rec lo int, hi int, pixels cap Memory
type Label = rec old cap Memory, note arr byte
fn call tx wchan Job, m cap Memory, lo int, hi int -> cap Memory = {
  try send tx Job { pixels: lend m, lo, hi }
  let r = Report { note = { assert memsize m == 4096; copy "ready" }, size = { await m; memsize m } }
  assert r.size == 4096
  m
}
fn worker rx rchan Job = {
  let j = try recv rx
  let p = try map u32 j.pixels
  for i in j.lo..j.hi { p[i] = u32 i }
}
type Wide = rec f0 int, f1 int, f2 int, f3 int, f4 int, f5 int, f6 int, f7 int, f8 int, f9 int, f10 int, f11 int, f12 int, f13 int, f14 int, f15 int, f16 int, f17 int, f18 int, f19 int, f20 int, f21 int, f22 int, f23 int, f24 int, f25 int, f26 int, f27 int, f28 int, f29 int, f30 int, f31 int, m cap Memory
fn wide = {
  let tx, rx = channel Wide 1
  let m = try memcreate 4096
  try send tx Wide { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, lend m }
  {
    let job = try recv rx
    assert job.f31 == 31
    (try map u32 job.m)[0] = 42
  }
  await m
  assert (try map u32 m)[0] == 42
}
fn sized m cap Memory, n int = { assert memsize m == n }
fn main = {
  wide ()
  let tx, rx = channel Job
  let _ = try spawn cell worker rx
  var m = call tx (try memcreate 4096) 2 10
  assert (try map u32 m)[9] == 9
  let r = Label { m, { m = try memcreate 8192; copy "ok" } }
  assert memsize r.old == 4096 && memsize m == 8192
  var rows = arr 1 opt cap Memory
  rows[{ m = try memcreate 4096; 0 }] = { m }
  assert memsize (try rows[0]) == 8192 && memsize m == 4096
  sized m (4095 + { m = try memcreate 12288; 1 })
  let t = spawn coro sized m 12288
  m = try memcreate 4096
  try await t
  m = m
  assert memsize m == 4096
  var owner = Some m
  owner = Some (try owner)
  assert memsize (try owner) == 4096
  print "lend ok\n"
}
