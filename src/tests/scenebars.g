-- tests.scenebars: a scroll group's bars (cell/scene.h, "Scrollbars") in
-- std.scene.store and std.scene.host, with no GPU: the rail and the
-- thumb by the group's sizes and its scroll, the rows a frame has of
-- them and where, what a pick finds on them, and how they go.
--   ./run.sh incognito=1 _build/tests/scenebars.g.bin
-- run: scenebars: a thumb is as much of its rail as the clip is of the content and as far along it as the scroll, on whole pixels, at least 24 long, shorter where both axes scroll, and none where nothing scrolls
-- run: scenebars: a frame has a bar's rows after what is in its group and before what comes next, a pick on the band along the edge finds the bar and the wheel there its group, and the thumb is wide with a rail under the pointer
-- run: scenebars: a bar goes over a fifth of a second from the tick after it is told to, shows at once when shown again, and goes with its node
-- run: scenebars: over 1000 boxes in a group whose bars show, a pointer's move asks whether it is still on the group in <n> ns
fn main = {
  use std.scene.host std.scene.store
  host.mode = host.Mode { w = 400, h = 400, period = 10000000 }
  store.setperiod host.mode.period
  host.clients[0] = host.Client { used = true, gen = 1 }
  store.stamps[0] = store.Stamp { gen = 1 }
  store.make 0
  geometry ()
  rows ()
  goes ()
  costs ()
}

fn put n std.scene.Node = {
  if std.scene.store.put 0 n "" 0 std.scene.NoReason != std.scene.NoReason then panic "scenebars: FAILED: a record was refused\n"
}

-- The scroll group the test's bars are of: node 1, 100 by h at 10, 20,
-- its content wide by tall, scrolled to scrolly.
fn group h f32, wide f32, tall f32, scrolly f32 -> int = {
  put std.scene.Node { id = 1, kind = std.scene.Group, x = 10, y = 20, w = 100, h = h, flags = std.scene.NODE_SCROLL, contentw = wide, contenth = tall, scrolly = scrolly }
  std.scene.store.node 0 1
}

-- The reference's numbers with Garden's line 8 in from the edge: a clip
-- of 336 over a content of 1008 has a rail of 328 from 4, a thumb a
-- third of it, 109 on whole pixels, at 4 when the scroll is 0, at 114
-- half way, and with its end 4 from the clip's at the end.
fn geometry = {
  use std.scene.store
  let i = group 336 0 1008 0
  var r = store.rail i 0 false 1
  assert r.start == 4 && r.span == 328 && r.thumb == 109 && r.place == 4 && r.more == 672 && r.thick == 8
  r = store.rail i 0 true 1
  assert r.start == 1 && r.span == 334 && r.thumb == 111 && r.thick == 14
  assert (store.rail i 0 false 2).thumb == 109.5
  assert (store.rail i 1 false 1).span == 0
  let _ = group 336 0 1008 (-336)
  assert (store.rail i 0 false 1).place == 114
  let _ = group 336 0 1008 (-672)
  r = store.rail i 0 false 1
  assert r.place + r.thumb == 332
  let _ = group 336 0 100000 0
  assert (store.rail i 0 false 1).thumb == 24
  let _ = group 336 300 1008 0
  assert (store.rail i 0 false 1).span == 317
  r = store.rail i 1 false 1
  assert r.start == 4 && r.span == 81 && r.thumb == 27
  let _ = group 336 0 336 0
  assert (store.rail i 0 false 1).span == 0
  let _ = group 6 0 60 0
  assert (store.rail i 0 false 1).span == 0
  print "scenebars: a thumb is as much of its rail as the clip is of the content and as far along it as the scroll, on whole pixels, at least 24 long, shorter where both axes scroll, and none where nothing scrolls\n"
}

-- How many rows of frame f are a bar's, and the last of them, the thumb.
fn bars f ref std.scene.store.Frame -> int, int = {
  var n = 0
  var last = -1
  for j in 0..f.rows.len {
    if f.rows[j].tree.bar != 0 then {
      n = n + 1
      last = j
    }
  }
  n, last
}

-- The row of frame f that is node id's own.
fn rowof f ref std.scene.store.Frame, id u32 -> int = {
  for j in 0..f.rows.len {
    if f.rows[j].tree.node.id == id && f.rows[j].tree.bar == 0 then return j
  }
  panic "scenebars: FAILED: a node has no row\n"
}

-- The group with a box in it that takes input and a box after it: no
-- bar until it is shown; then the band and the thumb, after the box in
-- the group and before the one after it; the pointer on the band is on
-- the bar, the wheel there is the group's, and beside it the box's;
-- and under the pointer the thumb is wide over a rail, and darker held.
fn rows = {
  use std.scene.host std.scene std.scene.store
  let i = group 336 0 1008 0
  put scene.Node { id = 2, parent = 1, kind = scene.Box, w = 100, h = 1008, flags = scene.NODE_INPUT }
  put scene.Node { id = 3, kind = scene.Box, order = 1, x = 200, w = 50, h = 50, color = 0x3C00000000003C00 }
  host.compose 1 100 0 0 true 1 1 1 false
  let none, _ = bars host.snapshots[1].frame
  assert none == 0
  store.barshow i
  host.compose 2 101 0 0 true 1 1 1 false
  let f = ref host.snapshots[0].frame
  let n, thumb = bars f
  assert n == 2 && thumb > rowof f 2 && thumb < rowof f 3
  let t = f.rows[thumb].tree
  assert t.bar == 1 && t.x == 98 && t.y == 24 && t.node.w == 8 && t.node.h == 109 && t.node.color >> 48 == 0x38CD && t.node.radii[0] == 4
  let band = f.rows[thumb - 1]
  assert band.input && band.tree.x == 94 && band.tree.y == 20 && band.tree.node.w == 16 && band.tree.node.h == 336 && band.tree.node.color == 0
  let on = host.pickframe host.snapshots[0] 100 200 (-1)
  assert on.node == 1 && on.bar == 1 && on.oy == 20
  assert (host.pickframe host.snapshots[0] 50 200 (-1)).node == 2 && (host.pickframe host.snapshots[0] 50 200 (-1)).bar == 0
  let wheel = host.pickframe host.snapshots[0] 100 200 0
  assert wheel.node == 1 && host.scrollnode wheel == i
  assert store.barpoint i 1 0 && !store.barpoint i 1 0
  host.compose 3 102 0 0 true 1 1 1 false
  let g = ref host.snapshots[1].frame
  let wide, wthumb = bars g
  assert wide == 3 && g.rows[wthumb].tree.node.w == 14 && g.rows[wthumb].tree.x == 95 && g.rows[wthumb].tree.node.color >> 48 == 0x399A
  assert g.rows[wthumb - 1].tree.x == 94 && g.rows[wthumb - 1].tree.node.w == 16 && g.rows[wthumb - 1].tree.node.h == 336
  assert store.barpoint i 1 1
  host.compose 4 103 0 0 true 1 1 1 false
  let _, held = bars host.snapshots[0].frame
  assert host.snapshots[0].frame.rows[held].tree.node.color >> 48 == 0x3B33
  assert store.barpoint i 0 0
  print "scenebars: a frame has a bar's rows after what is in its group and before what comes next, a pick on the band along the edge finds the bar and the wheel there its group, and the thumb is wide with a rail under the pointer\n"
}

-- What a bar costs a pointer's move while it shows and the pointer is
-- on its group and not on the bar: two picks, one an axis, to know the
-- pointer is still on the group (sys.desktop.rebar). Over a group of
-- 1,000 boxes that are all in the frame, the mean of 100.
fn costs = {
  use std.scene std.scene.host std.scene.store
  let i = group 336 300 1008 0
  for j in 0..1000 { put scene.Node { id = u32 (10 + j), parent = 1, kind = scene.Box, x = f32 (j % 25) * 4, y = f32 (j / 25) * 8, w = 3, h = 7, color = 0x3C00000000003C00 } }
  store.barshow i
  host.compose 14 500 0 0 true 1 1 1 false
  assert host.snapshots[0].frame.drawn >= 1000
  let t0 = cpuTicks ()
  var found = 0
  for _ in 0..100 {
    if (host.pickframe host.snapshots[0] 50 100 0).node == 1 then found = found + 1
    if (host.pickframe host.snapshots[0] 50 100 1).node == 1 then found = found + 1
  }
  let ns = (cpuTicks () - t0) * 10000000 / cpuHz ()
  assert found == 200
  print "scenebars: over 1000 boxes in a group whose bars show, a pointer's move asks whether it is still on the group in " ns " ns\n"
}

-- The thumb's alpha in the frame composed last, 0 for no bar.
fn alpha s int -> float = {
  let n, thumb = bars std.scene.host.snapshots[s].frame
  if n == 0 then return 0
  std.scene.store.unhalf (std.scene.host.snapshots[s].frame.rows[thumb].tree.node.color >> 48)
}

-- A bar told to go is whole in the frames until its scene's next tick,
-- then less by the tick, evenly, and gone a fifth of a second on, 20
-- ticks of 10 ms, when the scene rests; shown again while it goes it is
-- whole at once; and it goes with its node.
fn goes = {
  use std.scene.store std.scene.host
  let i = store.node 0 1
  host.compose 5 200 0 0 true 1 1 1 false
  assert alpha 1 > 0.59
  store.barhide i
  assert store.lively[0]
  host.compose 6 300 0 0 true 1 1 1 false
  let first = alpha 0
  assert first > 0.56 && first < 0.58 && store.stillmoving == 1
  host.compose 7 309 0 0 true 1 1 1 false
  let half = alpha 1
  assert half > 0.29 && half < 0.31
  store.barshow i
  host.compose 8 310 0 0 true 1 1 1 false
  assert alpha 0 > 0.59
  store.barhide i
  host.compose 9 400 0 0 true 1 1 1 false
  host.compose 10 420 0 0 true 1 1 1 false
  assert alpha 0 == 0 && store.barof i < 0
  host.compose 11 421 0 0 true 1 1 1 false
  assert !store.lively[0] && store.stillmoving == 0
  store.barshow i
  host.compose 12 422 0 0 true 1 1 1 false
  assert alpha 0 > 0.59
  assert store.delete 0 1
  host.compose 13 423 0 0 true 1 1 1 false
  assert alpha 1 == 0 && store.barof i < 0
  print "scenebars: a bar goes over a fifth of a second from the tick after it is told to, shows at once when shown again, and goes with its node\n"
}
