-- expect: ok
-- run: ab
-- run: true true true 0
-- The sys surface over cell/sys.h (lang.md 2, "The ABI, generated"): two
-- writes in a row are pushed and flushed with one doorbell, so is a loop
-- of nops, a nop whose result is read is synchronous, memcreate and drop,
-- monotime, and cpuTicks and cpuHz from the counter.
fn main = {
  write "a"
  write "b\n"
  for _ in 0..3 { nop () }
  let r = nop ()
  assert r == 0
  let c = monotime ()
  let t = cpuTicks ()
  let f = cpuHz ()
  let m = try memcreate 4096
  drop m
  print (c >= 0) " " (t >= 0) " " (f > 0) " " r "\n"
  exit 0
}
