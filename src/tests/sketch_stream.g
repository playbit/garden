-- ./run.sh incognito=1 _build/tests/sketch_stream.g.bin
-- run: sketch: concurrent writers, stalled reader, replay and reconnect passed

const LINES int = 800
const TOTAL int = 1 + 2 * LINES

-- Make both cells contribute before either one can finish its line.
fn write out wchan sketch.drawing.Edit, ink byte, started wchan bool, gate rchan bool = {
  for i in 0..LINES {
    try send out sketch.drawing.Line { sketch.drawing.Stroke { x = u16 (i % 512), y = u16 (i / 512), ink = ink } }
    if i == 0 then {
      try send started true
      assert try recv gate
    }
  }
}

-- Compare the total order byte for byte even when the batch boundaries differ.
global order arr TOTAL byte = arr TOTAL byte

fn read inbox rchan arr sketch.drawing.Stroke, record bool, markers int = {
  var next = arr 2 int
  var n = 0
  while n < order.len + markers {
    let batch = try recv inbox
    assert batch.len > 0
    for i in 0..batch.len {
      let s = batch[i]
      assert n < order.len + markers
      if n >= order.len then {
        assert s.ink == 3 && int s.x == n - order.len
        n = n + 1
        continue
      }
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

-- With one subscription gone the other writer must still see its edit
-- next. This also catches a replay spilling into the live stream.
fn mark survivor ref sketch.drawing.Drawing, i int = {
  try send survivor.edit sketch.drawing.Line { sketch.drawing.Stroke { x = u16 i, ink = 3 } }
  let batch = try recv survivor.updates
  assert batch.len == 1 && batch[0].ink == 3 && int batch[0].x == i
}

-- Fill out a page exactly. A fresh reader must finish opening
-- without waiting for a subsequent edit.
fn main = {
  use sketch.drawing
  var book, service = drawing.start ()
  var a = drawing.open (ref book) false
  assert (try recv a.updates).len == 0
  try send a.edit drawing.Line { drawing.Stroke { x = u16 drawing.SIDE } }
  try send a.edit drawing.Line { drawing.Stroke { ink = 2 } }
  var slow = drawing.open (ref book) true
  let started, ready = channel bool
  let resume, gate = channel bool
  let one = try spawn cell write (clone a.edit) 0 (clone started) (clone gate)
  let two = try spawn cell write (clone slow.edit) 1 started gate
  for _ in 0..2 { assert try recv ready }
  for _ in 0..2 { try send resume true }
  read (clone a.updates) true 0
  assert order[1] != order[2]
  assert try await one == 0
  assert try await two == 0
  read (clone slow.updates) false 0
  var gone = drawing.open (ref book) true
  let _ = try recv gone.updates
  drop gone
  var b = drawing.open (ref book) true
  read (clone b.updates) false 0
  drop a
  mark (ref b) 0
  var first = drawing.open (ref book) false
  read (clone first.updates) false 1
  drop b
  mark (ref first) 1
  var second = drawing.open (ref book) true
  read (clone second.updates) false 2
  mark (ref second) 2
  let live = try recv first.updates
  assert live.len == 1 && live[0].ink == 3 && live[0].x == 2
  let pages = drawing.LIMIT / drawing.BATCH
  for _ in order.len + 3..drawing.LIMIT { try send first.edit drawing.Line { drawing.Stroke { } } }
  assert !send first.edit drawing.Line { drawing.Stroke { } }
  let exact = drawing.open (ref book) true
  for _ in 0..pages { assert (try recv exact.updates).len == drawing.BATCH }
  assert (try recv exact.updates).len == 0
  drop book
  assert try await service == 0
  print "sketch: concurrent writers, stalled reader, replay and reconnect passed\n"
}
