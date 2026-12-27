-- tests.await_handle: a coroutine's record with a handle and slices. The
-- awaiter owns both, and a dropped result closes the handle. Native G has
-- no such result (tests.await_results has the rest).
-- run: await_handle: ok

type Line = rec tx wchan int, marks slice int

fn main = {
  for i in 0..100 {
    kept i
    taken i
    lost i
  }
  print "await_handle: ok\n"
}

fn line tx wchan int, n int -> Line = {
  var b = buffer int
  for i in 0..8 { push b (n + i) }
  yield ()
  Line { tx, b[0..8] }
}

fn kept n int = {
  let tx, rx = channel int 1
  let t = spawn coro line tx n
  let got = try await t
  assert got.marks.len == 8 && got.marks[7] == n + 7
  try send got.tx n
  assert try recv rx == n
  drop got
  if let _ = recv rx then panic "closed"
}

fn taken n int = {
  let tx, rx = channel int 1
  let t = spawn coro line tx n
  if let got = await t then assert got.marks[0] == n else panic "none"
  if let _ = recv rx then panic "closed"
}

fn lost n int = {
  let tx, rx = channel int 1
  let t = spawn coro line tx n
  yield ()
  yield ()
  drop t
  if let _ = recv rx then panic "a dropped result keeps its handle"
}
