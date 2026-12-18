-- run: task frames: 42
-- Live stack data in both frames crosses 64 KiB. Reuse the same
-- task slot with a smaller function between calls.
fn leaf n int -> int = {
  var xs = arr 4096 int
  xs[0] = n
  xs[4095] = 1
  xs[0] + xs[4095]
}

fn worker n int -> int = {
  var xs = arr 4096 int
  xs[0] = n
  xs[4095] = 1
  let a = leaf xs[0]
  a + xs[4095]
}

fn main = {
  let a = spawn coro worker 21
  assert (try await a) == 23
  let b = spawn coro leaf 40
  assert (try await b) == 41
  let c = spawn coro worker 40
  let n = try await c
  print "task frames: " n "\n"
}
