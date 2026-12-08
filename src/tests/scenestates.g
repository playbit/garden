-- tests.scenestates: a node's looks in its states (cell/scene.h, "States";
-- docs/ui_plan.md 3.9) in std.scene.store, with no host and no GPU:
-- records and states' records put into scene 0, the states set as a
-- host sets them, and the scene advanced a tick at a time.
--   ./run.sh incognito=1 _build/tests/scenestates.g.bin
-- run: scenestates: a hovered box went to its hover color by its curve, half way at half, and back
-- run: scenestates: pressed shows before hovered, and what is under a group that says STATES shows its states with the node that takes input
-- run: scenestates: a node put under the group while it is pressed looks pressed, a state with no fields takes the look back, and a node made anew has none
-- run: scenestates: a group that says STATES under a pressed one is not pressed, a look goes with the node it was for, and a node is in a state by where it is in the tree now
-- run: scenestates: a row hovered through a button keeps its hover when the button goes, a motion starts from the color on screen, and a put that moves a node into or out of a hovered group takes it to its look there by its curve
-- run: scenestates: an image's box shows its state's source while the image holds it, and no color a state gave it as a box of one
-- run: scenestates: a box under a group that takes input quietly is quiet, and one that takes input itself is not
-- run: scenestates: twelve records that are not states' were refused, each for its reason
-- run: scenestates: 3800 nodes with a look, 31 groups deep: the pointer onto one in <n> us, onto the next in <n> us, and a frame's reading of their looks in <n> us
-- run: scenestates: a field that has the keys is focused with the group it is in, pressed shows before focused and focused before hovered, and a field that goes is focused no more
-- run: scenestates: a scene emptied keeps no look for the next
fn main = {
  std.scene.store.make 0
  moves ()
  owns ()
  comes ()
  changes ()
  flows ()
  images ()
  quiets ()
  refuses ()
  many ()
  focuses ()
  clears ()
}

const A u64 = 0x3C00000000003C00
const B u64 = 0x3C003C0000000000
const C u64 = 0x3C0000003C000000
const D u64 = 0x3C003C003C003C00

-- A box of scene 0 at x, 0, in color A.
fn box id u32, parent u32, x f32 -> std.scene.Node = std.scene.Node { id = id, parent = parent, kind = std.scene.Box, x = x, w = 10, h = 10, color = A }

fn put n std.scene.Node = {
  if std.scene.store.put 0 n "" 0 std.scene.NoReason != std.scene.NoReason then panic "scenestates: FAILED: a record was refused\n"
}

-- A state's record for node id: its color in state s.
fn look id u32, s u32, color u64 = {
  if std.scene.store.state 0 std.scene.State { id = id, state = s, fields = std.scene.STATE_COLOR, color = color } != std.scene.NoReason then panic "scenestates: FAILED: a state was refused\n"
}

-- The color node id shows now.
fn color id u32 -> u64 = {
  let i = std.scene.store.node 0 id
  (std.scene.store.shown i).color
}

-- A box that takes input, with a curve, hovered: it goes to its hover
-- color over the curve's time, half way there half way through, is at
-- it to the bit when the motion rests, and goes back the same way.
fn moves = {
  use std.scene.store std.scene
  var tick = u64 100
  var n = box 1 0 0
  n.flags = scene.NODE_INPUT | scene.NODE_QUIET
  n.curve = scene.Linear
  n.duration = 320
  put n
  look 1 scene.STATE_HOVER B
  store.advance 0 tick
  assert color 1 == A
  assert store.point 0 1 0
  let half = u64 (0.16 / (float store.period / 1000000000))
  for _ in 0..int half {
    tick = tick + 1
    store.advance 0 tick
  }
  let i = store.node 0 1
  let red = store.unhalf (color 1 & 0xFFFF)
  let blue = store.unhalf (color 1 >> 32 & 0xFFFF)
  assert store.nodes[i].moving && red > 0.4 && red < 0.6 && blue > 0.4 && blue < 0.6
  for _ in 0..30 {
    tick = tick + 1
    store.advance 0 tick
  }
  assert !store.nodes[i].moving && color 1 == B
  assert !store.point 0 1 0
  assert store.point 0 0 0
  for _ in 0..40 {
    tick = tick + 1
    store.advance 0 tick
  }
  assert !store.nodes[i].moving && color 1 == A
  print "scenestates: a hovered box went to its hover color by its curve, half way at half, and back\n"
}

-- A group that says STATES over a box that takes input and a second
-- box: the second shows its pressed look when the first is pressed,
-- pressed shows before hovered, and a box outside the group shows
-- nothing of it.
fn owns = {
  use std.scene std.scene.store
  put scene.Node { id = 10, kind = scene.Group, flags = scene.NODE_STATES }
  var press = box 11 10 0
  press.flags = scene.NODE_INPUT
  put press
  put (box 12 10 20)
  put (box 13 0 40)
  look 11 scene.STATE_HOVER B
  look 11 scene.STATE_PRESS C
  look 12 scene.STATE_PRESS D
  look 13 scene.STATE_PRESS D
  store.advance 0 300
  assert store.point 0 11 0
  assert color 11 == B && color 12 == A && color 13 == A
  assert store.point 0 11 11
  assert color 11 == C && color 12 == D && color 13 == A
  assert store.point 0 11 0
  assert color 11 == B && color 12 == A
  assert store.point 0 0 0
  assert color 11 == A && color 12 == A
  print "scenestates: pressed shows before hovered, and what is under a group that says STATES shows its states with the node that takes input\n"
}

-- A node put under the group while it is pressed is pressed too, and
-- shows the look a state's record then gives it; a record with no
-- fields takes the look back; and a node deleted and made anew has no
-- look left.
fn comes = {
  use std.scene.store std.scene
  assert store.point 0 0 11
  put (box 14 10 60)
  look 14 scene.STATE_PRESS D
  assert color 14 == D
  assert store.state 0 scene.State { id = 14, state = scene.STATE_PRESS } == scene.NoReason
  assert color 14 == A
  look 14 scene.STATE_PRESS D
  assert store.delete 0 14
  put (box 14 10 60)
  assert color 14 == A
  assert store.point 0 0 0 && color 11 == A
  print "scenestates: a node put under the group while it is pressed looks pressed, a state with no fields takes the look back, and a node made anew has none\n"
}

-- A node is in a state by where it is in the tree now. A group that
-- says STATES put under a pressed one shows its own states, not the
-- outer one's, while the outer one is hovered when the pointer is on a
-- node in the inner. When the node the pointer is on is deleted, the
-- pointer is on its parent until a host says where it is: what showed
-- the group's states and still stands keeps them, and a node made
-- there has them too. A node moved out from under the group leaves its states,
-- and one moved in is in them. A group that no longer says STATES no
-- longer has what is beside the node that takes input show its states.
fn changes = {
  use std.scene std.scene.store
  put scene.Node { id = 30, kind = scene.Group, flags = scene.NODE_STATES }
  var outer = box 31 30 0
  outer.flags = scene.NODE_INPUT
  put outer
  assert !store.point 0 31 31
  put scene.Node { id = 32, parent = 30, kind = scene.Group, flags = scene.NODE_STATES }
  var inner = box 33 32 0
  inner.flags = scene.NODE_INPUT
  put inner
  look 33 scene.STATE_PRESS C
  look 33 scene.STATE_HOVER B
  assert color 33 == A
  assert !store.point 0 0 0
  assert color 33 == A
  assert store.point 0 33 0 && color 33 == B
  assert store.point 0 0 0
  put (box 34 30 20)
  look 34 scene.STATE_HOVER B
  assert store.point 0 33 0 && color 33 == B && color 34 == B
  assert store.point 0 31 0 && color 33 == A && color 34 == B
  assert store.delete 0 31
  assert color 34 == B
  put outer
  look 31 scene.STATE_HOVER B
  assert color 31 == B && color 34 == B
  assert store.point 0 0 0 && color 31 == A && color 34 == A
  assert store.point 0 31 0 && color 31 == B && color 34 == B
  var moved = box 34 0 20
  put moved
  assert color 34 == A
  put (box 34 30 20)
  assert color 34 == B
  put scene.Node { id = 30, kind = scene.Group }
  assert color 31 == B && color 34 == A
  put scene.Node { id = 30, kind = scene.Group, flags = scene.NODE_STATES }
  assert color 34 == B
  assert store.point 0 0 0
  print "scenestates: a group that says STATES under a pressed one is not pressed, a look goes with the node it was for, and a node is in a state by where it is in the tree now\n"
}

-- A motion starts from the look on screen. A row with a curve and a
-- hover look, hovered through a button beside it under their group,
-- stays hovered when the button is deleted: the pointer is then the
-- group's. When the group stops saying STATES the row has its own
-- color at once, with no put of its own, and a put that then gives it
-- another color goes there from its own, with nothing of the hover
-- color it rested at before. A put of the row that moves it out of the
-- hovered group, or into it, takes it to the look it has there by the
-- put's curve.
fn flows = {
  use std.scene.store std.scene
  put scene.Node { id = 40, kind = scene.Group, flags = scene.NODE_STATES }
  var button = box 41 40 0
  button.flags = scene.NODE_INPUT
  put button
  var line = box 42 40 20
  line.curve = scene.Linear
  line.duration = 320
  put line
  look 42 scene.STATE_HOVER B
  flowtick = 1000
  store.advance 0 flowtick
  assert store.point 0 41 0
  rest ()
  let i = store.node 0 42
  assert !store.nodes[i].moving && color 42 == B
  assert store.delete 0 41
  assert color 42 == B && !store.point 0 40 0
  put scene.Node { id = 40, kind = scene.Group }
  assert color 42 == A && !store.nodes[i].moving
  line.color = C
  put line
  flowtick = flowtick + 1
  store.advance 0 flowtick
  flowtick = flowtick + 1
  store.advance 0 flowtick
  let blue = store.unhalf (color 42 >> 32 & 0xFFFF)
  let red = store.unhalf (color 42 & 0xFFFF)
  assert store.nodes[i].moving && blue == 0 && red > 0.8
  rest ()
  assert color 42 == C
  put scene.Node { id = 40, kind = scene.Group, flags = scene.NODE_STATES }
  assert color 42 == B
  put button
  assert !store.point 0 41 0 && color 42 == B
  line.parent = 0
  line.color = A
  put line
  flowtick = flowtick + 1
  store.advance 0 flowtick
  assert store.nodes[i].moving && store.unhalf (color 42 >> 32 & 0xFFFF) > 0.8 && store.unhalf (color 42 & 0xFFFF) > 0 && color 42 >> 16 & 0xFFFF == 0
  rest ()
  assert color 42 == A
  line.parent = 40
  put line
  flowtick = flowtick + 1
  store.advance 0 flowtick
  assert store.nodes[i].moving && store.unhalf (color 42 & 0xFFFF) > 0.8 && store.unhalf (color 42 >> 32 & 0xFFFF) > 0 && color 42 >> 16 & 0xFFFF == 0
  rest ()
  assert color 42 == B
  let _ = store.point 0 0 0
  print "scenestates: a row hovered through a button keeps its hover when the button goes, a motion starts from the color on screen, and a put that moves a node into or out of a hovered group takes it to its look there by its curve\n"
}

-- flows' tick, and scene 0 advanced sixty ticks on, past the rest of a
-- motion of 320 ms.
global flowtick u64 = 0

fn rest = {
  for _ in 0..60 {
    flowtick = flowtick + 1
    std.scene.store.advance 0 flowtick
  }
}

-- An image's box with a source for a state shows that source while it
-- is in the state, and its own when the image it was then given does
-- not hold it.
fn images = {
  use std.scene.store std.scene
  var pixels = buffer 64 byte
  for i in 0..64 { push pixels (byte i) }
  let big = store.Resource { kind = u32 scene.ImageResource, w = 4, h = 4, format = scene.FORMAT_RGBA8, size = 64, hash = sha256 pixels[0..64] }
  assert (store.admit 0 big pixels[0..64] true).i >= 0
  let small = store.Resource { kind = u32 scene.ImageResource, w = 2, h = 2, format = scene.FORMAT_RGBA8, size = 16, hash = sha256 pixels[0..16] }
  assert (store.admit 0 small pixels[0..16] true).i >= 0
  var n = scene.Node { id = 50, kind = scene.Box, w = 2, h = 2, paint = scene.ImagePaint, resource = big.hash, flags = scene.NODE_INPUT }
  n.source[2] = 2
  n.source[3] = 2
  put n
  var s = scene.State { id = 50, state = scene.STATE_HOVER, fields = scene.STATE_SOURCE }
  for j in 0..4 { s.source[j] = 2 }
  assert store.state 0 s == scene.NoReason
  let i = store.node 0 50
  assert (store.shown i).source[0] == 0
  assert store.point 0 50 0 && (store.shown i).source[0] == 2
  s.source[0] = 3
  assert store.state 0 s == scene.BadSource
  n.resource = small.hash
  put n
  assert (store.shown i).source[0] == 0
  assert store.point 0 0 0
  var tinted = box 51 0 100
  tinted.flags = scene.NODE_INPUT
  put tinted
  look 51 scene.STATE_HOVER B
  assert store.point 0 51 0 && color 51 == B
  tinted.color = 0
  tinted.paint = scene.ImagePaint
  tinted.resource = big.hash
  tinted.source[2] = 2
  tinted.source[3] = 2
  put tinted
  assert color 51 == 0
  let _ = store.point 0 0 0
  print "scenestates: an image's box shows its state's source while the image holds it, and no color a state gave it as a box of one\n"
}

-- QUIET is a node's and what is under it, as INPUT is: a hit on a box
-- under a group that takes input quietly is quiet, and one on a box
-- that takes input itself is not.
fn quiets = {
  use std.scene.host std.scene
  host.mode = host.Mode { w = 400, h = 400, period = 10000000 }
  host.clients[0] = host.Client { used = true, gen = 1 }
  scene.store.stamps[0] = scene.store.Stamp { gen = 1 }
  put scene.Node { id = 70, kind = scene.Group, x = 300, y = 300, w = 50, h = 50, flags = scene.NODE_INPUT | scene.NODE_QUIET }
  put scene.Node { id = 71, parent = 70, kind = scene.Box, w = 50, h = 50, color = A }
  put scene.Node { id = 72, kind = scene.Box, x = 360, y = 300, w = 30, h = 30, color = A, flags = scene.NODE_INPUT }
  host.compose 1 5000 0 0 true 1 1 1 false
  let under = host.pickframe host.snapshots[1] 310 310 (-1)
  let loud = host.pickframe host.snapshots[1] 370 310 (-1)
  assert under.node == 71 && under.quiet && loud.node == 72 && !loud.quiet
  print "scenestates: a box under a group that takes input quietly is quiet, and one that takes input itself is not\n"
}

-- What the states cost where they cost most: 3,800 boxes with a hover
-- look, 31 groups deep under one group that says STATES. The pointer
-- onto one turns them all; onto the next turns none, since the group
-- is hovered either way; and a frame reads each one's look.
fn many = {
  use std.scene.store std.scene
  put scene.Node { id = 100, kind = scene.Group, flags = scene.NODE_STATES }
  for d in 0..30 {
    put scene.Node { id = u32 (101 + d), parent = u32 (100 + d), kind = scene.Group }
  }
  for j in 0..3800 {
    var n = box (u32 (200 + j)) 130 0
    n.flags = scene.NODE_INPUT
    put n
    look (u32 (200 + j)) scene.STATE_HOVER B
  }
  let t0 = cpuTicks ()
  assert store.point 0 200 0
  let t1 = cpuTicks ()
  assert !store.point 0 201 0
  let t2 = cpuTicks ()
  var hovered = 0
  for j in 0..3800 {
    if (store.shown (store.node 0 (u32 (200 + j)))).color == B then hovered = hovered + 1
  }
  let t3 = cpuTicks ()
  assert hovered == 3800
  assert store.point 0 0 0
  print "scenestates: 3800 nodes with a look, 31 groups deep: the pointer onto one in " ((t1 - t0) * 1000000 / cpuHz ()) " us, onto the next in " ((t2 - t1) * 1000000 / cpuHz ()) " us, and a frame's reading of their looks in " ((t3 - t2) * 1000000 / cpuHz ()) " us\n"
}

-- What is no state's record, or no node's flags: each refused for its
-- reason.
fn refuses = {
  use std.scene std.scene.store
  assert store.state 0 scene.State { id = 99, state = scene.STATE_HOVER, fields = scene.STATE_COLOR, color = B } == scene.BadId
  assert store.state 0 scene.State { id = 11, state = 4, fields = scene.STATE_COLOR, color = B } == scene.BadKind
  assert store.state 0 scene.State { id = 11, state = 0, fields = scene.STATE_COLOR, color = B } == scene.BadKind
  assert store.state 0 scene.State { id = 11, state = scene.STATE_HOVER, fields = 4 } == scene.BadKind
  assert store.state 0 scene.State { id = 11, state = scene.STATE_HOVER, fields = scene.STATE_COLOR, reserved = 1 } == scene.BadKind
  assert store.state 0 scene.State { id = 11, state = scene.STATE_HOVER, fields = scene.STATE_COLOR, color = 0x3C007C0000000000 } == scene.BadColor
  assert store.state 0 scene.State { id = 11, state = scene.STATE_HOVER, color = B } == scene.BadKind
  var loose = scene.State { id = 11, state = scene.STATE_HOVER, fields = scene.STATE_COLOR, color = B }
  loose.source[2] = 1
  assert store.state 0 loose == scene.BadKind
  assert store.state 0 scene.State { id = 11, state = scene.STATE_HOVER, fields = scene.STATE_SOURCE } == scene.BadSource
  assert store.state 0 scene.State { id = 10, state = scene.STATE_HOVER, fields = scene.STATE_COLOR, color = B } == scene.BadKind
  var quiet = box 20 0 80
  quiet.flags = scene.NODE_QUIET
  assert store.put 0 quiet "" 0 scene.NoReason == scene.BadKind
  var scope = box 21 0 80
  scope.flags = scene.NODE_STATES
  assert store.put 0 scope "" 0 scene.NoReason == scene.BadKind
  print "scenestates: twelve records that are not states' were refused, each for its reason\n"
}

-- A group that says STATES over a box and a field: while the field has
-- the keys, as a host says (keyed), the box shows its look for focus,
-- and the field its own; pressed shows before focused and focused
-- before hovered; a box outside the group shows nothing of it; the
-- same field said again changes nothing; and when the field goes, what
-- showed its focus shows it no more, with nothing said.
fn focuses = {
  use std.scene.store std.scene
  put scene.Node { id = 4000, kind = scene.Group, flags = scene.NODE_STATES }
  var fill = box 4001 4000 0
  fill.flags = scene.NODE_INPUT
  put fill
  let field = scene.Node { id = 4002, parent = 4000, kind = scene.Field, w = 100, h = 24, color = A, em = 14, weight = 16384, line = 16 }
  put field
  put (box 4003 0 40)
  look 4001 scene.STATE_HOVER B
  look 4001 scene.STATE_FOCUS C
  look 4001 scene.STATE_PRESS D
  look 4002 scene.STATE_FOCUS B
  look 4003 scene.STATE_FOCUS C
  store.advance 0 400
  assert color 4001 == A && color 4002 == A
  assert store.keyed 0 4002
  assert color 4001 == C && color 4002 == B && color 4003 == A
  assert !store.keyed 0 4002
  assert !store.point 0 4001 0 && color 4001 == C
  assert store.point 0 4001 4001 && color 4001 == D
  assert store.point 0 0 0 && color 4001 == C
  assert store.keyed 0 0 && color 4001 == A && color 4002 == A
  assert store.point 0 4001 0 && color 4001 == B
  assert store.keyed 0 4002 && color 4001 == C
  assert store.delete 0 4002
  assert color 4001 == B
  assert !store.keyed 0 0
  assert store.point 0 0 0 && color 4001 == A
  print "scenestates: a field that has the keys is focused with the group it is in, pressed shows before focused and focused before hovered, and a field that goes is focused no more\n"
}

-- A scene emptied, as a host empties a client's that is gone: the next
-- to put a node of that id finds no look of the last one's.
fn clears = {
  use std.scene.store std.scene
  var n = box 60 0 0
  n.flags = scene.NODE_INPUT
  put n
  look 60 scene.STATE_PRESS C
  assert store.point 0 60 60 && color 60 == C
  store.clearnodes 0
  put n
  assert store.state 0 scene.State { id = 60, state = scene.STATE_HOVER } == scene.NoReason
  assert !store.point 0 60 60 && color 60 == A
  print "scenestates: a scene emptied keeps no look for the next\n"
}
