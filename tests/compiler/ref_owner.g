-- run: replaced: 8192
-- Passing an owner to a ref parameter borrows it. Replacing it through
-- that reference must retire the old capability every time.
fn check m ref cap Memory = { let _ = m }
fn set m ref cap Memory, size int = { m = try memcreate size }
fn main = {
  var m = try memcreate 4096
  check m
  assert memsize m == 4096
  for _ in 0..65536 { set m 4096 }
  set m 8192
  print "replaced: " (memsize m) "\n"
  exit 0
}
