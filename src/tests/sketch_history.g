-- Boot the same private disk repeatedly with tests/sketch-history.py.
-- Use the app's own coroutine, input handler and rasterizer without a display.
-- One visible edit without a lift must disappear at the next boot.
fn main = {
  use sketch.drawing sketch.client
  let edit, edits = channel drawing.Edit
  let join, joins = channel drawing.Join
  var book = drawing.Book { edit, join }
  let _ = spawn coro sketch.keep edits joins
  var d = drawing.open (ref book) false
  client.side = drawing.SIDE
  let start = cpuTicks ()
  client.begin (ref d)
  let elapsed = cpuTicks () - start
  let n = client.lines
  print "history: opened " n " in " (us elapsed) " us\n"
  assert sketch.paper.len == n
  for i in 0..n {
    let line = sketch.paper[i]
    let j = i % 16
    assert int line.x == 24 + 20 * (if j == 0 then 0 else j - 1)
    assert int line.x1 == 24 + 20 * j
    assert int line.y == i / 16 % 512 && line.y == line.y1
    assert line.ink == 1 && line.radius == 3
  }
  if n == drawing.LIMIT then {
    assert !send d.edit drawing.Line { drawing.Stroke { } }
    print "history: full\n"
    return
  }
  let goal = if n < 256 then 256 else if n == 256 then 4096 else if n == 4096 then 32768 else if n == 32768 then drawing.LIMIT - 256 else drawing.LIMIT
  for _ in 0..8 {
    let a = cpuTicks ()
    for j in 0..16 { sample (ref d) j }
    let b = cpuTicks ()
    lift (ref d)
    let c = cpuTicks ()
    print "history: " n " draw16 " (us (b - a)) " lift " (us (c - b)) " us\n"
  }
  while client.lines < goal { sample (ref d) (client.lines % 16) }
  if n == 0 then print "history: lifting at 256\n"
  lift (ref d)
  assert sketch.paper.len == goal
  if goal != drawing.LIMIT then {
    sample (ref d) 0
    assert sketch.paper.len == goal + 1
  }
  print "history: committed " goal " live " client.lines "\n"
}

fn sample d ref sketch.drawing.Drawing, i int = {
  use sketch.client std.scene
  client.point d { kind = scene.MsgPointer, what = (if i == 0 then scene.PointerDown else scene.PointerMove), button = scene.BUTTON_LEFT, buttons = 2, x = f32 (24 + 20 * i), y = f32 (client.lines / 16 % 512) }
  client.update (try recv d.updates)
}

-- The edit Channel is a rendezvous. The service cannot take this
-- clean lift until the preceding commit returns.
fn lift d ref sketch.drawing.Drawing = {
  sketch.client.point d { kind = std.scene.MsgPointer, what = std.scene.PointerUp, button = std.scene.BUTTON_LEFT }
  assert send d.edit sketch.drawing.Lift == (sketch.client.lines < sketch.drawing.LIMIT)
}

fn us ticks int -> int = ticks * 1000000 / cpuHz ()
