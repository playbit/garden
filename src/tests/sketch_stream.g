-- ./run.sh incognito=1 _build/tests/sketch_stream.g.bin
-- run: sketch: concurrent writers, stalled reader, replay and reconnect passed

const LINES int = 800
const TOTAL int = 1 + 2 * LINES

-- Make both cells contribute before either one can finish its line.
fn write out wchan sketch.drawing.Stroke, ink byte, started wchan bool, gate rchan bool = {
  for i in 0..LINES {
    try send out sketch.drawing.Stroke { x = u16 (i % 512), y = u16 (i / 512), ink = ink }
    if i == 0 then {
      try send started true
      assert try recv gate
    }
  }
}

-- Compare the total order byte for byte even when the batch boundaries differ.
global order arr TOTAL byte = arr TOTAL byte

fn read inbox rchan arr sketch.drawing.Stroke, record bool = {
  var next = arr 2 int
  var n = 0
  while n < order.len {
    let batch = try recv inbox
    assert batch.len > 0
    for i in 0..batch.len {
      let s = batch[i]
      if n == 0 then assert s.ink == 2 else {
        let k = int s.ink
        assert int s.x + int s.y * 512 == next[k]
        next[k] = next[k] + 1
      }
      if record then order[n] = s.ink else assert order[n] == s.ink
      n = n + 1
    }
  }
  assert next[0] == LINES && next[1] == LINES
}

-- Fill out a page exactly. A fresh reader must finish opening
-- without waiting for a subsequent edit.
fn main = {
  use sketch.drawing
  var book, service = drawing.start ()
  var a = drawing.open (ref book) false
  assert (try recv a.updates).len == 0
  try send a.edit drawing.Stroke { x = u16 drawing.SIDE }
  try send a.edit drawing.Stroke { ink = 2 }
  var slow = drawing.open (ref book) true
  let started, ready = channel bool
  let resume, gate = channel bool
  let one = try spawn cell write (clone a.edit) 0 (clone started) (clone gate)
  let two = try spawn cell write (clone slow.edit) 1 started gate
  for _ in 0..2 { assert try recv ready }
  for _ in 0..2 { try send resume true }
  read (clone a.updates) true
  assert order[1] != order[2]
  assert try await one == 0
  assert try await two == 0
  read (clone slow.updates) false
  var gone = drawing.open (ref book) true
  let _ = try recv gone.updates
  drop gone
  let again = drawing.open (ref book) true
  read (clone again.updates) false
  let pages = drawing.LIMIT / drawing.BATCH
  for _ in order.len..drawing.LIMIT { try send a.edit drawing.Stroke { } }
  assert !send a.edit drawing.Stroke { }
  let exact = drawing.open (ref book) true
  for _ in 0..pages { assert (try recv exact.updates).len == drawing.BATCH }
  assert (try recv exact.updates).len == 0
  drop book
  assert try await service == 0
  print "sketch: concurrent writers, stalled reader, replay and reconnect passed\n"
}
