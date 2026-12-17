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

fn main = {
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
  print "arrays: " a " " b "\n"
  assert xs[0] == 1
}
