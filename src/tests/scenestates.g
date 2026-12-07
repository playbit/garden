-- tests.scenestates: a node's looks in its states (cell/scene.h, "States";
-- docs/ui_plan.md 3.9) in std.scene.store, with no host and no GPU:
-- records and states' records put into scene 0, the states set as a
-- host sets them, and the scene advanced a tick at a time.
--   ./run.sh incognito=1 _build/tests/scenestates.g.bin
-- run: scenestates: a hovered box went to its hover color by its curve, half way at half, and back
-- run: scenestates: pressed shows before hovered, and what is under a group that says STATES shows its states with the node that takes input
-- run: scenestates: a node put under the group while it is pressed looks pressed, a state with no fields takes the look back, and a node made anew has none
-- run: scenestates: a group that says STATES under a pressed one is not pressed, a look goes with the node it was for, and a node is in a state by where it is in the tree now
-- run: scenestates: an image's box shows its state's source while the image holds it
-- run: scenestates: eleven records that are not states' were refused, each for its reason
-- run: scenestates: a scene emptied keeps no look for the next
fn main = {
  std.scene.store.make 0
  moves ()
  owns ()
  comes ()
  changes ()
  images ()
  refuses ()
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
-- node in the inner. When the node the pointer is on is deleted, what showed
-- its states shows them no more, and a node made in its place is not
-- hovered. A node moved out from under the group leaves its states,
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
  assert color 34 == A
  put outer
  look 31 scene.STATE_HOVER B
  assert color 31 == A && color 34 == A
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
  print "scenestates: an image's box shows its state's source while the image holds it\n"
}

-- What is no state's record, or no node's flags: each refused for its
-- reason.
fn refuses = {
  use std.scene std.scene.store
  assert store.state 0 scene.State { id = 99, state = scene.STATE_HOVER, fields = scene.STATE_COLOR, color = B } == scene.BadId
  assert store.state 0 scene.State { id = 11, state = 3, fields = scene.STATE_COLOR, color = B } == scene.BadKind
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
  print "scenestates: eleven records that are not states' were refused, each for its reason\n"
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
