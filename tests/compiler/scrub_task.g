-- run: scrub tasks: ok
-- The same callee is reached from main and from two private stacks.
-- Nested scrubbing preserves the outer frame and the caller's bytes.
scrub fn keep data str, dst view byte -> bool = {
  if data.len == 0 then return false
  var tmp = arr 128 byte
  tmp[37] = data[0]
  dst[0] = tmp[37]
  true
}

scrub fn relay data str, dst view byte -> bool = {
  var saved = arr 8 byte
  saved[4] = dst[1]
  let ok = keep data dst
  assert dst[1] == saved[4]
  ok
}

fn call n int = {
  var data = arr 2 byte
  data[1] = byte n
  assert !relay "" data
  assert relay "abc" data
  assert data[0] == 97 && data[1] == byte n
  erasebytes data
  assert data[0] == 0 && data[1] == 0
}

fn worker n int = {
  call n
  yield ()
  call (n + 1)
}

fn main = {
  call 1
  let a = spawn coro worker 42
  let b = spawn coro worker 49
  try await a
  try await b
  print "scrub tasks: ok\n"
}
