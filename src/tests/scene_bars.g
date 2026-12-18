-- tests.scene_bars: a scroll group's bars (docs/scene.md 3.9) in
-- std.scene.store and std.scene.host, with no GPU: the rail and the
-- thumb by the group's sizes and its scroll, the rows a frame has of
-- them and where, what a pick finds on them, and how they go.
--   ./run.sh incognito=1 _build/tests/scene_bars.g.bin
-- run: scene_bars: a thumb is as much of its rail as the clip is of the content and as far along it as the scroll, on whole pixels, at least 24 long, shorter where both axes scroll, and none where nothing scrolls, and a rail ends short of a round corner by the reach of the turn at each end, where a put's curve has the radius
-- run: scene_bars: a frame has a bar's rows after what is in its group and before what comes next, a pick on the band along the edge finds the bar and the wheel there its group, and the thumb is wide with a rail under the pointer
-- run: scene_bars: a bar goes over a fifth of a second from the tick after it is told to, shows at once when shown again, and is gone with its node, with its group's scrolling and with a scene no frame has
-- run: scene_bars: where both axes have a bar the band along an edge is as long as the rail under the pointer, and the corner past it is neither's
-- run: scene_bars: over 1000 boxes in a group whose bars show, a pointer's move asks whether it is still on the group in <n> ns
-- run: scene_bars: a frame of seven full scenes has room for the rows of their bars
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
  corner ()
  costs ()
  brim ()
}

fn put n std.scene.Node = {
  if std.scene.store.put 0 n "" 0 std.scene.NoReason != std.scene.NoReason then panic "scene_bars: FAILED: a record was refused\n"
}

-- The scroll group the test's bars are of: node 1, 100 by h at 10, 20,
-- its content wide by tall, scrolled to scrolly.
fn group h f32, wide f32, tall f32, scrolly f32 -> int = {
  put { id = 1, kind = std.scene.Group, x = 10, y = 20, w = 100, h = h, flags = std.scene.NODE_SCROLL, contentw = wide, contenth = tall, scrolly = scrolly }
  std.scene.store.node 0 1
}

-- The reference's numbers with Garden's line 8 in from the edge: a clip
-- of 336 over a content of 1008 has a rail of 328 from 4, a thumb a
-- third of it, 109 on whole pixels, at 4 when the scroll is 0, at 114
-- half way, and with its end 4 from the clip's at the end. A group
-- less than two bands wide or high, 31 units and not 32, has no bar on
-- either axis, under the pointer or not, so the corner is kept exactly
-- where the content is longer both ways. A rail shorter than the least
-- thumb, beside the corner, is all thumb, and a thumb is never longer
-- than its rail where a pixel is not a unit. A group with corners
-- round by 16 has each cap centred 20.928 in, thin or wide, and
-- one with corners round by 6 as one with none. Of the four corners
-- the bar along the right edge ends short of the two on the right and
-- the one along the bottom of the two at the bottom, each end by its
-- own corner. While a put's curve moves the radii the rail is where
-- the clip's corners are shown: five ticks of 10 ms into a tenth of a
-- second from 40 to none they are 20.
-- A shorter listing puts the same zero offsets as before the wheel.
-- At the least size that shows two bars, a single corner of 16
-- must leave a visible thumb beside the other bar's strip. At 2x
-- the hover rail starts at 13, clear of the corner at 12.5.
-- With only the radius reserved, the wide thumb's outer edge at
-- x = 798.5 ran through the top right corner of this group.
-- Where the shoulders meet, the two turns share the available side.
fn geometry = {
  use std.scene.store std.scene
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
  store.scrollto i 0 (-672)
  store.scrollto i 1 (-200)
  let _ = group 336 0 336 0
  assert store.nodes[i].cur[store.SY] == 0 && store.nodes[i].cur[store.SX] == 0
  assert (store.rail i 0 false 1).span == 0
  let _ = group 6 0 60 0
  assert (store.rail i 0 false 1).span == 0 && (store.rail i 0 true 1).span == 0
  let _ = group 18 300 300 0
  assert (store.rail i 1 true 1).span == 0 && (store.rail i 0 true 1).span == 0 && (store.rail i 0 false 1).span == 0
  let _ = group 40 300 40 0
  assert (store.rail i 1 true 1).span == 98
  let _ = group 31 0 200 0
  assert (store.rail i 0 false 1).span == 0 && (store.rail i 0 true 1).span == 0
  let _ = group 32 0 200 0
  r = store.rail i 0 false 1
  assert r.span == 24 && r.thumb == 24
  let _ = group 31 300 31 0
  assert (store.rail i 1 false 1).span == 0 && (store.rail i 1 true 1).span == 0
  let _ = group 32 300 32 0
  assert (store.rail i 1 false 1).span == 92
  let _ = group 32 300 300 0
  r = store.rail i 0 false 1
  assert (store.rail i 1 false 1).span == 81 && r.span == 13 && r.thumb == 13
  let _ = group 32.5 300 300 (-267.5)
  r = store.rail i 0 false 1.25
  assert r.span == 13.5 && r.thumb == 13.5 && r.place == 4
  put { id = 1, kind = scene.Group, x = 10, y = 20, w = 100, h = 336, radii = scene.round 16, flags = scene.NODE_SCROLL, contenth = 1008 }
  r = store.rail i 0 false 1
  assert r.start > 16.92 && r.start < 16.93 && r.span > 302.14 && r.span < 302.15 && r.place == 17
  r = store.rail i 0 true 1
  assert r.start > 13.92 && r.start < 13.93 && r.span > 308.14 && r.span < 308.15 && r.place == 14
  put { id = 1, kind = scene.Group, x = 10, y = 20, w = 100, h = 336, radii = scene.round 6, flags = scene.NODE_SCROLL, contenth = 1008 }
  r = store.rail i 0 false 1
  assert r.start == 4 && r.span == 328
  for c in 0..4 {
    var radii = arr 4 f32
    radii[c] = 16
    put { id = 1, kind = scene.Group, x = 10, y = 20, w = 100, h = 336, radii = radii, flags = scene.NODE_SCROLL, contenth = 1008 }
    r = store.rail i 0 false 1
    assert r.place == (if c == 1 then f32 17 else 4) && store.snap (r.start + r.span) 1 == (if c == 2 then f32 319 else 332)
    put { id = 1, kind = scene.Group, x = 10, y = 20, w = 336, h = 100, radii = radii, flags = scene.NODE_SCROLL, contentw = 1008, contenth = 100 }
    r = store.rail i 1 false 1
    assert r.place == (if c == 3 then f32 17 else 4) && store.snap (r.start + r.span) 1 == (if c == 2 then f32 319 else 332)
    put { id = 1, kind = scene.Group, w = 100, h = 32, radii = radii, flags = scene.NODE_SCROLL, contentw = 300, contenth = 300 }
    r = store.rail i 0 false 1
    assert r.thumb >= 5 && (c != 1 || r.place == 12 && r.thumb == 5)
    r = store.rail i 0 true 2
    assert r.thumb >= 3 && (c != 1 || store.snap (r.start - 1) 2 == 13)
    put { id = 1, kind = scene.Group, w = 32, h = 100, radii = radii, flags = scene.NODE_SCROLL, contentw = 300, contenth = 300 }
    r = store.rail i 1 false 1
    assert r.thumb >= 5 && (c != 3 || r.place == 12 && r.thumb == 5)
    r = store.rail i 1 true 2
    assert r.thumb >= 3 && (c != 3 || store.snap (r.start - 1) 2 == 13)
  }
  put { id = 1, kind = scene.Group, w = 800, h = 800, radii = scene.round 300, flags = scene.NODE_SCROLL, contenth = 8000 }
  r = store.rail i 0 true 1
  assert r.place == 385 && r.thumb == 24
  assert float (r.place + r.thumb / 2) >= std.paint.cornerheight 1.5 300 800 800 300 300
  put { id = 1, kind = scene.Group, w = 800, h = 800, radii = scene.round 360, flags = scene.NODE_SCROLL, contentw = 8000 }
  r = store.rail i 1 true 1
  assert r.start == 393 && r.span == 14 && r.thumb == 14
  put { id = 1, kind = scene.Group, x = 10, y = 20, w = 100, h = 336, radii = scene.round 40, flags = scene.NODE_SCROLL, contenth = 1008 }
  assert (store.rail i 0 false 1).place == 48
  put { id = 1, kind = scene.Group, x = 10, y = 20, w = 100, h = 336, flags = scene.NODE_SCROLL, contenth = 1008, curve = scene.Linear, duration = 100 }
  store.advance 0 1
  store.advance 0 5
  r = store.rail i 0 false 1
  assert r.start > 22.1 && r.start < 22.2 && r.start + r.span > 313.8 && r.start + r.span < 313.9
  store.advance 0 20
  assert (store.rail i 0 false 1).start == 4
  print "scene_bars: a thumb is as much of its rail as the clip is of the content and as far along it as the scroll, on whole pixels, at least 24 long, shorter where both axes scroll, and none where nothing scrolls, and a rail ends short of a round corner by the reach of the turn at each end, where a put's curve has the radius\n"
}

-- How many places of the store's table hold a group's bars.
fn used -> int = {
  var n = 0
  for b in 0..std.scene.store.BARS { if std.scene.store.bars[b].used then n = n + 1 }
  n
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
  panic "scene_bars: FAILED: a node has no row\n"
}

-- The group with a box in it that takes input and a box after it: no
-- bar until it is shown; then the band and the thumb, after the box in
-- the group and before the one after it; the pointer on the band is on
-- the bar, the wheel there is the group's, and beside it the box's;
-- and under the pointer the thumb is wide over a rail, and darker held.
fn rows = {
  use std.scene.host std.scene std.scene.store
  let i = group 336 0 1008 0
  put { id = 2, parent = 1, kind = scene.Box, w = 100, h = 1008, flags = scene.NODE_INPUT }
  put { id = 3, kind = scene.Box, order = 1, x = 200, w = 50, h = 50, color = 0x3C00000000003C00 }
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
  print "scene_bars: a frame has a bar's rows after what is in its group and before what comes next, a pick on the band along the edge finds the bar and the wheel there its group, and the thumb is wide with a rail under the pointer\n"
}

-- The group scrolled to its end on both axes with the pointer on its
-- upright bar: the band is as long as the rail drawn, one unit past the
-- thumb's end, so a pick on the thumb's last unit finds the bar, and
-- the corner past the two bands the box under it. Each bar's rail and
-- thumb are inside its band. Even a short rail's bounding box stays
-- inside the smooth corner at the top right. A group too thin for
-- bars has no rows of them.
fn corner = {
  use std.scene.host std.scene std.scene.store
  let i = group 336 300 1008 (-672)
  put { id = 2, parent = 1, kind = scene.Box, w = 300, h = 1008, flags = scene.NODE_INPUT }
  store.barshow i
  assert store.barpoint i 1 0
  host.compose 18 430 0 0 true 1 1 1 false
  let f = ref host.snapshots[0].frame
  let n, _ = bars f
  assert n == 5
  var drawn = 0
  for j in 0..f.rows.len {
    let t = f.rows[j].tree
    if t.bar == 0 then continue
    if f.rows[j].input then {
      if t.bar == 1 then assert t.y + t.node.h == 342
      continue
    }
    drawn = drawn + 1
    if t.bar == 1 then assert t.y + t.node.h == (if t.node.w == 16 then 342 else 341)
    if t.bar == 2 then assert t.node.h == 8
    for b in 0..f.rows.len {
      let d = f.rows[b].tree
      if d.bar == t.bar && f.rows[b].input then assert t.x >= d.x && t.y >= d.y && t.x + t.node.w <= d.x + d.node.w && t.y + t.node.h <= d.y + d.node.h
    }
  }
  assert drawn == 3
  assert (host.pickframe host.snapshots[0] 102 340.5 (-1)).bar == 1 && (host.pickframe host.snapshots[0] 102 341.5 (-1)).bar == 1
  let past = host.pickframe host.snapshots[0] 102 342.5 (-1)
  assert past.node == 2 && past.bar == 0
  var radii = arr 4 f32
  radii[1] = 16
  put { id = 1, kind = scene.Group, w = 100, h = 32, radii = radii, flags = scene.NODE_SCROLL, contentw = 300, contenth = 300 }
  for step in 1..9 {
    let scale = f32 step / 2
    host.compose 19 (430 + u64 step) 0 0 true scale 1 1 false
    let g = ref host.snapshots[1].frame
    var painted = 0
    for j in 0..g.rows.len {
      let t = g.rows[j].tree
      if t.bar != 1 || g.rows[j].input then continue
      painted = painted + 1
      let gap = store.pixel 100 scale - store.pixel (float t.x + float t.node.w) scale
      assert gap >= 1 && store.snap t.x scale >= 84
      assert float (store.snap t.y scale) >= std.paint.cornerheight (float gap / float scale) 16 100 32 0 0
    }
    assert painted == 2
  }
  let _ = group 18 300 300 0
  host.compose 20 439 0 0 true 1 1 1 false
  let short, _ = bars (ref host.snapshots[0].frame)
  assert short == 0
  assert store.barpoint i 0 0
  print "scene_bars: where both axes have a bar the band along an edge is as long as the rail under the pointer, and the corner past it is neither's\n"
}

-- What a bar costs a pointer's move while it shows and the pointer is
-- on its group and not on the bar: two picks, one an axis, to know the
-- pointer is still on the group (sys.desktop.rebar). Over a group of
-- 1,000 boxes that are all in the frame, the mean of 100.
fn costs = {
  use std.scene.host
  let i = group 336 300 1008 0
  for j in 0..1000 {
    put { id = u32 (10 + j), parent = 1, kind = std.scene.Box, x = f32 (j % 25) * 4, y = f32 (j / 25) * 8, w = 3, h = 7, color = 0x3C00000000003C00 }
  }
  std.scene.store.barshow i
  host.compose 22 500 0 0 true 1 1 1 false
  assert host.snapshots[0].frame.drawn >= 1000
  let t0 = cpuTicks ()
  var found = 0
  for _ in 0..100 {
    if (host.pickframe host.snapshots[0] 50 100 0).node == 1 then found = found + 1
    if (host.pickframe host.snapshots[0] 50 100 1).node == 1 then found = found + 1
  }
  let ns = (cpuTicks () - t0) * 10000000 / cpuHz ()
  assert found == 200
  print "scene_bars: over 1000 boxes in a group whose bars show, a pointer's move asks whether it is still on the group in " ns " ns\n"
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
-- whole at once; and it goes with its node, its place in the table
-- free as soon as the node is deleted or made another kind. A group
-- that scrolls no more has no bars, and none, held as they were, when it
-- scrolls again;
-- the pointer on a bar that goes is nothing to the store until it is
-- shown; and a scene no frame has loses its bars, as one emptied does.
fn goes = {
  use std.scene.store std.scene std.scene.host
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
  assert used () == 0
  host.compose 13 423 0 0 true 1 1 1 false
  assert alpha 1 == 0 && store.barof i < 0
  let _ = group 336 0 1008 0
  store.barshow i
  assert store.barpoint i 1 1
  host.compose 14 424 0 0 true 1 1 1 false
  assert alpha 0 > 0.89
  put { id = 1, kind = scene.Group, x = 10, y = 20, w = 100, h = 336 }
  let _ = group 336 0 1008 0
  host.compose 15 425 0 0 true 1 1 1 false
  assert alpha 1 == 0
  store.barshow i
  put { id = 1, kind = scene.Box, x = 10, y = 20, w = 100, h = 336 }
  assert used () == 0
  let _ = group 336 0 1008 0
  store.barshow i
  store.barhide i
  assert !store.barpoint i 1 0 && store.barlevel (store.barof i) == 1
  host.clients[0].used = false
  host.compose 16 426 0 0 true 1 1 1 false
  host.clients[0].used = true
  assert store.barof i < 0
  host.compose 17 427 0 0 true 1 1 1 false
  assert alpha 1 == 0
  store.barshow i
  store.clearnodes 0
  assert used () == 0
  print "scene_bars: a bar goes over a fifth of a second from the tick after it is told to, shows at once when shown again, and is gone with its node, with its group's scrolling and with a scene no frame has\n"
}

-- Every scene full, 28,672 nodes, and as many groups as show bars at
-- once, each with one bar under the pointer and the other held: the
-- frame has a row for every node and the bars' 48, which is all it has
-- room for.
fn brim = {
  use std.scene.store std.scene std.scene.host
  assert store.delete 0 1
  for k in 0..host.CLIENTS {
    if k > 0 then {
      host.clients[k] = host.Client { used = true, gen = 1 }
      store.stamps[k] = store.Stamp { gen = 1 }
      store.make k
    }
    for j in 0..store.NODES {
      var n = scene.Node { id = u32 (j + 1), kind = scene.Group, w = 100, h = 100 }
      if k == 0 && j < store.BARS then {
        n.flags = scene.NODE_SCROLL
        n.contentw = 300
        n.contenth = 300
      }
      if store.put k n "" 0 scene.NoReason != scene.NoReason then panic "scene_bars: FAILED: a full scene refused a node\n"
    }
  }
  for j in 0..store.BARS {
    store.barshow j
    assert store.barpoint j 1 2
  }
  host.compose 24 600 0 0 true 1 1 1 false
  let f = ref host.snapshots[0].frame
  let n, _ = bars f
  assert n == 48 && f.rows.len == host.CLIENTS * store.NODES + 48
  print "scene_bars: a frame of seven full scenes has room for the rows of their bars\n"
}
