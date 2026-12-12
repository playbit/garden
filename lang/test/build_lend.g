-- expect: ok
-- suspends: fn call
-- suspends: fn worker need 0
-- suspends: fn main
-- run: lend ok
type Job = rec lo int, hi int, pixels cap Memory
fn call tx wchan Job, m cap Memory, lo int, hi int -> cap Memory = {
  try send tx Job { pixels: lend m, lo, hi }
  await m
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
  let m = call tx (try memcreate 4096) 2 10
  assert (try map u32 m)[9] == 9
  print "lend ok\n"
}
