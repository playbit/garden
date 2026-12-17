-- run: task owners: ok
type Holder = rec id int, h wchan int
fn sink label str, h wchan int -> Holder = Holder { label.len, h }
fn wide a int, b byte, c bool, d i16, e int, f int, g int, h int -> int = {
  assert c
  a + int b + int d + e + f + g + h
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
  drop tx
  if recv rx then panic "unexpected message"
  let last = spawn coro wide 1 (byte 2) true (i16 (-4)) 5 6 7 8
  assert try await last == 25
  print "task owners: ok\n"
}
