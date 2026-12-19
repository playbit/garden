-- run: replaced: 8192
-- Passing an owner to a ref parameter borrows it. Replacing it through
-- that reference must retire the old capability every time.
fn check m ref cap Memory = { let _ = m }
fn set m ref cap Memory, size int = { m = try memcreate size }
-- A later return interrupts the call while m is only borrowed.
fn interrupted stop bool = {
  var m = try memcreate 4096
  set m (if stop then return else return)
}
fn ready n int -> bool = n == 0
fn upper n int -> int = n
fn bounds = {
  for i in 0..65536 {
    let m = try memcreate 4096
    assert memsize m == 4096
    for _ in 0..(upper (if i == 0 then continue else continue)) { }
  }
}
-- An unbraced branch owns its local only until the join.
fn main = {
  bounds ()
  for i in 0..65536 { if i == 0 then { } else let _ = try memcreate 4096 }
  for i in 0..512 { interrupted (i == 0) }
  var m = try memcreate 4096
  while ready (if true then break else continue) { }
  check m
  assert memsize m == 4096
  for _ in 0..65536 { set m 4096 }
  set m 8192
  print "replaced: " (memsize m) "\n"
  exit 0
}
