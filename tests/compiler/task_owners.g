-- run: task owners: ok
type Holder = rec id int, h wchan int
fn sink label str, h wchan int -> Holder = Holder { label.len, h }
fn wide a int, b byte, c bool, d i16, e int, f int, g int, h int -> int = {
  assert c
  a + int b + int d + e + f + g + h
}

type Session = rec worker task Holder, output opt wchan int
type Reads = rec version int, bytes arr 2048 byte, session opt Session
fn open out wchan int, live bool -> Reads = {
  if !live then return Reads { version = 1 }
  let worker = spawn coro sink "nested" (clone out)
  Reads { version = 2, session = Some (Session { worker, Some out }) }
}

fn main = {
  let tx, rx = channel int
  let early = spawn coro sink "borrow!" (clone tx)
  drop early
  let late = spawn coro sink "borrow!" (clone tx)
  yield ()
  drop late
  let consumed = spawn coro sink "borrow!" (clone tx)
  let v = try await consumed
  assert v.id == 7
  drop v
  let nested = spawn coro open (clone tx) true
  yield ()
  drop nested
  let absent = spawn coro open (clone tx) false
  yield ()
  drop absent
  let used = spawn coro open (clone tx) true
  var reads = try await used
  assert reads.version == 2
  if let kept = reads.session then {
    var session = kept
    let value = try await session.worker
    assert value.id == 6
    drop value
  } else panic "missing session"
  drop tx
  if recv rx then panic "unexpected message"
  let last = spawn coro wide 1 (byte 2) true (i16 (-4)) 5 6 7 8
  assert try await last == 25
  print "task owners: ok\n"
}
