-- expect: ok
-- Which sends ride with the recv after them (lang/cco.c send_then,
-- docs/lang.md 4 "A send and the receive after it"): the statement after
-- the send begins with a recv on a local rchan, only literals and locals
-- read before it, or the send ends a turn of for v in r over values with
-- no handle and binds none in its body, nor a buffer whose stack the end
-- of the turn gives back. lang/test.sh reads the C: the sends on the
-- channels named yes_ call g_send_then, those named no_ g_send.

fn main = {
  let yes_a, a = channel int 1
  let yes_b, b = channel int 1
  let no_c, c = channel int 1
  let no_d, d = channel int 1
  let no_e, e = channel int 1
  try send yes_a 1
  let x = try recv a
  var sum = 0
  try send yes_b 2
  sum = sum + try recv b
  try send no_c 3
  print "between\n"
  let y = try recv c
  try send no_d 4
  let z = twice 1 + try recv d
  try send no_e 5
  let w = if x > 0 then try recv e else 0
  let hs, hr = channel wchan int 1
  let yes_f, f = channel int 1
  let no_g, g = channel int 1
  let no_h, h = channel int 1
  let _ = spawn coro echo f yes_f
  let _ = spawn coro relay hr no_g
  let _ = spawn coro binds g no_h
  let no_k, k = channel int 1
  let _ = spawn coro holds k no_k
  drop hs
  print x sum y z w (try recv h) "\n"
}

fn twice v int -> int = v * 2

fn echo r rchan int, yes_f wchan int = { for v in r { try send yes_f (v + 1) } }

fn relay r rchan wchan int, no_g wchan int = {
  for v in r {
    drop v
    try send no_g 1
  }
}

fn binds r rchan int, no_h wchan int = {
  for v in r {
    let k = clone no_h
    drop k
    try send no_h v
  }
}

fn holds r rchan int, no_k wchan int = {
  for v in r {
    var b = buffer int
    push b v
    try send no_k b.len
  }
}
