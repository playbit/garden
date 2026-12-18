-- run: arrays: ABC XYZ
-- A suspending helper retains its own buffer alongside the caller's.
fn delay n int -> int = {
  var saved = buffer int
  push saved n
  yield ()
  saved[0]
}

fn upper name arr byte -> arr byte = {
  var s = buffer byte
  for b in name { push s (b - 32) }
  let n = delay s.len
  copy s[0..n]
}

-- Reuse a retired task slot across several pages. An unclaimed idle
-- mapping can lose the first rows while the last rows are written.
type Row = rec id int, data arr 63 int
fn cached seed int, release bool -> int = {
  var xs = buffer Row
  var row = Row { }
  for i in 0..2048 {
    row.id = seed + i
    push xs row
  }
  for i in 0..2048 { assert xs[i].id == seed + i }
  let last = xs[2047]
  if release then trim xs
  last.id
}

type Reader = rec rx rchan arr byte, offset int, bytes arr byte

fn next reader Reader -> opt arr byte = {
  yield ()
  assert reader.offset == 1 && reader.bytes[reader.offset] == 98
  recv reader.rx
}

fn main = {
  let tx, rx = channel arr byte 1
  let task = spawn coro next Reader { clone rx, 1, copy "abc" }
  try send tx (copy "XYZ")
  let first = try await task
  let value = try first
  assert value.len == 3 && value[1] == 89
  drop tx
  let last = spawn coro next Reader { rx, 1, copy "abc" }
  if let _ = try await last then panic "closed reader"
  var name = copy "abc"
  let t = spawn coro upper name
  name[0] = 122
  let u = spawn coro upper (copy "xyz")
  var xs = buffer int
  push xs 1
  let a = try await t
  let b = try await u
  -- Reuse task stacks while earlier results are live. Also exercise
  -- the tagged (non-try) destination for the array.
  for _ in 0..70 {
    let v = spawn coro upper (copy "abc")
    let result = await v
    let r = try result
    assert r.len == 3
  }
  for i in 1..6 {
    let job = spawn coro cached i (i >= 3)
    assert try await job == i + 2047
  }
  print "arrays: " a " " b "\n"
  assert xs[0] == 1
}
