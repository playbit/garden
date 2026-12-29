-- run: 4096 1 of 2
-- run: written true, read 7
-- run: asserted 8192
-- run: argument 4096 none
-- run: moved 4096
-- run: sent 5, closed
-- run: wrapped 6, closed
-- run: received 9
-- run: dropped, closed
-- run: kept 3, closed
-- run: looped 12
-- run: record 4 8, closed
-- A test of an immutable option gives its name the handle inside. The handle
-- lies behind the option's tag. Using it leaves the option its owner, and
-- moving it out ends that. A channel closes only when its last end is gone.
type Port = rec n int, tx wchan int

fn size m opt cap Memory -> int = if m then memsize m else 0
fn take m cap Memory -> int = {
  let n = memsize m
  drop m
  n
}
fn rest rx rchan int = {
  if let _ = recv rx then panic "a value nobody sent"
  print ", closed\n"
}
fn pass tx opt wchan int -> opt wchan int = tx
fn end k int -> opt wchan int, rchan int = {
  let tx, rx = channel int 2
  if k == 0 then None, rx else Some tx, rx
}

fn memories n int = {
  let m = memcreate (4096 * n)
  if m then print (memsize m) " " n " of 2\n"
  if m then {
    var b = arr 8 byte
    b[0] = 7
    let ok = memwrite m 0 b
    b[0] = 0
    assert memread m 0 b
    print "written " ok ", read " b[0] "\n"
  }
  let wide = memcreate 8192
  assert wide
  print "asserted " (memsize wide) "\n"
  print "argument " (size m) (if size None == 0 then " none" else " some") "\n"
  let given = memcreate 4096
  if given then print "moved " (take given) "\n"
}

fn channels n int = {
  let tx, rx = end n
  if tx then {
    try send tx 5
    drop tx
  }
  print "sent " (try recv rx)
  rest rx
  let ty, ry = end n
  if ty then {
    let again = pass (Some ty)
    if again then try send again 6
  }
  print "wrapped " (try recv ry)
  rest ry
  let tz, rz = channel int 1
  let some = Some rz
  try send tz 9
  if some then print "received " (try recv some) "\n"
  let ta, ra = end n
  if ta then drop ta
  print "dropped"
  rest ra
  let tb, rb = end n
  if n == 1 then {
    if tb then try send tb 3
    drop tb
  } else drop tb
  print "kept " (try recv rb)
  rest rb
  var sum = 0
  for i in 0..4 {
    let tc, rc = end n
    if tc then {
      if i == 2 then continue
      try send tc (i * 3)
    } else break
    sum = sum + try recv rc
  }
  print "looped " sum "\n"
  let td, rd = channel int 1
  let port = Some (Port { 4, td })
  if port then {
    try send port.tx (port.n * 2)
    print "record " port.n " "
    drop port
  }
  print (try recv rd)
  rest rd
}

fn main = {
  let input = arr 1 byte
  memories (input.len)
  channels (input.len)
}
