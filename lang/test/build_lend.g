-- expect: ok
-- suspends: fn call
-- suspends: fn worker need 0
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
fn main = {
  let tx, rx = channel Job
  let _ = try spawn cell worker rx
  var m = call tx (try memcreate 4096) 2 10
  assert (try map u32 m)[9] == 9
  let r = Label { m, { m = try memcreate 8192; copy "ok" } }
  assert memsize r.old == 4096 && memsize m == 8192
  print "lend ok\n"
}
