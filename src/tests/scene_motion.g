-- tests.scene_motion: std.scene.store's motion (docs/scene.md 3.4;
-- docs/scene.md 3.4) with no host and no GPU: records put into
-- scene 0 and the scene advanced a tick at a time.
--   ./run.sh incognito=1 _build/tests/scene_motion.g.bin
-- A spring's presented value is compared at every tick with the spring's
-- equation of motion integrated in small steps, which shares nothing
-- with the closed form but the stiffness and the damping; a cubic curve
-- with its own curve solved by halving.
-- run: scene_motion: a period halved moved neither a curve begun at the first ticks nor one in a scene that sat out
-- run: scene_motion: three springs and five curves within <n> millionths of a unit of their equations at every tick
-- run: scene_motion: a put to a moving spring went on from where it was and as fast, within <n> millionths
-- run: scene_motion: a frame four ticks late showed what its tick's number says
-- run: scene_motion: a spring put again in a scene not advanced for a second went on as fast as it was, whatever the period became meanwhile, within <n> millionths
-- run: scene_motion: each came to rest at its record's bits, and stayed
-- run: scene_motion: a node put at a start and then at its target in one frame moved from the start
-- run: scene_motion: a color moved premultiplied
-- run: scene_motion: a spring past an alpha of 1 kept its color, and an alpha of infinity is 1 in motion as at rest
-- run: scene_motion: a node put to exit went when it came to rest, and one put again stayed
-- run: scene_motion: a moving node put to exit went when its motion ended, and the mount that named a CELL node went with it
-- run: scene_motion: springs of 67 ms and of 49 days put one after the other 20 times stayed within twice the range
-- run: scene_motion: a period halved under a curve and a spring, and doubled and made seven thirds under a spring, moved none, within <n> millionths, and each rested at its record
-- run: scene_motion: 1000 moving nodes advanced in <n> us a tick
-- Springs that swing, that do not, and that are slower still; then the curves.
fn main = {
  use std.scene.store std.scene
  store.make 0
  firstticks ()
  let unit = float store.period / 1000000000
  var tick = u64 100
  var worst = float 0
  for m in 0..8 {
    let curve = if m < 3 then scene.Spring else match m {
      3 => scene.Linear
      4 => scene.Ease
      5 => scene.EaseIn
      6 => scene.EaseOut
      _ => scene.EaseInOut
    }
    let bounce = if m == 0 then f32 0.4 else if m == 2 then f32 (-0.5) else f32 0
    let id = u32 (m + 1)
    put (box id 10 20)
    tick = tick + 1
    store.advance 0 tick
    var moved = box id 110 20
    moved.curve = curve
    moved.duration = 400
    moved.bounce = bounce
    put moved
    var body = Body { x = -100, v = 0 }
    var rested = false
    for n in 1..400 {
      tick = tick + 1
      store.advance 0 tick
      let i = store.node 0 id
      let want = if curve == scene.Spring then 110 + swing (ref body) 0.4 (float bounce) unit else 10 + 100 * along curve (float n * unit / 0.4)
      if store.nodes[i].moving then {
        assert !rested
        worst = larger worst (float store.nodes[i].cur[0] - want)
      } else {
        if !rested then assert larger 0 (float store.nodes[i].cur[0] - want) < 0.005
        rested = true
        assert store.nodes[i].cur[0] == 110
      }
    }
    assert rested
  }
  assert worst < 0.0005
  print "scene_motion: three springs and five curves within " (int (worst * 1000000)) " millionths of a unit of their equations at every tick\n"
  retargets ()
  late ()
  print "scene_motion: each came to rest at its record's bits, and stayed\n"
  enters ()
  colors ()
  exits ()
  pumped ()
  periods ()
  many ()
}

-- A box of scene 0 at x, y.
fn box id u32, x f32, y f32 -> std.scene.Node = std.scene.Node { id = id, kind = std.scene.Box, x = x, y = y, w = 10, h = 10, color = 0x3C003C003C003C00 }

fn put n std.scene.Node = {
  if std.scene.store.put 0 n "" 0 std.scene.NoReason != std.scene.NoReason then panic "scene_motion: FAILED: a record was refused\n"
}

fn larger most float, d float -> float = {
  let a = if d < 0 then -d else d
  if a > most then a else most
}

-- A spring's body: how far it is from its target, and how fast.
type Body = rec x float, v float

-- A body a tick later, by its equation of motion in 400 steps of the
-- fourth order: a pull of the stiffness squared times how far it is, and
-- a drag of twice the damping times the stiffness times how fast.
-- Returns how far it then is.
fn swing b ref Body, seconds float, bounce float, unit float -> float = {
  let w = 2 * std.math.PI / seconds
  let z = if bounce >= 0 then 1 - bounce else 1 / (1 + bounce)
  let h = unit / 400
  for _ in 0..400 {
    let a1 = -w * w * b.x - 2 * z * w * b.v
    let x2 = b.x + b.v * h / 2
    let v2 = b.v + a1 * h / 2
    let a2 = -w * w * x2 - 2 * z * w * v2
    let x3 = b.x + v2 * h / 2
    let v3 = b.v + a2 * h / 2
    let a3 = -w * w * x3 - 2 * z * w * v3
    let x4 = b.x + v3 * h
    let v4 = b.v + a3 * h
    let a4 = -w * w * x4 - 2 * z * w * v4
    b.x = b.x + h * (b.v + 2 * v2 + 2 * v3 + v4) / 6
    b.v = b.v + h * (a1 + 2 * a2 + 2 * a3 + a4) / 6
  }
  b.x
}

-- How far along a cubic curve is at u of its time: the parameter at
-- which the curve's time is u found by halving, then the curve there.
fn along curve std.scene.Curve, u float -> float = {
  use std.scene
  if u >= 1 then return 1
  if curve == scene.Linear then return u
  let x1 = if curve == scene.Ease then 0.25 else if curve == scene.EaseOut then float 0 else 0.42
  let y1 = if curve == scene.Ease then 0.1 else float 0
  let x2 = if curve == scene.Ease then 0.25 else if curve == scene.EaseIn then float 1 else 0.58
  var lo = float 0
  var hi = float 1
  for _ in 0..60 {
    let s = (lo + hi) / 2
    if bezier x1 x2 s < u then lo = s else hi = s
  }
  bezier y1 1 ((lo + hi) / 2)
}

-- A cubic Bezier from 0 to 1 with control values a and b, at s.
fn bezier a float, b float, s float -> float = 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s

-- A spring put to a new target while it moves goes on from where it is
-- and as fast: the body that the equation of motion carried to the put
-- is carried on by the new spring's, and the scene shows where it is.
-- At the ninth tick it is under way and fast. The new target is 50, by a stiffer spring that does not swing.
fn retargets = {
  use std.scene.store
  let unit = float store.period / 1000000000
  var tick = u64 1000
  put (box 20 0 0)
  store.advance 0 tick
  var to = box 20 200 0
  to.curve = std.scene.Spring
  to.duration = 600
  to.bounce = 0.3
  put to
  var body = Body { x = -200, v = 0 }
  for _ in 0..9 {
    tick = tick + 1
    store.advance 0 tick
    let _ = swing (ref body) 0.6 0.3 unit
  }
  to.x = 50
  to.duration = 300
  to.bounce = 0
  put to
  body.x = body.x + 200 - 50
  var worst = float 0
  for _ in 0..40 {
    tick = tick + 1
    store.advance 0 tick
    let want = 50 + swing (ref body) 0.3 0 unit
    let i = store.node 0 20
    if store.nodes[i].moving then worst = larger worst (float store.nodes[i].cur[0] - want) else assert store.nodes[i].cur[0] == 50 && larger 0 (50 - want) < 0.005
  }
  assert worst < 0.0005
  print "scene_motion: a put to a moving spring went on from where it was and as fast, within " (int (worst * 1000000)) " millionths\n"
}

-- A frame drawn four ticks late shows what its tick's number says: two
-- nodes by one curve, one advanced at every tick and one whose scene
-- was not advanced for four, are at the same place at the same tick.
-- A scene nobody shows is not advanced while another is, as a client
-- a home hides. A put to its spring then goes on from where the
-- scene last showed it and as fast as it was going there, and the same
-- when the display's period changed while the scene sat out: to half,
-- to twice, and to seven thirds, which is no whole count of ticks.
fn late = {
  use std.scene.store std.scene
  store.make 1
  var tick = u64 5000
  put (box 30 0 0)
  assert store.put 1 (box 30 0 0) "" 0 scene.NoReason == scene.NoReason
  store.advance 0 tick
  store.advance 1 tick
  var to = box 30 300 0
  to.curve = scene.Spring
  to.duration = 500
  to.bounce = 0.2
  put to
  assert store.put 1 to "" 0 scene.NoReason == scene.NoReason
  for n in 0..12 {
    tick = tick + 1
    store.advance 0 tick
    if n < 3 || n > 6 then store.advance 1 tick
  }
  let every = store.nodes[store.node 0 30].cur[0]
  let skipped = store.nodes[store.node 1 30].cur[0]
  assert every == skipped && every > 0 && every != 300
  print "scene_motion: a frame four ticks late showed what its tick's number says\n"
  let was = store.period
  let unit = float was / 1000000000
  var worst = float 0
  for round in 0..4 {
    let period = match round {
      1 => was / 2
      2 => was * 2
      3 => was * 7 / 3
      _ => was
    }
    let id = u32 (31 + round)
    assert store.put 1 (box id 0 40) "" 0 scene.NoReason == scene.NoReason
    tick = tick + 1
    store.advance 0 tick
    store.advance 1 tick
    var far = box id 200 40
    far.curve = scene.Spring
    far.duration = 600
    far.bounce = 0.3
    assert store.put 1 far "" 0 scene.NoReason == scene.NoReason
    var body = Body { x = -200, v = 0 }
    for _ in 0..9 {
      tick = tick + 1
      store.advance 0 tick
      store.advance 1 tick
      let _ = swing (ref body) 0.6 0.3 unit
    }
    for _ in 0..60 {
      tick = tick + 1
      store.advance 0 tick
    }
    store.setperiod period
    let now = float period / 1000000000
    far.x = 50
    far.duration = 300
    far.bounce = 0
    assert store.put 1 far "" 0 scene.NoReason == scene.NoReason
    body.x = body.x + 200 - 50
    for _ in 0..90 {
      tick = tick + 1
      store.advance 1 tick
      let want = 50 + swing (ref body) 0.3 0 now
      let i = store.node 1 id
      if store.nodes[i].moving then worst = larger worst (float store.nodes[i].cur[0] - want) else assert store.nodes[i].cur[0] == 50 && larger 0 (50 - want) < 0.005
    }
    store.advance 0 tick
    store.setperiod was
  }
  assert worst < 0.0005
  print "scene_motion: a spring put again in a scene not advanced for a second went on as fast as it was, whatever the period became meanwhile, within " (int (worst * 1000000)) " millionths\n"
}

-- A node put at a start and then at its target with a curve, before a
-- frame: it moves from the start (docs/scene.md 3.4, "Enter").
fn enters = {
  use std.scene.store
  var tick = u64 9000
  put (box 40 0 0)
  store.advance 0 tick
  put (box 40 500 60)
  var to = box 40 600 60
  to.curve = std.scene.Linear
  to.duration = 160
  put to
  tick = tick + 1
  store.advance 0 tick
  let i = store.node 0 40
  let first = store.nodes[i].cur[0]
  assert first > 500 && first < 520 && store.nodes[i].cur[1] == 60
  for _ in 0..20 {
    tick = tick + 1
    store.advance 0 tick
  }
  assert store.nodes[i].cur[0] == 600 && !store.nodes[i].moving
  print "scene_motion: a node put at a start and then at its target in one frame moved from the start\n"
}

-- A color moves premultiplied: from clear to opaque red, half way it is
-- red at half its alpha, not a darker red.
-- A spring that swings carries the alpha past 1 on its way to an
-- opaque grey of 0.5: the grey shown is never brighter than that.
-- An alpha of infinity is 1 at rest (std.scene.store.clampalpha): a motion has it 1 too.
fn colors = {
  use std.scene.store std.scene
  var tick = u64 12000
  var n = box 50 0 100
  n.color = 0
  put n
  store.advance 0 tick
  n.color = 0x3C00000000003C00
  n.curve = scene.Linear
  n.duration = 320
  put n
  let half = u64 (0.16 / (float store.period / 1000000000))
  for _ in 0..int half {
    tick = tick + 1
    store.advance 0 tick
  }
  let i = store.node 0 50
  let seen = store.shown i
  let alpha = store.unhalf (seen.color >> 48)
  let red = store.unhalf (seen.color & 0xFFFF)
  assert store.nodes[i].moving && alpha > 0.4 && alpha < 0.6 && red > 0.999 && red < 1.001
  for _ in 0..40 {
    tick = tick + 1
    store.advance 0 tick
  }
  assert !store.nodes[i].moving && (store.shown i).color == 0x3C00000000003C00
  print "scene_motion: a color moved premultiplied\n"
  var g = box 51 0 120
  g.color = 0
  put g
  store.advance 0 tick
  g.color = 0x3C00380038003800
  g.curve = scene.Spring
  g.duration = 400
  g.bounce = 0.9
  put g
  var past = false
  var brightest = float 0
  for _ in 0..200 {
    tick = tick + 1
    store.advance 0 tick
    let k = store.node 0 51
    if store.nodes[k].cur[13] > 1 then past = true
    let c = store.shown k
    if store.unhalf (c.color >> 48) > 0 then brightest = larger brightest (store.unhalf (c.color & 0xFFFF))
  }
  assert past && brightest < 0.501
  var o = box 52 0 140
  o.color = 0x7C003C003C003C00
  put o
  store.advance 0 tick
  o.color = 0x7C0000003C003C00
  o.curve = scene.Linear
  o.duration = 320
  put o
  for _ in 0..4 {
    tick = tick + 1
    store.advance 0 tick
  }
  let j = store.node 0 52
  assert store.nodes[j].moving && store.nodes[j].cur[13] == 1 && store.unhalf ((store.shown j).color >> 48) == 1
  print "scene_motion: a spring past an alpha of 1 kept its color, and an alpha of infinity is 1 in motion as at rest\n"
}

-- A node put to exit goes, with its child, when its motion rests; one
-- put again without the flag stays.
-- A node under way, put to exit by a record that changes nothing of
-- it: it goes when the motion it was in ends, not at once. It is a
-- CELL node that a mount names, as a home's of an app is: the mount
-- goes with the node.
fn exits = {
  use std.scene.store std.scene
  var tick = u64 15000
  put (box 60 0 200)
  var child = box 61 2 2
  child.parent = 60
  put child
  put (box 62 0 220)
  store.advance 0 tick
  var out = box 60 0 200
  out.w = 0
  out.flags = scene.NODE_EXIT
  out.curve = scene.EaseIn
  out.duration = 100
  put out
  var kept = box 62 50 220
  kept.flags = scene.NODE_EXIT
  kept.curve = scene.Linear
  kept.duration = 100
  put kept
  tick = tick + 1
  store.advance 0 tick
  assert store.nodeof 0 60 >= 0 && store.nodeof 0 61 >= 0
  put (box 62 50 220)
  for _ in 0..12 {
    tick = tick + 1
    store.advance 0 tick
  }
  assert store.nodeof 0 60 < 0 && store.nodeof 0 61 < 0 && store.nodeof 0 62 >= 0
  print "scene_motion: a node put to exit went when it came to rest, and one put again stayed\n"
  var cell = scene.Node { id = 63, kind = scene.Cell, x = 0, y = 240, w = 40, h = 30, cell = 9 }
  put cell
  store.mounts[1] = store.Mount { 0, 63 }
  store.advance 0 tick
  cell.x = 100
  cell.curve = scene.Linear
  cell.duration = 200
  put cell
  tick = tick + 1
  store.advance 0 tick
  cell.curve = scene.NoCurve
  cell.duration = 0
  cell.flags = scene.NODE_EXIT
  put cell
  for _ in 0..4 {
    tick = tick + 1
    store.advance 0 tick
  }
  assert store.nodeof 0 63 >= 0 && store.mounted 0 63 == 1
  for _ in 0..10 {
    tick = tick + 1
    store.advance 0 tick
  }
  assert store.nodeof 0 63 < 0 && store.mounts[1].node == 0
  print "scene_motion: a moving node put to exit went when its motion ended, and the mount that named a CELL node went with it\n"
}

-- A spring put after a faster one starts with its speed. A client that
-- puts the shortest spring across the whole range and then the longest,
-- over and over, would carry a number any distance: what the scene
-- shows, and the speed it keeps, stay finite and within twice the range.
fn pumped = {
  use std.scene.store
  var tick = u64 17000
  var n = box 70 (-16777216) 0
  put n
  store.advance 0 tick
  var side = f32 16777216
  for _ in 0..20 {
    n.x = side
    n.curve = std.scene.Spring
    n.duration = 67
    n.bounce = 0.9
    put n
    tick = tick + 1
    store.advance 0 tick
    n.x = side - 1
    n.duration = 0xFFFFFFFF
    put n
    for _ in 0..60 {
      tick = tick + 1
      store.advance 0 tick
      let i = store.node 0 70
      let x = store.nodes[i].cur[0]
      let v = store.nodes[i].vel[0]
      assert x >= -33554432 && x <= 33554432 && v == v && v * 0 == 0
    }
    side = -side
  }
  put (box 70 0 0)
  print "scene_motion: springs of 67 ms and of 49 days put one after the other 20 times stayed within twice the range\n"
}

-- The display's period halves while a curve and a spring are under way,
-- as a window moved to a faster screen has it: each goes on from where
-- it was, the spring as its equation of motion has it at the new ticks,
-- and both rest at their records. Then a spring through a period
-- doubled, as a window moved to a slower screen has it after an odd
-- count of ticks, and through one made seven thirds.
fn periods = {
  use std.scene.store std.scene
  let was = store.period
  let unit = float was / 1000000000
  var tick = u64 19000
  put (box 80 0 0)
  put (box 81 0 20)
  store.advance 0 tick
  var line = box 80 600 0
  line.curve = scene.Linear
  line.duration = 1000
  put line
  var spring = box 81 600 20
  spring.curve = scene.Spring
  spring.duration = 1000
  spring.bounce = 0.3
  put spring
  var body = Body { x = -600, v = 0 }
  for _ in 0..30 {
    tick = tick + 1
    store.advance 0 tick
    let _ = swing (ref body) 1 0.3 unit
  }
  let before = float store.nodes[store.node 0 80].cur[0]
  store.setperiod (was / 2)
  var worst = float 0
  var rested = 0
  for n in 1..400 {
    tick = tick + 1
    store.advance 0 tick
    let i = store.node 0 80
    let j = store.node 0 81
    let want = 600 + swing (ref body) 1 0.3 (unit / 2)
    if n == 1 then assert larger 0 (float store.nodes[i].cur[0] - before - 600 * unit / 2) < 0.01
    if store.nodes[i].moving then assert rested == 0 else if rested == 0 then rested = n
    if store.nodes[j].moving then worst = larger worst (float store.nodes[j].cur[0] - want) else assert store.nodes[j].cur[0] == 600 && larger 0 (600 - want) < 0.005
  }
  assert worst < 0.0005 && rested >= 59 && rested <= 61 && store.nodes[store.node 0 80].cur[0] == 600 && !store.nodes[store.node 0 81].moving
  store.setperiod was
  for round in 0..2 {
    let period = if round == 0 then was * 2 else was * 7 / 3
    let id = u32 (83 + round)
    put (box id 0 60)
    tick = tick + 1
    store.advance 0 tick
    var swung = box id 200 60
    swung.curve = scene.Spring
    swung.duration = 600
    swung.bounce = 0.3
    put swung
    var b = Body { x = -200, v = 0 }
    for _ in 0..9 {
      tick = tick + 1
      store.advance 0 tick
      let _ = swing (ref b) 0.6 0.3 unit
    }
    store.setperiod period
    for _ in 0..120 {
      tick = tick + 1
      store.advance 0 tick
      let want = 200 + swing (ref b) 0.6 0.3 (float period / 1000000000)
      let i = store.node 0 id
      if store.nodes[i].moving then worst = larger worst (float store.nodes[i].cur[0] - want) else assert store.nodes[i].cur[0] == 200 && larger 0 (200 - want) < 0.005
    }
    store.setperiod was
  }
  assert worst < 0.0005
  print "scene_motion: a period halved under a curve and a spring, and doubled and made seven thirds under a spring, moved none, within " (int (worst * 1000000)) " millionths, and each rested at its record\n"
}

-- What a tick costs while 1,000 nodes move by one spring.
fn many = {
  use std.scene.store
  var tick = u64 20000
  for j in 0..1000 { put (box (u32 (1000 + j)) (f32 j) 300) }
  store.advance 0 tick
  for j in 0..1000 {
    var to = box (u32 (1000 + j)) (f32 j) 400
    to.curve = std.scene.Spring
    to.duration = 2000
    to.bounce = 0.2
    put to
  }
  tick = tick + 1
  store.advance 0 tick
  let t0 = cpuTicks ()
  for _ in 0..20 {
    tick = tick + 1
    store.advance 0 tick
  }
  let us = (cpuTicks () - t0) * 1000000 / cpuHz () / 20
  store.stillmoving = 0
  store.advance 0 (tick + 1)
  assert store.stillmoving == 1000
  print "scene_motion: 1000 moving nodes advanced in " us " us a tick\n"
}

-- Two cases a period's change must not move, run before any other
-- scene has ticks. A curve that began at the display's first ticks has
-- run more ticks of the shorter period than were counted, so its start
-- falls before tick 0. And a scene that sat out while another was
-- shown: its motion ran on meanwhile, as one whose frame came late, so
-- it is where the shown one is.
fn firstticks = {
  use std.scene.store std.scene
  let was = store.period
  let unit = float was / 1000000000
  store.make 2
  store.make 3
  var slow = box 82 0 0
  assert store.put 2 slow "" 0 scene.NoReason == scene.NoReason
  assert store.put 3 slow "" 0 scene.NoReason == scene.NoReason
  store.advance 2 13
  store.advance 3 13
  slow.x = 1000
  slow.curve = scene.Linear
  slow.duration = 100000
  assert store.put 2 slow "" 0 scene.NoReason == scene.NoReason
  assert store.put 3 slow "" 0 scene.NoReason == scene.NoReason
  var early = u64 13
  for n in 0..600 {
    early = early + 1
    store.advance 2 early
    if n < 30 then store.advance 3 early
  }
  let shown = float store.nodes[store.node 2 82].cur[0]
  store.setperiod (was / 2)
  early = early + 1
  store.advance 2 early
  store.advance 3 early
  let after = float store.nodes[store.node 2 82].cur[0]
  let satout = float store.nodes[store.node 3 82].cur[0]
  assert larger 0 (after - shown - 1000 * unit / 2 / 100) < 0.01 && larger 0 (satout - after) < 0.01
  store.setperiod was
  print "scene_motion: a period halved moved neither a curve begun at the first ticks nor one in a scene that sat out\n"
  slow.curve = scene.NoCurve
  slow.duration = 0
  assert store.put 2 slow "" 0 scene.NoReason == scene.NoReason
  assert store.put 3 slow "" 0 scene.NoReason == scene.NoReason
}
