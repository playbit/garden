-- std.scene.store: scenes, the retained trees of nodes a host or a
-- program keeps (docs/scene.md 3.1). A cell has up to SCENES scenes,
-- each named by its index k, and one table of the resources their nodes
-- draw from. A scene holds the nodes records put, and their motions;
-- the walk places scenes into a frame's rows, which the hit test reads
-- and draw paints through std.paint onto a view the caller owns. It
-- knows nothing of cells, rings or the display: what it is told of them
-- is which scene a CELL node shows (mounts), what each scene's rows are
-- stamped with and its generation (stamps), the frame period
-- (setperiod) and the frames drawn so far (composited). A mount goes
-- with the node it names.
--
--     std.scene.store.put k record bytes at cell      a node into scene k, or why not
--     std.scene.store.delete k id                     a node and its subtree out of it
--     std.scene.store.list k id bytes start size      a canvas's display list, or why not
--     std.scene.store.admit k resource bytes room     a resource scene k sent into the table
--     std.scene.store.open f id scale ux uy           frame f begun, empty
--     std.scene.store.setperiod ns                    the display's period, motions under way kept in time
--     std.scene.store.advance k tick                  scene k's motions at the display's tick
--     std.scene.store.place f k clip region           scene k into f's rows
--     std.scene.store.pick f x y axis                 the row of f under a point
--     std.scene.store.sync g objects fonts next       the resources' textures, before a frame
--     std.scene.store.draw g fonts f screen view      f's rows onto view, its last part not drawn

-- Scene and resource limits. NODES is per scene and TEXT_MAX is per node.
const SCENES int = 7

const NODES int = 4096
const TEXT_MAX int = 256
const RESOURCES int = 192
const RESOURCE_SIZE_MAX u64 = 0x4000000
const IMAGE_SIDE_MAX u32 = 8192

-- A node of a scene: the record as it was put, its place among its
-- siblings, the resource it draws from, and its motion ("Motion",
-- below): cur, the 18 numbers of it that move as the last frame had
-- them, which are the record's when it is at rest; and for each track
-- under way, where its numbers began, how fast they then went in
-- units a second, vel, and the track. A canvas has its display list
-- among its scene's (lists): where, how many bytes and how many draws;
-- and the texture it shows, one of showing from 1, or 0 for none.
type Node = rec
  n scene.Node,
  listat int,
  listlen int,
  listn int,
  texture int,
  lifetime u64,
  firstchild u16,
  nextsibling u16,
  resource u16,
  used bool,
  moving bool,
  styled bool,
  ended bool,
  was i32,
  cur arr 18 f32,
  began arr 18 f32,
  vel arr 18 f32,
  tracks arr 5 Track,
  text arr 256 byte

-- The nodes of every scene, NODES a scene at k * NODES, there once the
-- scene is made (make).
global nodes buffer 28672 Node

-- The first of each scene's roots, 0 for none.
global roots arr 7 u16 = arr 7 u16

-- A node keeps its lifetime across same-kind PUTs. A new occupant of its ID gets a fresh one.
global lastlifetime u64 = 0

-- The time from one tick of the display to the next in nanoseconds,
-- which a motion's time is counted by: a 60th of a second until whoever
-- draws says its display's (setperiod). The tick each scene was last
-- advanced to: a scene nobody shows is not advanced while others are.
-- And the frames composited so far, which whoever draws counts.
global period u64 = 16666667

global now arr 7 float = arr 7 float
global composited int = 0

-- Whether a node of each scene moves or is to go when it rests, so that
-- a scene at rest costs a frame nothing (advance).
global lively arr 7 bool

-- The nodes the last frame left still moving, one more for each scene
-- a bar of which is still going, and one more for each effect that
-- changes with time and showed, which draw counts: effects is how many
-- of them those are, so a frame drawn once left nothing moving but its
-- effects when the two are the same.
global stillmoving int = 0

global effects int = 0

fn node k int, id u32 -> int = k * NODES + int id - 1

-- Scene k made: the nodes of every scene up to it are there, those new
-- in use by none.
fn make k int = {
  while nodes.len < (k + 1) * NODES { push nodes Node { n = scene.Node { kind = Group } } }
}

-- Scene k emptied: no roots, every node free.
fn clearnodes k int = {
  roots[k] = 0
  lively[k] = false
  barsdrop k
  pointed[2 * k] = Pointed { }
  pointed[2 * k + 1] = Pointed { }
  var kept = 0
  for e in 0..nends {
    if ends[e].slot != k then {
      ends[kept] = ends[e]
      kept = kept + 1
    }
  }
  nends = kept
  for i in 0..NODES {
    unstyle (k * NODES + i)
    nodes[k * NODES + i] = Node { n = scene.Node { kind = Group } }
  }
  lists[k].end = 0
  lists[k].live = 0
  for t in k * TEXTURES..(k + 1) * TEXTURES { showing[t] = Showing { } }
}

-- ---- The tree ----

-- The index of scene k's node id in nodes, when id names a node of it,
-- else -1.
fn nodeof k int, id u32 -> int = {
  if id == 0 || int id > NODES then return -1
  let i = node k id
  if nodes[i].used then i else -1
}

-- The first of parent's children; parent 0 is the root.
fn first k int, parent u32 -> u32 = if parent == 0 then u32 roots[k] else u32 nodes[node k parent].firstchild

fn setfirst k int, parent u32, id u32 = if parent == 0 then roots[k] = u16 id else nodes[node k parent].firstchild = u16 id

fn unlink k int, id u32 = {
  let parent = nodes[node k id].n.parent
  var prev = u32 0
  var cur = first k parent
  while cur != 0 && cur != id {
    prev = cur
    cur = u32 nodes[node k cur].nextsibling
  }
  if cur == id then {
    let next = u32 nodes[node k id].nextsibling
    if prev == 0 then setfirst k parent next else nodes[node k prev].nextsibling = u16 next
  }
  nodes[node k id].nextsibling = 0
}

-- Into its parent's list by order, then id.
fn link k int, id u32 = {
  let parent = nodes[node k id].n.parent
  let order = nodes[node k id].n.order
  var prev = u32 0
  var cur = first k parent
  while cur != 0 {
    let o = nodes[node k cur].n.order
    if o > order || o == order && cur > id then break
    prev = cur
    cur = u32 nodes[node k cur].nextsibling
  }
  nodes[node k id].nextsibling = u16 cur
  if prev == 0 then setfirst k parent id else nodes[node k prev].nextsibling = u16 id
}

-- How many nodes from id up to a child of the root, both included: 0 for
-- the root itself.
fn depthof k int, id u32 -> int = {
  var d = 0
  var a = id
  while a != 0 && d <= DEPTH_MAX {
    d = d + 1
    a = nodes[node k a].n.parent
  }
  d
}

-- The walks' stack of node ids, and of their depths.
global stack arr 4096 u16 = arr 4096 u16

global stackdepth arr 4096 u16 = arr 4096 u16

-- The longest chain from id down, id included.
fn heightof k int, id u32 -> int = {
  var sp = 1
  var h = 0
  stack[0] = u16 id
  stackdepth[0] = 1
  while sp != 0 {
    sp = sp - 1
    let n = u32 stack[sp]
    let d = int stackdepth[sp]
    if d > h then h = d
    var ch = u32 nodes[node k n].firstchild
    while ch != 0 {
      stack[sp] = u16 ch
      stackdepth[sp] = u16 (d + 1)
      sp = sp + 1
      ch = u32 nodes[node k ch].nextsibling
    }
  }
  h
}

-- The subtree under id, id included, freed; id is already unlinked.
fn freesubtree k int, id u32 = {
  var sp = 1
  stack[0] = u16 id
  while sp != 0 {
    sp = sp - 1
    let i = node k (u32 stack[sp])
    var ch = u32 nodes[i].firstchild
    while ch != 0 {
      stack[sp] = u16 ch
      sp = sp + 1
      ch = u32 nodes[node k ch].nextsibling
    }
    nodes[i].used = false
    nodes[i].firstchild = 0
    nodes[i].nextsibling = 0
    unstyle i
    unlist i
    unshow i
    for s in 0..SCENES {
      if mounts[s].scene == k && int mounts[s].node == i - k * NODES + 1 then mounts[s].node = 0
    }
  }
}

-- ---- Surfaces (docs/scene.md 3.9) ----

-- A surface the store ended, for whoever tells its scene's program: the
-- scene and the node's id.
type End = rec slot int, id u32

-- The surfaces ended and not yet told of, oldest first, each once. A
-- host takes out what it told (std.scene.host.tellends). Room for every
-- surface of every scene: when it is full, the entries whose surface was
-- deleted since go (endsurface), and what is left names surfaces that
-- are there, four a scene.
global ends arr 28 End = arr 28 End

global nends int = 0

-- How many times a surface was ended: a host that sees it move owes a
-- frame without what was ended.
global endings int = 0

-- The surfaces of every scene by id, four a scene from k * SURFACES,
-- 0 for none, so that a new surface's put walks these and not every
-- node. Only a put writes one (surfaced). An entry whose node was
-- deleted since, or put as another kind, names no surface (surfaceat)
-- until that id is a surface again.
global surfaceids arr 28 u32 = arr 28 u32

-- The node entry e of the surfaces names, -1 for none.
fn surfaceat e int -> int = {
  let id = surfaceids[e]
  if id == 0 then return -1
  let i = node (e / SURFACES) id
  if nodes[i].used && nodes[i].n.kind == Surface then i else -1
}

-- How many surfaces scene k holds, the ended ones too.
fn surfaces k int -> int = {
  var n = 0
  for j in 0..SURFACES { if surfaceat (k * SURFACES + j) >= 0 then n = n + 1 }
  n
}

-- Node id of scene k, put as a surface, is among the scene's surfaces:
-- in the entry that had its id, else in one that names none, which put
-- found there to be (BadFull).
fn surfaced k int, id u32 = {
  for j in 0..SURFACES { if surfaceids[k * SURFACES + j] == id then return }
  for j in 0..SURFACES {
    if surfaceat (k * SURFACES + j) < 0 then {
      surfaceids[k * SURFACES + j] = id
      return
    }
  }
  panic "scene: FAILED: a fifth surface in a scene\n"
}

-- Node o, a surface, is ended: nothing of it or under it is placed from
-- now on, until its program deletes it.
fn endsurface o int = {
  nodes[o].ended = true
  endings = endings + 1
  for e in 0..nends { if ends[e].slot == o / NODES && ends[e].id == nodes[o].n.id then return }
  if nends == ends.len then {
    var kept = 0
    for e in 0..nends {
      if isended ends[e].slot ends[e].id then {
        ends[kept] = ends[e]
        kept = kept + 1
      }
    }
    nends = kept
  }
  if nends == ends.len then panic "scene: FAILED: more ended surfaces than the scenes hold\n"
  ends[nends] = End { o / NODES, nodes[o].n.id }
  nends = nends + 1
}

-- Whether node id of scene k is a surface that is ended: what an entry
-- of ends still has to tell. One deleted since, or put anew, is not.
fn isended k int, id u32 -> bool = {
  if id == 0 || int id > NODES then return false
  let i = node k id
  nodes[i].used && nodes[i].n.kind == Surface && nodes[i].ended
}

-- Whether node id of scene k is a surface that is open: there, and not
-- ended.
fn isopen k int, id u32 -> bool = {
  if id == 0 || int id > NODES then return false
  let i = node k id
  nodes[i].used && nodes[i].n.kind == Surface && !nodes[i].ended
}

-- Whether row r of a frame is the row of a surface that is open still:
-- the node the frame placed, by its lifetime, and not ended. A surface
-- deleted since and put anew under its id is another, which no row of
-- that frame is.
fn openrow r ref Placed -> bool = r.tree.node.kind == Surface && isopen r.slot r.tree.node.id && nodes[node r.slot r.tree.node.id].lifetime == r.lifetime

-- Whether node id of scene k is an ended surface or under one.
fn underended k int, id u32 -> bool = {
  var a = id
  for _ in 0..DEPTH_MAX + 1 {
    if a == 0 then return false
    if isended k a then return true
    a = nodes[node k a].n.parent
  }
  false
}

-- Surface id, new to scene k, ends every surface of every scene that is
-- not above it in its tree: one chain of surfaces is open at a time, a
-- menu and the menus it opened.
fn endothers k int, id u32 = {
  for e in 0..surfaceids.len {
    let o = surfaceat e
    if o < 0 || nodes[o].ended then continue
    if e / SURFACES == k && inside k nodes[o].n.id id then continue
    endsurface o
  }
}

-- Every surface that is open ended.
fn endall = {
  for e in 0..surfaceids.len {
    let o = surfaceat e
    if o >= 0 && !nodes[o].ended then endsurface o
  }
}

-- The resource scene k may name by that hash, one it sent and has not
-- let go (letgo), or -1.
fn resourceof k int, hash arr 32 byte -> int = {
  for i in 0..resourcecount {
    if resources[i].sent[k] && !resources[i].left[k] && samename resources[i].r.hash hash then return i
  }
  -1
}

-- A put into scene k, with the record's payload at textat in v: NoReason or
-- the reason it is refused for, the tree untouched. cell is a host's
-- verdict on a CELL node, which only a host can judge, returned where
-- the checks reach it; NoReason without a host. A CELL node has no
-- child of its own, so one is never put over a node that has some.
-- v is its sender's to change, so what is kept of it is a copy, and a
-- refusal leaves the node as it was.
-- The wheel or scrollbar may have moved the group since its last put.
-- An active scroll motion still compares against its target.
fn put k int, r scene.Node, v slice byte, textat int, cell RefusalReason -> RefusalReason = {
  if r.id == 0 || int r.id > NODES then return BadId
  if !numbers r then return BadNumber
  if !plain r then return BadKind
  if r.paint == EffectPaint && !fx.valid r.effect r.source then return BadSource
  if r.paint == BackdropPaint && !(r.source[0] >= 0 && r.source[0] <= BACKDROP_BLUR_MAX) then return BadSource
  if r.kind == Cell && cell != NoReason then return cell
  if r.kind == Cell && nodes[node k r.id].used && nodes[node k r.id].firstchild != 0 then return BadParent
  var resource = 0
  if r.kind == Box && r.paint == ImagePaint then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 ImageResource then return BadResource
    if !sourcefits ri r.source then return BadSource
    resource = ri + 1
  }
  if r.kind == Outline then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 OutlineResource then return BadResource
    if r.rowfirst >= resources[ri].shapes then return BadSource
    resource = ri + 1
  }
  if !finitecolor r.color || !finitecolor r.bordercolor then return BadColor
  if r.flags & (0xFFFFFFFF ^ (NODE_INPUT | NODE_SCROLL | NODE_DIM | NODE_EXIT | NODE_QUIET | NODE_STATES | NODE_OPACITY | NODE_SELECTABLE | NODE_PIXEL_SHADOW | NODE_TOUCH)) != 0 then return BadKind
  if r.flags & NODE_DIM != 0 && r.kind != Cell then return BadKind
  if r.flags & (NODE_QUIET | NODE_TOUCH) != 0 && r.flags & NODE_INPUT == 0 || r.flags & (NODE_STATES | NODE_OPACITY) != 0 && r.kind != Group || r.flags & NODE_SELECTABLE != 0 && r.kind != Group && r.kind != GlyphRun && r.kind != Box then return BadKind
  if r.kind == Box && r.flags & NODE_SELECTABLE != 0 && (r.flags != NODE_SELECTABLE || r.paint != ColorPaint) then return BadKind
  if int r.textsize > TEXT_MAX || r.kind != GlyphRun && r.textsize != 0 then return BadText
  var payload = arr TEXT_MAX byte
  if r.textsize != 0 then {
    if textat < 0 || textat > v.len - int r.textsize then return BadText
    for t in 0..int r.textsize { payload[t] = v[textat + t] }
  }
  if r.kind == GlyphRun then {
    text.fontinit ()
    var face = text.Inter
    if let known = scene.list.stockface r.resource then {
      face = known
      if face == text.ColorEmoji && (r.weight != 0 || r.paint == EffectPaint) then return BadSource
    } else {
      let ri = resourceof k r.resource
      if ri < 0 || resources[ri].r.kind != u32 ColorFontResource then return BadResource
      if r.weight != 0 || r.paint == EffectPaint then return BadSource
      resource = ri + 1
    }
    if r.em < 1 || r.em > 256 || r.weight > u32 (2 * text.variation.ONE) then return BadSource
    if r.saidsize > r.textsize || r.textsize == 0 then return BadText
    let indexed = r.flags & NODE_SELECTABLE != 0
    let count = glyphcount r
    if count * (if indexed then PLACEMENT + 1 else PLACEMENT) != int (r.textsize - r.saidsize) || !indexed && count == 0 then return BadText
    if indexed then {
      let said = payload[int (r.textsize - r.saidsize)..int r.textsize]
      var b = 0
      while b < said.len {
        let cp, size = text.codepoint said b
        if cp == 0xFFFFFFFF then return BadText
        b = b + size
      }
      var previous = 0
      for j in 0..count {
        let offset = int payload[count * PLACEMENT + j]
        if offset < previous || offset > said.len || offset < said.len && said[offset] & 192 == 128 then return BadText
        previous = offset
      }
    }
    for j in 0..count {
      let p = j * PLACEMENT
      let glyph = try decode Placement payload[p..p + PLACEMENT]
      if resource != 0 then {
        if glyph.id > 65535 || metadata[resource - 1][int glyph.id / 8] & byte 1 << byte (glyph.id % 8) == 0 then return BadSource
      } else if !scene.list.validglyph face glyph.id then return BadSource
    }
  }
  if r.flags & NODE_SCROLL != 0 && (r.kind != Group || r.w == 0 || r.h == 0) then return BadKind
  if r.kind == Surface && (r.flags != 0 || r.w == 0 || r.h == 0) then return BadKind
  if r.parent == r.id || r.parent != 0 && nodeof k r.parent < 0 then return BadParent
  if r.parent != 0 && nodes[node k r.parent].n.kind == Cell then return BadParent
  var steps = 0
  var a = r.parent
  while a != 0 {
    steps = steps + 1
    if a == r.id || steps > DEPTH_MAX then return BadParent
    a = nodes[node k a].n.parent
  }
  let i = node k r.id
  let below = if nodes[i].used then heightof k r.id else 1
  if depthof k r.parent + below > DEPTH_MAX then return BadParent
  let same = nodes[i].used && nodes[i].n.kind == r.kind
  let elsewhere = same && nodes[i].n.parent != r.parent
  if r.kind == Surface && !same && surfaces k >= SURFACES then return BadFull
  if nodes[i].used then unlink k r.id
  var was = arr 18 f32
  if same then was = look i nodes[i].n else {
    if nodes[i].used then repoint k r.id false
    unstyle i
    unlist i
    unshow i
    nodes[i].cur = pose r
    nodes[i].tracks = arr 5 Track
    nodes[i].moving = false
    nodes[i].ended = false
    lastlifetime = lastlifetime + 1
    nodes[i].lifetime = lastlifetime
  }
  let scrolled = nodes[i].used && nodes[i].n.flags & NODE_SCROLL != 0
  if scrolled && same then {
    for axis in 0..2 {
      if stretch[axis].lifetime != nodes[i].lifetime then continue
      let distance = if axis == 0 then r.scrolly else r.scrollx
      let limit = if axis == 0 then r.h - r.contenth else r.w - r.contentw
      if r.flags & NODE_SCROLL == 0 || limit >= 0 || distance != (if stretch[axis].band.shift < 0 then limit else 0) then stretch[axis] = Stretch { }
    }
  }
  nodes[i].n = r
  nodes[i].resource = u16 resource
  if r.textsize != 0 then nodes[i].text = payload
  nodes[i].used = true
  link k r.id
  if r.kind == Surface && !same then {
    surfaced k r.id
    if underended k r.parent then endsurface i else endothers k r.id
  }
  if scrolled && r.flags & NODE_SCROLL == 0 then { let _ = barof i }
  if same then {
    let to = look i r
    if scrolled && nodes[i].tracks[SCROLL].curve == NoCurve then {
      was[SX] = nodes[i].cur[SX]
      was[SY] = nodes[i].cur[SY]
    }
    if elsewhere then {
      was[0] = to[0]
      was[1] = to[1]
      nodes[i].cur[0] = to[0]
      nodes[i].cur[1] = to[1]
      nodes[i].tracks[0] = Track { }
    }
    move i was to r.curve r.duration r.bounce
  }
  if nodes[i].moving || r.flags & NODE_EXIT != 0 then lively[k] = true
  NoReason
}

-- A position, and a size: finite, within std.scene.UNIT_MAX, and a size
-- not below zero. A NaN is neither, comparing false.
fn position v f32 -> bool = v >= -UNIT_MAX && v <= UNIT_MAX

fn extent v f32 -> bool = v >= 0 && v <= UNIT_MAX

-- Whether every number of a node's is one it may carry.
fn numbers r scene.Node -> bool = {
  if !position r.x || !position r.y || !extent r.w || !extent r.h || !position r.scrollx || !position r.scrolly then return false
  if !extent r.contentw || !extent r.contenth || !extent r.border || !extent r.em || !extent r.blur then return false
  if !(r.bounce >= -BOUNCE_MAX && r.bounce <= BOUNCE_MAX) then return false
  for i in 0..4 { if !extent r.radii[i] || !position r.source[i] then return false }
  true
}

-- Whether every field the node's kind does not name is zero (scene.Node), a
-- duration without a curve, a bounce without a
-- spring, a resource's name on a node that draws none, and an effect,
-- a seed or a source on a node whose paint is none that reads them
-- among them: what a later kind or flag gives a meaning to was never
-- set by a client that did not know it. An effect is a box's paint or
-- a glyph run's, and a backdrop a box's, whose source names its blur
-- and nothing more.
fn plain r scene.Node -> bool = {
  let box = r.kind == Box
  let image = box && r.paint == ImagePaint
  let shaded = (box || r.kind == GlyphRun) && r.paint == EffectPaint
  let glass = box && r.paint == BackdropPaint
  let pixels = r.flags & NODE_PIXEL_SHADOW != 0
  if pixels then {
    if r.flags & (0xFFFFFFFF ^ (NODE_PIXEL_SHADOW | NODE_EXIT)) != 0 then return false
    if !box || r.paint != ColorPaint || r.border != 0 || r.bordercolor != 0 || r.source[2] < 0 then return false
    for i in 0..3 { if r.source[i] != f32 (int r.source[i]) then return false }
  }
  if r.blend != Normal && (r.kind != Group || u32 r.blend > u32 Luminosity) then return false
  if r.kind != GlyphRun && r.kind != Outline && r.rowfirst != 0 then return false
  if !shaded && (r.effect != 0 || r.seed != 0) then return false
  if r.blur != 0 && (!box || image || shaded || glass || r.border != 0 || r.bordercolor != 0) then return false
  if r.kind != GlyphRun && r.saidsize != 0 then return false
  for i in 0..4 {
    if !image && !shaded && !(glass && i == 0) && !(pixels && i < 3) && r.source[i] != 0 then return false
    if !box && r.kind != Cell && r.kind != Group && r.radii[i] != 0 then return false
    if r.kind == Group && (r.w == 0 || r.h == 0) && r.radii[i] != 0 then return false
  }
  if !box && (r.bordercolor != 0 || r.border != 0 || r.paint != ColorPaint && !shaded) then return false
  if (r.kind == Cell || r.kind == Surface || r.kind == Canvas || image) && r.color != 0 then return false
  if r.kind == Group && r.color & (if r.flags & NODE_OPACITY != 0 then u64 0x0000FFFFFFFFFFFF else 0xFFFFFFFFFFFFFFFF) != 0 then return false
  if r.kind != Group && (r.scrollx != 0 || r.scrolly != 0) then return false
  if r.flags & NODE_SCROLL == 0 && (r.contentw != 0 || r.contenth != 0) then return false
  if r.kind != GlyphRun && (r.em != 0 || r.weight != 0) then return false
  if r.curve == NoCurve && r.duration != 0 || r.curve != Spring && r.bounce != 0 then return false
  if r.kind == Group || r.kind == Cell || r.kind == Surface || r.kind == Canvas || box && !image then {
    for i in 0..32 { if r.resource[i] != 0 then return false }
  }
  r.kind == Cell || r.cell == 0
}

-- ---- Display lists (docs/scene.md 3.6) ----

-- The bytes of a scene's lists in all.
const LISTS int = 1048576

-- The lists of a scene's canvases, one after another in bytes up to
-- end, each where its node says, and how many of those bytes are a
-- canvas's still, live: a list that was replaced, or whose canvas
-- went, stays where it was until the room is wanted (pack). The room
-- is what the lists may be and one list's more (LISTS + LIST_MAX): a
-- pack leaves a list's room or more, so the list after it fits, and
-- more than a list's longest is put for every two packs. The megabyte
-- is copied at most once for 128 KiB of lists put, whatever their
-- sizes, and no client makes each of its records cost that copy. The
-- room is static data, a cell's RAM from its start for every scene
-- whether it has a canvas or not, so it is no more than this.
type Lists = rec bytes arr 1310720 byte, end int, live int

global lists arr 7 Lists

-- A list as it came, read once from bytes that are their sender's to
-- change and checked here before any of it is kept; and where a
-- scene's lists are put in order while they are packed.
global incoming arr 262144 byte

global packing arr 1048576 byte

-- Node i has no list any more.
fn unlist i int = {
  lists[i / NODES].live = lists[i / NODES].live - nodes[i].listlen
  nodes[i].listat = 0
  nodes[i].listlen = 0
  nodes[i].listn = 0
}

-- Scene k's lists moved to the start of its bytes, in the order of
-- their nodes: what was between them is room again.
fn pack k int = {
  var end = 0
  for i in k * NODES..(k + 1) * NODES {
    if nodes[i].listlen != 0 then {
      for t in 0..nodes[i].listlen { packing[end + t] = lists[k].bytes[nodes[i].listat + t] }
      nodes[i].listat = end
      end = end + nodes[i].listlen
    }
  }
  for t in 0..end { lists[k].bytes[t] = packing[t] }
  lists[k].end = end
}

-- Whether incoming[0..size] is a display list, and how many draws it
-- has: NoReason, or why it is none. A draw is a BOX or a GLYPH_RUN of
-- the bundled face, each of a COLOR paint, a node's record by every
-- check a put makes of one, with no id, parent, order, flag or motion;
-- a run is placements alone and says nothing, a draw being in no
-- record of the tree.
fn listcheck size int -> RefusalReason, int = {
  var off = 0
  var count = 0
  while off < size {
    if size - off < NODE_BYTES then return BadText, 0
    if let r = decode scene.Node incoming[off..off + NODE_BYTES] then {
      if r.kind != Box && r.kind != GlyphRun || r.paint != ColorPaint then return BadKind, 0
      if r.id != 0 || r.parent != 0 || r.order != 0 || r.flags != 0 || r.curve != NoCurve then return BadKind, 0
      if !numbers r then return BadNumber, 0
      if !plain r then return BadKind, 0
      if !finitecolor r.color || !finitecolor r.bordercolor then return BadColor, 0
      if int r.textsize > TEXT_MAX || r.kind != GlyphRun && r.textsize != 0 then return BadText, 0
      let run = off + NODE_BYTES
      let whole = (NODE_BYTES + int r.textsize + 15) / 16 * 16
      if whole > size - off then return BadText, 0
      if r.kind == GlyphRun then {
        text.fontinit ()
        var face = text.Inter
        if let known = scene.list.stockface r.resource then face = known else return BadResource, 0
        if face == text.ColorEmoji && r.weight != 0 then return BadSource, 0
        if r.em < 1 || r.em > 256 || r.weight > u32 (2 * text.variation.ONE) then return BadSource, 0
        if r.saidsize != 0 || r.textsize == 0 || int r.textsize % PLACEMENT != 0 then return BadText, 0
        for j in 0..int r.textsize / PLACEMENT {
          if !scene.list.validglyph face (load u32 incoming (run + j * PLACEMENT)) then return BadSource, 0
        }
      }
      off = off + whole
      count = count + 1
    } else return BadKind, 0
  }
  NoReason, count
}

-- Canvas id of scene k given the display list v[start..start + size] in
-- place of the one it had: NoReason, or the reason it is refused for,
-- the canvas keeping the list it had. v is its sender's to change, so
-- the list is copied once, checked as the copy and kept as it.
fn list k int, id u32, v slice byte, start int, size int -> RefusalReason = {
  let i = nodeof k id
  if i < 0 then return BadId
  if nodes[i].n.kind != Canvas then return BadKind
  if size < 0 || size > LIST_MAX || start < 0 || start > v.len - size then return BadText
  for t in 0..size { incoming[t] = v[start + t] }
  let reason, count = listcheck size
  if reason != NoReason then return reason
  if lists[k].live - nodes[i].listlen + size > LISTS then return BadFull
  unlist i
  if lists[k].end + size > lists[k].bytes.len then pack k
  let to = lists[k].end
  for t in 0..size { lists[k].bytes[to + t] = incoming[t] }
  lists[k].end = to + size
  lists[k].live = lists[k].live + size
  nodes[i].listat = to
  nodes[i].listlen = size
  nodes[i].listn = count
  NoReason
}

-- ---- Shown textures (std.scene.NodeTexture) ----

-- A canvas's texture, one of TEXTURES of its scene, which the canvas's
-- node names by its place: the name the compositor gave the client's
-- GPU stream when it vouched for it, the handle the client shares the
-- texture under, its size in pixels, and a count that is another for
-- every record, by which the texture made of it is known (sync).
type Showing = rec
  used bool,
  name u32,
  id u32,
  gen u32,
  w u32,
  h u32,
  serial int

global showing arr 28 Showing = arr 28 Showing
global showings int = 0

-- Node i shows no texture any more.
fn unshow i int = {
  if nodes[i].texture != 0 then showing[nodes[i].texture - 1] = Showing { }
  nodes[i].texture = 0
}

-- Canvas t.id of scene k given the texture t names, which its client
-- draws on the GPU stream the compositor calls name, 0 for a client
-- with none: NoReason, or the reason it is refused for, the canvas
-- keeping what it had. The texture is made when a frame is next drawn
-- (sync).
fn texture k int, t CanvasTexture, name u32 -> RefusalReason = {
  let i = nodeof k t.id
  if i < 0 then return BadId
  if nodes[i].n.kind != Canvas then return BadKind
  if name == 0 then return BadResource
  if t.w == 0 || t.h == 0 || t.w > TEXTURE_SIDE_MAX || t.h > TEXTURE_SIDE_MAX then return BadNumber
  var slot = nodes[i].texture - 1
  var bytes = int t.w * int t.h * 8
  for s in k * TEXTURES..(k + 1) * TEXTURES {
    if !showing[s].used && slot < 0 then slot = s
    if showing[s].used && s != slot then bytes = bytes + int showing[s].w * int showing[s].h * 8
  }
  if slot < 0 || bytes > TEXTURE_SIZE_MAX then return BadFull
  showings = showings + 1
  showing[slot] = Showing { true, name, t.texture, t.gen, t.w, t.h, showings }
  nodes[i].texture = slot + 1
  NoReason
}

fn delete k int, id u32 -> bool = {
  if nodeof k id < 0 then return false
  repoint k id true
  unlink k id
  freesubtree k id
  for b in 0..BARS { if bars[b].used && bars[b].i / NODES == k then { let _ = barof bars[b].i } }
  true
}

-- Whether s is a rectangle of image resource ri: its origin in it, a
-- size, and no part past it.
fn sourcefits ri int, s arr 4 f32 -> bool = s[0] >= 0 && s[1] >= 0 && s[2] > 0 && s[3] > 0 && s[0] + s[2] <= f32 resources[ri].r.w && s[1] + s[3] <= f32 resources[ri].r.h

-- ---- Resources ----

-- An image, outline or color font, named by the
-- SHA-256 of its bytes.
type Resource = rec
  kind u32,
  w u32,
  h u32,
  format u32,
  size u64,
  hash arr 32 byte

-- A resource, one however many scenes sent it, held while one of them
-- has it; sent says which, and left which of those let it go and have
-- it for the nodes that name it yet (letgo). serial tells it from
-- every other resource
-- its place in the table held or will hold, which is how the textures
-- know whose they are (sync).
type Res = rec
  used bool,
  shapes u32,
  r Resource,
  sent arr 7 bool,
  left arr 7 bool,
  face text.color.Face,
  serial int

global resources arr 192 Res = arr 192 Res
global resourcecount int = 0
global resourceserial int = 0

-- Per entry, either a bit for each 16-bit base glyph ID or one start
-- word per drawing. The final offset is only needed during validation.
global metadata arr RESOURCES arr 8192 byte

-- How many resources the table has entered in all.
global resourcesheld int = 0

-- Objects for sync at resource * SCENES + scene. An immutable outline
-- uses only the first slot of its block, whichever scene sent it.
type Objects = arr 1344 opt paint.Mapped

-- A binary16 exponent of all ones denotes infinity or NaN.
fn finitecolor v u64 -> bool = v & 0x7C00 != 0x7C00 && v >> 16 & 0x7C00 != 0x7C00 && v >> 32 & 0x7C00 != 0x7C00

-- Clamp the alpha word before any floating-point operation. Positive
-- binary16 values sort by their bits. Negative values and NaNs map to zero.
fn clampalpha v u64 -> u64 = {
  let a = v >> 48
  if a <= 0x3C00 then return v
  let rgb = v & 0x0000FFFFFFFFFFFF
  if a <= 0x7C00 then rgb | 0x3C00000000000000 else rgb
}

-- Whether a resource's header describes bytes of its size: NoReason or its refusal reason.
fn resourcecheck r Resource -> RefusalReason = {
  if r.kind == u32 ColorFontResource then {
    if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w != 0 || r.h != 0 || r.format != 0 then return BadKind
    return NoReason
  }
  if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w == 0 || r.h == 0 || r.w > IMAGE_SIDE_MAX || r.h > IMAGE_SIDE_MAX then return BadKind
  let bytes = if r.format == FORMAT_RGBA8 then 4 else if r.format == FORMAT_RGBA16F then 8 else 0
  if r.size != u64 r.w * u64 r.h * u64 bytes then return BadKind
  if r.kind == u32 ImageResource || r.kind == u32 OutlineResource then {
    if r.kind == u32 OutlineResource && (r.format != FORMAT_RGBA8 || r.w != u32 outline.WIDTH || r.h > u32 outline.COLLECTION_ROWS) then return BadKind
    return NoReason
  }
  BadKind
}

-- What admit made of a resource: Entered, a new entry of the table;
-- Shared, scene k now among the senders of an entry another sent; Sent,
-- scene k sent it already; Conflicting, under another description;
-- NoRoom; BadName, bytes that do not hash to the name; BadFont, a colour
-- font that does not parse; BadBands, an outline's curve bands not
-- valid; BadRgb, a half-float texel not finite.
type Admission = enum#u32 Entered#0 | Shared#1 | Sent#2 | Conflicting#3 | NoRoom#4 | BadName#5 | BadFont#6 | BadBands#7 | BadRgb#8

-- How, the entry, and the ticks the bytes took to hash.
type Admit = rec how Admission, i int, ticks int

-- Resource r scene k sent, its bytes o: hashed and the hash checked
-- against the name before any node may use it, then one entry however
-- many scenes send it. room is a host's say on its budget for the scene
-- (host.hold). Without it the resource is NoRoom. A table that is
-- full where room was said ends the cell: a host counts what the table
-- holds. A colour font's bases are noted and a half-float texel's alpha
-- clamped in o.
fn admit k int, r Resource, o view byte, room bool -> Admit = {
  use text.color
  let t0 = cpuTicks ()
  let hash = sha256 o[0..int r.size]
  let ticks = cpuTicks () - t0
  if !samename hash r.hash then return Admit { BadName, -1, ticks }
  var held = -1
  for i in 0..resourcecount {
    if !resources[i].used || !samename resources[i].r.hash hash then continue
    let other = resources[i].r
    let matches = other.kind == r.kind && other.format == r.format && other.w == r.w && other.h == r.h
    if resources[i].sent[k] then {
      if matches then resources[i].left[k] = false
      return Admit { (if matches then Sent else Conflicting), i, ticks }
    }
    if matches then held = i
  }
  if !room then return Admit { NoRoom, -1, ticks }
  var face = color.Face { }
  if r.kind == u32 ColorFontResource && held < 0 then {
    if let parsed = color.open o[0..int r.size] then face = parsed else return Admit { BadFont, -1, ticks }
  }
  var shapes = u32 0
  if r.kind == u32 OutlineResource && held < 0 then {
    shapes = outline.shapecount o[0..int r.size]
    if shapes == 0 then return Admit { BadBands, -1, ticks }
  }
  if r.format == FORMAT_RGBA16F then {
    for i in 0..int (r.size / 8) {
      let v = load u64 o (i * 8)
      if !finitecolor v then return Admit { BadRgb, -1, ticks }
      if v >> 48 > 0x3C00 then store o (i * 8) (clampalpha v)
    }
  }
  if held >= 0 then {
    resources[held].sent[k] = true
    return Admit { Shared, held, ticks }
  }
  var i = 0
  while i < resourcecount && resources[i].used { i = i + 1 }
  if i == RESOURCES then panic "scene: FAILED: more resources than the table holds, where room was said\n"
  if i == resourcecount then resourcecount = resourcecount + 1
  resourceserial = resourceserial + 1
  if r.kind == u32 ColorFontResource then {
    let d = o[face.colr.off..face.colr.off + face.colr.len]
    metadata[i] = arr 8192 byte
    for j in 0..color.u d face.bases 4 {
      let gid = color.u d (face.bases + 4 + 6 * j) 2
      metadata[i][gid / 8] = metadata[i][gid / 8] | byte 1 << byte (gid % 8)
    }
  } else if shapes == 1 then store metadata[i] 0 (u32 0) else if shapes > 1 then {
    let bytes = int shapes * 4
    blit metadata[i][0..bytes] o[0..bytes]
  }
  resources[i] = Res { used = true, shapes = shapes, r = r, face = face, serial = resourceserial }
  resources[i].sent[k] = true
  resourcesheld = resourcesheld + 1
  Admit { Entered, i, ticks }
}

-- Scene k lets the resource of that hash go (std.scene.MsgRelease): no
-- record of its may name it from here
-- (resourceof), and it is the scene's again if the scene sends it again
-- (admit). Its entry, which stays the scene's for the nodes that name it
-- until a host finds none (unnamed) and takes it out (unsend); or -1
-- for a hash the scene did not send or has let go.
fn letgo k int, hash arr 32 byte -> int = {
  let i = resourceof k hash
  if i >= 0 then resources[i].left[k] = true
  i
}

-- Whether no node of scene k draws from resource i: one going out by a
-- motion is a node until it is gone.
fn unnamed k int, i int -> bool = {
  for j in 0..NODES {
    if nodes[k * NODES + j].used && int nodes[k * NODES + j].resource == i + 1 then return false
  }
  true
}

-- Scene k has resource i no more; with no sender left the resource is
-- no more.
fn unsend i int, k int = {
  resources[i].sent[k] = false
  resources[i].left[k] = false
  var any = false
  for j in 0..SCENES { if resources[i].sent[j] then any = true }
  if !any then resources[i] = Res { }
}

-- ---- Motion (docs/scene.md 3.4) ----

-- What moves of a node is 18 numbers: its position, its size, its
-- scroll, its four radii, and its color and its border's, each
-- premultiplied. A track is the numbers that move together, and there
-- are five: a put's curve moves every number of a track it changes any
-- of. SX and SY are where the scroll is among the 18.
const TRACKS int = 5

-- The tracks of the scroll offsets and of the two colors.
const SCROLL int = 2

const COLORS int = 4
const SX int = 4
const SY int = 5

-- Where track g's numbers start among the 18: the fifth is their end.
fn trackat g int -> int = match g {
  0 => 0
  1 => 2
  2 => 4
  3 => 6
  4 => 10
  _ => 18
}

-- How near its target a track's numbers are when it is taken to be at
-- rest: a 256th of a unit, a 64th of a pixel at the largest scale; and
-- for the colors a 4,096th, under a binary16's step near 1.
fn near g int -> float = if g == 4 then 0.000244140625 else 0.00390625

-- A track: its curve, NoCurve at rest, the curve's time in seconds and
-- a spring's bounce; the tick it started at, which is the one before
-- the first frame that showed it, not known while it is pending, put
-- and not yet met by a frame; and how many ticks after its start it
-- rests. Both are whole until the display's period changes under the
-- motion: they are then what they were in ticks of the new period,
-- which need not be whole, and a start may fall before tick 0
-- (setperiod).
type Track = rec
  curve Curve,
  pending bool,
  seconds float,
  bounce float,
  start float,
  settle float

-- Color v as a dimmed scene shows it (std.scene.NODE_DIM):
-- grey at half its brightness, its alpha kept, which is what
-- std/paint.wgsl makes of a quad with FLAG_DIM. For glass in a dimmed
-- scene, whose tint and border are the scene's and are dimmed here,
-- and whose picture is not: what of it is the scene's was dimmed where
-- it was drawn, and the rest is not the scene's.
fn dimmed v u64 -> u64 = {
  let grey = tohalf ((unhalf (v & 0xFFFF) * 0.22897456 + unhalf (v >> 16 & 0xFFFF) * 0.69173852 + unhalf (v >> 32 & 0xFFFF) * 0.07928691) * 0.5)
  grey | grey << 16 | grey << 32 | v & 0xFFFF000000000000
}

-- A binary16 as a number: an infinity or a NaN, which only an alpha may
-- be, as 0.
fn unhalf bits u64 -> float = {
  let e = int (bits >> 10 & 31)
  let m = float (bits & 1023)
  var v = float 0
  if e == 0 then v = m / 16777216 else if e < 31 then {
    v = (1024 + m) / 1024
    var k = e - 15
    while k > 0 {
      v = v * 2
      k = k - 1
    }
    while k < 0 {
      v = v / 2
      k = k + 1
    }
  }
  if bits & 0x8000 != 0 then -v else v
}

-- The binary16 nearest v, the largest for one past it.
fn tohalf v float -> u64 = {
  let sign = if v < 0 then u64 0x8000 else 0
  var a = if v < 0 then -v else v
  if !(a > 0) then return sign
  if a >= 65504 then return sign | 0x7BFF
  if a < 0.00006103515625 then return sign | u64 (math.nearest (a * 16777216))
  var e = 15
  while a >= 2 {
    a = a / 2
    e = e + 1
  }
  while a < 1 {
    a = a * 2
    e = e - 1
  }
  var m = math.nearest ((a - 1) * 1024)
  if m == 1024 then {
    m = 0
    e = e + 1
  }
  sign | u64 e << 10 | u64 m
}

-- A color's four numbers into p from o: red, green and blue times its
-- alpha, and the alpha, between 0 and 1 as clampalpha has it: an
-- infinity above is 1, and a NaN 0.
fn premultiply p ref arr 18 f32, o int, color u64 = {
  let alpha = if color >> 48 == 0x7C00 then float 1 else unhalf (color >> 48)
  let a = if !(alpha > 0) then float 0 else if alpha > 1 then float 1 else alpha
  for c in 0..3 { p[o + c] = f32 (unhalf (color >> u64 (16 * c) & 0xFFFF) * a) }
  p[o + 3] = f32 a
}

-- The color whose premultiplied numbers are the four of p from o. A
-- spring may carry an alpha past 1 on its way: the color is the numbers
-- over that alpha, and its alpha 1.
fn straight p ref arr 18 f32, o int -> u64 = {
  let alpha = float p[o + 3]
  if !(alpha > 0) then return 0
  var color = tohalf (if alpha > 1 then float 1 else alpha) << 48
  for c in 0..3 { color = color | tohalf (float p[o + c] / alpha) << u64 (16 * c) }
  color
}

-- A record's 18 numbers. A group that says no opacity has all of it:
-- its color's alpha is 1 among them, so that an opacity a put gives
-- or takes moves from and to none, and not from and to nothing shown.
fn pose r scene.Node -> arr 18 f32 = {
  var p = arr 18 f32
  p[0] = r.x
  p[1] = r.y
  p[2] = r.w
  p[3] = r.h
  p[SX] = r.scrollx
  p[SY] = r.scrolly
  for c in 0..4 { p[6 + c] = r.radii[c] }
  premultiply p 10 r.color
  premultiply p 14 r.bordercolor
  if r.kind == Group && r.flags & NODE_OPACITY == 0 then p[13] = 1
  p
}

-- Node i's record as the last frame showed it: its size, radii and
-- colors where its motions have them. Its position and scroll a frame
-- takes from cur. A group whose opacity moves has one, whatever its
-- record says: the one it is at.
fn shown i int -> scene.Node = {
  var n = nodes[i].n
  n.w = nodes[i].cur[2]
  n.h = nodes[i].cur[3]
  for c in 0..4 { n.radii[c] = if nodes[i].cur[6 + c] > 0 then nodes[i].cur[6 + c] else 0 }
  let st = looking i
  if nodes[i].tracks[4].curve != NoCurve then {
    n.color = straight nodes[i].cur 10
    n.bordercolor = straight nodes[i].cur 14
    if n.kind == Group then n.flags = n.flags | NODE_OPACITY
  } else if st >= 0 && styles[st].fields & STATE_COLOR != 0 && colored n then n.color = styles[st].color
  if st >= 0 && styles[st].fields & STATE_SOURCE != 0 && n.kind == Box && n.paint == ImagePaint && sourcefits (int nodes[i].resource - 1) styles[st].source then n.source = styles[st].source
  if n.w < 0 then n.w = 0
  if n.h < 0 then n.h = 0
  n
}

-- A motion t seconds after its start, as four numbers. What is left of
-- a number's way to its target is p times what it was at the start plus
-- q times the speed it started with, and its speed dp and dq times
-- those: a spring is linear in where it starts and how fast, and a
-- cubic curve takes no speed, so its q and dq are 0.
type Coef = rec
  p float,
  q float,
  dp float,
  dq float

-- The last motion asked for and its numbers: the nodes of a list move
-- by one curve from one tick, and ask the same.
type Asked = rec
  curve Curve,
  seconds float,
  bounce float,
  t float,
  c Coef

global asked Asked

fn coef curve Curve, seconds float, bounce float, t float -> Coef = {
  if curve == asked.curve && seconds == asked.seconds && bounce == asked.bounce && t == asked.t then return asked.c
  var c = Coef { }
  if curve == Spring then c = sprung seconds bounce t else {
    let e, slope = cubic curve (if t >= seconds then float 1 else t / seconds)
    c = Coef { p = 1 - e, dp = -slope / seconds }
  }
  asked = Asked { curve, seconds, bounce, t, c }
  c
}

-- A cubic curve at u of its time, 0 to 1: how far along it is, and how
-- steep. CSS's four, each by its two control points, and the straight
-- line. Newton's steps find where the curve's time is u, and halving
-- does where they leave the curve.
fn cubic curve Curve, u float -> float, float = {
  if curve == Linear then return u, 1
  let x1 = if curve == Ease then 0.25 else if curve == EaseOut then float 0 else 0.42
  let y1 = if curve == Ease then 0.1 else float 0
  let x2 = if curve == Ease then 0.25 else if curve == EaseIn then float 1 else 0.58
  let cx = 3 * x1
  let bx = 3 * (x2 - x1) - cx
  let ax = 1 - cx - bx
  let cy = 3 * y1
  let by = 3 * (1 - y1) - cy
  let ay = 1 - cy - by
  var s = u
  for _ in 0..8 {
    let d = (3 * ax * s + 2 * bx) * s + cx
    if d > 0.000001 then s = s - (((ax * s + bx) * s + cx) * s - u) / d
  }
  let miss = ((ax * s + bx) * s + cx) * s - u
  if s < 0 || s > 1 || miss > 0.0000001 || miss < -0.0000001 then {
    var lo = float 0
    var hi = float 1
    for _ in 0..48 {
      s = (lo + hi) / 2
      if ((ax * s + bx) * s + cx) * s < u then lo = s else hi = s
    }
  }
  let dx = (3 * ax * s + 2 * bx) * s + cx
  let dy = (3 * ay * s + 2 * by) * s + cy
  ((ay * s + by) * s + cy) * s, if dx > 0.000001 then dy / dx else 0
}

-- A spring's stiffness and damping from its duration and bounce, as
-- SwiftUI's has them: it turns 2 pi in its duration, and is damped 1
-- less its bounce, or for a bounce below 0 the more, 1 over 1 plus it.
fn stiff seconds float, bounce float -> float, float = {
  let z = if bounce >= 0 then 1 - bounce else 1 / (1 + bounce)
  2 * math.PI / seconds, z
}

-- A spring t seconds after its start: the closed form of a damped
-- spring, which swings while it decays when damped under 1, and decays
-- as one exponential at 1 and as two above it.
fn sprung seconds float, bounce float, t float -> Coef = {
  let w, z = stiff seconds bounce
  if z < 1 then {
    let wd = w * math.sqrt (1 - z * z)
    let d = math.exp (-z * w * t)
    let s, c = math.sincos (wd * t)
    return Coef { d * (c + z * w / wd * s), d * s / wd, -d * w * w / wd * s, d * (c - z * w / wd * s) }
  }
  if z == 1 then {
    let d = math.exp (-w * t)
    return Coef { d * (1 + w * t), d * t, -d * w * w * t, d * (1 - w * t) }
  }
  let root = w * math.sqrt (z * z - 1)
  let r1 = root - z * w
  let r2 = -root - z * w
  let e1 = math.exp (r1 * t)
  let e2 = math.exp (r2 * t)
  Coef { (r1 * e2 - r2 * e1) / (r1 - r2), (e1 - e2) / (r1 - r2), r1 * r2 * (e2 - e1) / (r1 - r2), (r1 * e1 - r2 * e2) / (r1 - r2) }
}

-- Whether a spring that started far from its target and fast, both in
-- nears, is within one of it from t on: by what bounds its p and q from
-- then on, which falls with t once t is the spring's time over 2 pi.
fn rests seconds float, bounce float, far float, fast float, t float -> bool = {
  let w, z = stiff seconds bounce
  if z < 1 then {
    let d = math.exp (-z * w * t)
    let wd = w * math.sqrt (1 - z * z)
    return d * (1 + z * w / wd) * far + d / wd * fast <= 1
  }
  if z == 1 then {
    let d = math.exp (-w * t)
    return d * (1 + w * t) * far + d * t * fast <= 1
  }
  let root = w * math.sqrt (z * z - 1)
  let e1 = math.exp ((root - z * w) * t)
  (root + z * w) * e1 / (2 * root) * far + e1 / (2 * root) * fast <= 1
}

-- The most ticks a motion lasts: past them it is taken to be at rest.
const LASTS u64 = 1099511627776

-- How many ticks of unit seconds after its start a motion rests: a
-- cubic curve at its time's end, and a spring at the first tick from
-- which it stays within near of its target, found by doubling and then
-- by halving.
fn settles curve Curve, seconds float, bounce float, far float, fast float, unit float -> u64 = {
  if curve != Spring then {
    let whole = u64 (seconds / unit)
    return if float whole * unit < seconds then whole + 1 else if whole == 0 then 1 else whole
  }
  var lo = u64 (seconds / (2 * math.PI) / unit) + 1
  var hi = lo
  while !rests seconds bounce far fast (float hi * unit) && hi < LASTS {
    lo = hi
    hi = hi * 2
  }
  while hi - lo > 1 {
    let mid = lo + (hi - lo) / 2
    if rests seconds bounce far fast (float mid * unit) then hi = mid else lo = mid
  }
  hi
}

fn size v float -> float = if v < 0 then -v else v
fn larger a float, b float -> float = if a > b then a else b

-- The farthest a motion carries a number, each way: twice what a record
-- may. A spring put after a faster one starts with that one's speed,
-- which a slow spring would carry any distance: past REACH the number
-- is held there, so that what a frame places stays finite and the sums
-- of a walk stay numbers.
const REACH float = 33554432

-- The fastest a motion is taken to go, in units a second: what the
-- shortest spring, a millisecond's, gives a number that has all of
-- REACH to go, many times over.
const FASTEST float = 1000000000000000000

-- v within lim of zero, a NaN at -lim.
fn within v float, lim float -> float = if !(v >= -lim) then -lim else if v > lim then lim else v

-- Node i from the 18 numbers was to the 18 numbers to, by a curve: each
-- track any number of which changed moves from where it is, and a
-- spring from how fast it is going, as the tick its scene was last
-- advanced to had it; with no curve it is at to at once. A track
-- nothing changed goes on as it was going. A put of a node that is
-- there, of its kind, is this by the record's curve, from the look the
-- node had where it was in the tree to the one the record has where
-- the put places it. A put that gives it another parent has its
-- position there at once (put), for where it was under the one is no
-- place under the other, and moves the rest. The colors at rest are
-- where was has them and not where they last moved to: a node's look
-- changes with the tree and the pointer with no motion of its own
-- (statesof), and the next motion starts from what is on screen.
fn move i int, was arr 18 f32, to arr 18 f32, curve Curve, duration u32, bounce f32 = {
  let unit = float period / 1000000000
  for g in 0..TRACKS {
    var changed = false
    let a = trackat g
    let b = trackat (g + 1)
    for s in a..b { if was[s] != to[s] then changed = true }
    if !changed then continue
    if curve == NoCurve || duration == 0 then {
      nodes[i].tracks[g] = Track { }
      for s in a..b { nodes[i].cur[s] = to[s] }
      continue
    }
    let going = nodes[i].tracks[g]
    if going.curve == NoCurve || !going.pending then {
      var c = Coef { }
      let ticks = since now[i / NODES] going.start
      if going.curve != NoCurve then c = coef going.curve going.seconds going.bounce (ticks * unit)
      for s in a..b {
        nodes[i].vel[s] = f32 (within (c.dp * (float nodes[i].began[s] - float was[s]) + c.dq * float nodes[i].vel[s]) FASTEST)
        if going.curve == NoCurve && g == COLORS then nodes[i].cur[s] = was[s]
        nodes[i].began[s] = nodes[i].cur[s]
      }
    }
    nodes[i].tracks[g] = Track { curve = curve, pending = true, seconds = float duration / 1000, bounce = float bounce }
    nodes[i].moving = true
  }
}

-- ---- States ----

-- How a node looks in a state (scene.State): which
-- of its color and its image's source the state has in place of the
-- node's own. A node has two, at twice its index and one more: hovered
-- and pressed.
type Style = rec fields u32, color u64, source arr 4 f32

global styles arr 57344 Style

-- The node of a scene the pointer is on, and the one a button holds,
-- as a host last said (point): its id and its lifetime, id 0 for none.
-- At twice the scene and one more.
type Pointed = rec id u32, lifetime u64

global pointed arr 14 Pointed = arr 14 Pointed

-- The node p names in scene k while it is still that node, else 0.
fn live k int, p Pointed -> u32 = {
  if p.id == 0 then return 0
  let i = nodeof k p.id
  if i >= 0 && nodes[i].lifetime == p.lifetime then p.id else 0
}

-- The node of scene k whose states node id shows: the nearest group
-- that says STATES, from id up, else id itself. 0 for 0.
fn ownerof k int, id u32 -> u32 = {
  var a = id
  for _ in 0..DEPTH_MAX + 1 {
    if a == 0 then break
    let n = nodes[node k a].n
    if n.kind == Group && n.flags & NODE_STATES != 0 then return a
    a = n.parent
  }
  id
}

-- Whether node id of scene k is node top or under it. Neither is for
-- no node.
fn inside k int, top u32, id u32 -> bool = {
  if top == 0 then return false
  var a = id
  for _ in 0..DEPTH_MAX + 1 {
    if a == top then return true
    if a == 0 then return false
    a = nodes[node k a].n.parent
  }
  false
}

-- The states node i is in now, STATE_HOVER and STATE_PRESS: those of
-- the node whose states it shows, which is hovered while the node the
-- pointer is on is it or under it, and pressed while the node a button
-- holds is. They are not kept: they are by the tree as it is, so a node
-- put, moved or deleted since needs nothing done.
fn statesof i int -> u32 = {
  let k = i / NODES
  if pointed[2 * k].id == 0 && pointed[2 * k + 1].id == 0 then return 0
  let g = ownerof k nodes[i].n.id
  (if inside k g (live k pointed[2 * k]) then STATE_HOVER else 0) | (if inside k g (live k pointed[2 * k + 1]) then STATE_PRESS else 0)
}

-- The style node i shows now: the pressed one before the hovered, of
-- the states it is in and has a look for, or -1.
fn looking i int -> int = {
  if !nodes[i].styled then return -1
  let bits = statesof i
  if bits & STATE_PRESS != 0 && styles[2 * i + 1].fields != 0 then return 2 * i + 1
  if bits & STATE_HOVER != 0 && styles[2 * i].fields != 0 then return 2 * i
  -1
}

-- The 18 numbers record r shows at rest with style st, -1 for none:
-- the record's, with the style's color in place of its own.
fn lookas st int, r scene.Node -> arr 18 f32 = {
  var p = pose r
  if st >= 0 && styles[st].fields & STATE_COLOR != 0 && colored r then premultiply (ref p) 10 styles[st].color
  p
}

-- Whether record r is of a node with a color of its own, which a
-- state's may stand for: not a group's, a cell's or a box's that an
-- image fills.
fn colored r scene.Node -> bool = r.kind != Group && r.kind != Cell && r.kind != Surface && r.kind != Canvas && !(r.kind == Box && r.paint == ImagePaint)

-- The 18 numbers node i shows at rest with record r, in the look it is
-- in.
fn look i int, r scene.Node -> arr 18 f32 = lookas (looking i) r

-- Node i has no look for either state.
fn unstyle i int = {
  if !nodes[i].styled then return
  styles[2 * i] = Style { }
  styles[2 * i + 1] = Style { }
  nodes[i].styled = false
}

-- A state's record for scene k: how its node looks hovered or pressed,
-- or with no fields no look for that state. A color is for a node that
-- has one of its own, and a source for a box an image fills, a
-- rectangle of that image; what the record does not name is zero. The
-- node goes to the look by its own curve when it is in the state now.
-- NoReason, or why not.
fn state k int, r State -> RefusalReason = {
  let i = nodeof k r.id
  if i < 0 then return BadId
  if r.state != STATE_HOVER && r.state != STATE_PRESS || r.reserved != 0 then return BadKind
  if r.fields & (0xFFFFFFFF ^ (STATE_COLOR | STATE_SOURCE)) != 0 then return BadKind
  let n = nodes[i].n
  let image = n.kind == Box && n.paint == ImagePaint
  if r.fields & STATE_COLOR == 0 && r.color != 0 then return BadKind
  if r.fields & STATE_COLOR != 0 && !colored n then return BadKind
  if !finitecolor r.color then return BadColor
  for j in 0..4 {
    if !position r.source[j] then return BadNumber
    if r.fields & STATE_SOURCE == 0 && r.source[j] != 0 then return BadKind
  }
  if r.fields & STATE_SOURCE != 0 && (!image || !sourcefits (int nodes[i].resource - 1) r.source) then return BadSource
  let was = look i n
  var st = Style { fields = r.fields }
  if r.fields & STATE_COLOR != 0 then st.color = clampalpha r.color
  if r.fields & STATE_SOURCE != 0 then st.source = r.source
  styles[2 * i + int r.state - 1] = st
  nodes[i].styled = styles[2 * i].fields != 0 || styles[2 * i + 1].fields != 0
  move i was (look i n) n.curve n.duration n.bounce
  if nodes[i].moving then lively[k] = true
  NoReason
}

-- The pointer is on node hover of scene k and a button holds node
-- press, each one that takes input, 0 for none: a host says so when
-- either changed. The nodes whose states that changes go to the look
-- they have for the states they are in, by their own curves: those
-- that show the states of a node the old and the new do not both turn
-- (owners). True when a node looks other than it did, so that a frame
-- is due.
fn point k int, hover u32, press u32 -> bool = {
  let h = named k hover
  let p = named k press
  if h.id == pointed[2 * k].id && h.lifetime == pointed[2 * k].lifetime && p.id == pointed[2 * k + 1].id && p.lifetime == pointed[2 * k + 1].lifetime then return false
  var turned = arr 136 u32
  var n = owners k (live k pointed[2 * k]) h.id (ref turned) 0
  n = owners k (live k pointed[2 * k + 1]) p.id (ref turned) n
  for j in 0..n { let _ = own k turned[j] false }
  pointed[2 * k] = h
  pointed[2 * k + 1] = p
  var seen = false
  for j in 0..n { if own k turned[j] true then seen = true }
  seen
}

-- Node id of scene k as point keeps it: with its lifetime, none for 0
-- or for no node.
fn named k int, id u32 -> Pointed = {
  let i = if id == 0 then -1 else nodeof k id
  if i < 0 then Pointed { } else Pointed { id, nodes[i].lifetime }
}

-- Node id of scene k goes, with what is under it when under says so:
-- where the pointer's node or the held one is among them, it is the
-- going node's parent from now, so that what showed its states and
-- still stands does not lose them before a host says where the
-- pointer is now.
fn repoint k int, id u32, under bool = {
  for which in 0..2 {
    let p = live k pointed[2 * k + which]
    if p != 0 && (p == id || under && inside k id p) then pointed[2 * k + which] = named k nodes[node k id].n.parent
  }
}

-- The next node up from a, a node of scene k whose states a pointed
-- node turns, that it turns too: the nearest group over a that says
-- STATES, 0 for none.
fn nextowner k int, a u32 -> u32 = {
  var up = nodes[node k a].n.parent
  for _ in 0..DEPTH_MAX + 1 {
    if up == 0 then break
    let n = nodes[node k up].n
    if n.kind == Group && n.flags & NODE_STATES != 0 then return up
    up = n.parent
  }
  0
}

-- Into into from n on: the nodes whose states turn when the pointed
-- node of scene k goes from was to now, 0 for none. Each turns the
-- node whose states it shows and every group over that one that says
-- STATES, and those both turn stay as they are. The count with them.
fn owners k int, was u32, now u32, into ref arr 136 u32, n int -> int = {
  var count = n
  for side in 0..2 {
    var a = ownerof k (if side == 0 then was else now)
    let other = if side == 0 then now else was
    for _ in 0..DEPTH_MAX + 2 {
      if a == 0 then break
      if !turns k other a then {
        into[count] = a
        count = count + 1
      }
      a = nextowner k a
    }
  }
  count
}

-- Whether pointed node id of scene k, 0 for none, turns the states of
-- node a: a is the node whose states id shows, or a group over that
-- one that says STATES.
fn turns k int, id u32, a u32 -> bool = {
  var o = ownerof k id
  for _ in 0..DEPTH_MAX + 2 {
    if o == 0 then return false
    if o == a then return true
    o = nextowner k o
  }
  false
}

-- Node owner of scene k and, where it is a group that says STATES,
-- everything under it down to the next such group: each is turned.
fn own k int, owner u32, apply bool -> bool = {
  let top = nodes[node k owner].n
  if top.kind != Group || top.flags & NODE_STATES == 0 then return turn (node k owner) apply
  var seen = false
  var sp = 1
  stack[0] = u16 owner
  while sp != 0 {
    sp = sp - 1
    let i = node k (u32 stack[sp])
    var ch = u32 nodes[i].firstchild
    while ch != 0 {
      let c = nodes[node k ch].n
      if c.kind != Group || c.flags & NODE_STATES == 0 then {
        stack[sp] = u16 ch
        sp = sp + 1
      }
      ch = u32 nodes[node k ch].nextsibling
    }
    if turn i apply then seen = true
  }
  seen
}

-- Node i, when it has a look: before the pointer's nodes change it
-- remembers the look it is in (was), and with apply, after, goes from
-- that one to the one it is in now by its own curve. True when its
-- look changed.
fn turn i int, apply bool -> bool = {
  if !nodes[i].styled then return false
  let st = looking i
  if !apply then {
    nodes[i].was = i32 st
    return false
  }
  if st == int nodes[i].was then return false
  let n = nodes[i].n
  move i (lookas (int nodes[i].was) n) (lookas st n) n.curve n.duration n.bounce
  nodes[i].was = i32 st
  if nodes[i].moving then lively[i / NODES] = true
  true
}

-- Every moving node of scene k at tick: each track under way where its
-- closed form has it so long after its start, or at the record's, to
-- the bit, from its settle tick on, when it is over. A track put since
-- the last frame starts a tick before this one. A node whose record
-- says EXIT goes, with what is under it, once it is at rest. A scene
-- none of whose nodes moves or is to go is not looked through.
fn advance k int, tick u64 = {
  now[k] = float tick
  if !lively[k] then return
  lively[k] = barsgo k
  if lively[k] then stillmoving = stillmoving + 1
  let unit = float period / 1000000000
  for j in 0..NODES {
    let i = k * NODES + j
    if !nodes[i].used then continue
    if nodes[i].moving then {
      let to = look i nodes[i].n
      var still = false
      for g in 0..TRACKS {
        if nodes[i].tracks[g].curve == NoCurve then continue
        let a = trackat g
        let b = trackat (g + 1)
        if nodes[i].tracks[g].pending then {
          var far = float 0
          var fast = float 0
          for s in a..b {
            far = larger far (size (float nodes[i].began[s] - float to[s]))
            fast = larger fast (size (float nodes[i].vel[s]))
          }
          let tr = nodes[i].tracks[g]
          nodes[i].tracks[g].pending = false
          nodes[i].tracks[g].start = float tick - 1
          nodes[i].tracks[g].settle = float (settles tr.curve tr.seconds tr.bounce (far / near g) (fast / near g) unit)
        }
        let tr = nodes[i].tracks[g]
        let ticks = since (float tick) tr.start
        if ticks >= tr.settle then {
          nodes[i].tracks[g] = Track { }
          for s in a..b { nodes[i].cur[s] = to[s] }
          continue
        }
        still = true
        let c = coef tr.curve tr.seconds tr.bounce (ticks * unit)
        for s in a..b {
          nodes[i].cur[s] = f32 (within (float to[s] + c.p * (float nodes[i].began[s] - float to[s]) + c.q * float nodes[i].vel[s]) REACH)
        }
      }
      nodes[i].moving = still
      if still then {
        stillmoving = stillmoving + 1
        lively[k] = true
      }
    }
    if !nodes[i].moving && nodes[i].n.flags & NODE_EXIT != 0 then { let _ = delete k (u32 (j + 1)) }
  }
}

-- The display's period is ns from now on, ticks counted on as they
-- were: a motion under way has run as long as it had, and rests as long
-- from now as it would have, in ticks of the new period, so that it
-- neither jumps nor rests early. Now is the display's last tick, the
-- latest any scene was advanced to: a scene that sat out since has its
-- motions run on meanwhile, as a frame that came late has. The tick
-- such a scene was last advanced to is counted again too, as long
-- before the display's last as it was, so that a put to it still reads
-- the moment its numbers are of. A period of 0 is none, and is not
-- taken.
fn setperiod ns u64 = {
  if ns == 0 || ns == period then return
  let ratio = float period / float ns
  period = ns
  var last = float 0
  for k in 0..SCENES { if now[k] > last then last = now[k] }
  for i in 0..nodes.len {
    if !nodes[i].used || !nodes[i].moving then continue
    for g in 0..TRACKS {
      let tr = nodes[i].tracks[g]
      if tr.curve == NoCurve || tr.pending then continue
      nodes[i].tracks[g].start = last - (last - tr.start) * ratio
      nodes[i].tracks[g].settle = tr.settle * ratio
    }
  }
  for b in 0..BARS { if bars[b].used then bars[b].since = last - (last - bars[b].since) * ratio }
  for k in 0..SCENES { now[k] = last - (last - now[k]) * ratio }
}

-- The ticks from a track's start to tick, none before it.
fn since tick float, start float -> float = if tick > start then tick - start else 0

-- A scroll group's scroll set to v along an axis, as the wheel sets it:
-- there at once, and whatever motion its scroll was in is over.
fn scrollto i int, axis int, v f32 = {
  nodes[i].cur[if axis == 0 then SY else SX] = v
  nodes[i].tracks[SCROLL] = Track { }
}

-- Elastic displacement is presentation only. Keep the client's scroll
-- and the thumb in bounds. A reused node ID never inherits a stretch.
type Stretch = rec lifetime u64, band elastic.Band

global stretch arr 2 Stretch

-- ---- Scrollbars ----

-- A scroll group's bars are the scene's own (docs/scene.md 3.9): a thumb
-- over the content along the far edge of each
-- axis the content is longer than the clip on. The numbers are units.
-- The thumb's middle line is normally BAR_CENTER in from the edge.
-- At half scale a short wide bar moves one unit inward to keep a
-- pixel clear of the corner (placebars). The thumb is
-- BAR_THIN thick, BAR_WIDE while the pointer is on the bar or drags it,
-- a pill. Its rail starts as far in from the clip's start as the thumb
-- is from the edge, so that its end cap sits in the corner as it does
-- against the edge, and ends so too, or BAR_CORNER before the far edge
-- where the other axis has a bar, which leaves the corner to neither.
-- It is at least BAR_MIN long, or as long as a rail shorter than that.
-- BAR_STRIP is the band along the edge
-- that takes the pointer while a bar shows, and BAR_FADE the seconds a
-- bar takes to go. A group has bars only when it is two bands or more
-- wide and high, so that a band is half of it or less each way: what
-- is in a thin row takes its presses.
const BAR_CENTER f32 = 8

const BAR_THIN f32 = 8
const BAR_WIDE f32 = 14
const BAR_MIN f32 = 24
const BAR_CORNER f32 = 15
const BAR_STRIP f32 = 16
const BAR_FADE float = 0.2

-- A scroll group whose bars show or are going: the node, by its index
-- and its lifetime; whether it shows, else the tick it began to go at,
-- which is the tick before its scene's next when pending; and, while
-- it shows, the axis, one more than it, 0 for none, the pointer is on a
-- bar of and the one it drags, which a host says (barpoint).
type Bar = rec
  used bool,
  i int,
  lifetime u64,
  on bool,
  pending bool,
  since float,
  hot int,
  held int

-- As many groups as show bars at once: the one the pointer is on, and
-- those still going that it left.
const BARS int = 8

global bars arr 8 Bar = arr 8 Bar

-- Which of bars is node i's, a scroll group that is still that node,
-- or -1: the bars of one that is not are forgotten here, and a put that
-- has a group scroll no more or be another kind of node, and a delete,
-- ask for that, so that every bar in the table is a live group's.
fn barof i int -> int = {
  for b in 0..BARS {
    if bars[b].used && bars[b].i == i then {
      if nodes[i].used && nodes[i].lifetime == bars[b].lifetime && nodes[i].n.flags & NODE_SCROLL != 0 then return b
      bars[b] = Bar { }
    }
  }
  -1
}

-- Node i's bars show from now on: a host says so when the wheel
-- scrolled it or the pointer came onto a bar of it that was going. With
-- every place taken, the one that has gone furthest gives its own; a
-- host has one group's bars show at a time, so that is one told to go.
fn barshow i int = {
  var b = barof i
  if b < 0 then {
    var least = float 2
    for j in 0..BARS {
      let l = if bars[j].used then barlevel j else float (-1)
      if l < least then {
        least = l
        b = j
      }
    }
    bars[b] = Bar { used = true, i = i, lifetime = nodes[i].lifetime }
  }
  bars[b].on = true
  bars[b].pending = false
}

-- Node i's bars go, the pointer on none of them and dragging none,
-- over BAR_FADE from its scene's next tick, as a motion put since the
-- last frame starts a tick before the next: a host says so when the
-- pointer left the group.
fn barhide i int = {
  let b = barof i
  if b < 0 || !bars[b].on then return
  bars[b].on = false
  bars[b].pending = true
  bars[b].hot = 0
  bars[b].held = 0
  lively[i / NODES] = true
}

-- Scene k is in no frame: its bars are forgotten, so that none of them
-- is there, still to go, when it is in one again.
fn barsdrop k int = {
  for b in 0..BARS { if bars[b].used && bars[b].i / NODES == k then bars[b] = Bar { } }
}

-- The pointer is on the bar of node i, whose bars show, along the axis
-- hot is one more than, and drags the one held is one more than, 0 for
-- none. True when that is news, so that a frame is due.
fn barpoint i int, hot int, held int -> bool = {
  let b = barof i
  if b < 0 || !bars[b].on || bars[b].hot == hot && bars[b].held == held then return false
  bars[b].hot = hot
  bars[b].held = held
  true
}

-- How much of itself bar b shows, 1 to 0: all while it shows, then
-- less by the tick, evenly.
fn barlevel b int -> float = {
  if bars[b].on || bars[b].pending then return 1
  let gone = since now[bars[b].i / NODES] bars[b].since * (float period / 1000000000) / BAR_FADE
  if gone >= 1 then 0 else 1 - gone
}

-- Scene k's bars that are going: those gone are forgotten, and true
-- while one still goes, so that the scene is advanced to its next tick.
fn barsgo k int -> bool = {
  var going = false
  for b in 0..BARS {
    if !bars[b].used || bars[b].i / NODES != k || barof bars[b].i < 0 then continue
    if bars[b].pending then {
      bars[b].pending = false
      bars[b].since = now[k] - 1
    }
    if barlevel b <= 0 then bars[b] = Bar { } else if !bars[b].on then going = true
  }
  going
}

-- A bar's rail along an axis of a scroll group, in the group's own
-- units from its origin: where it starts (start) and how long it is
-- (span), 0 for no bar; the thumb's place (place) and length (thumb); how
-- thick the thumb is (thick); and how far the content scrolls (more).
-- A group less than two bands, 2 * BAR_STRIP, wide or high has no bar
-- on either axis, wide or thin: a band along an edge is half of the
-- group at most each way, and a rail is no shorter than the least
-- thumb or, where the corner leaves it shorter, all thumb. So the two
-- axes' bars are there or not by the content alone.
type Rail = rec
  start f32,
  span f32,
  place f32,
  thumb f32,
  thick f32,
  more f32

-- The rail of node i, a scroll group, along axis, 0 for y, with the
-- thumb wide or thin, its place and length whole pixels of a target of
-- scale pixels to a unit. The thumb is as much of the rail as the clip
-- is of the content, and as far along it as the scroll is along what
-- it may go, never longer than the rail; where the rail's ends are
-- between pixels the thumb's are within half a pixel of them. The rail
-- puts the end caps at the turns of the group's clip, using the
-- radii shown by a put's curve. Where both axes scroll, keep the
-- thin thumb's first cap out of the other bar's strip so it has
-- room to show. The wide thumb has three more units at that end
-- and its rail runs along the edge, needing the full inset. A span
-- of 0 is no bar: nothing to scroll, or a group less than two bands
-- wide or high. The other axis has a bar, and the corner is kept for
-- it, when the content is longer that way too.
fn rail i int, axis int, wide bool, scale f32 -> Rail = {
  let view = if axis == 0 then nodes[i].cur[3] else nodes[i].cur[2]
  let other = if axis == 0 then nodes[i].cur[2] else nodes[i].cur[3]
  let content = if axis == 0 then nodes[i].n.contenth else nodes[i].n.contentw
  let across = if axis == 0 then nodes[i].n.contentw else nodes[i].n.contenth
  let more = content - view
  let thick = if wide then BAR_WIDE else BAR_THIN
  if !(more > 0) || !(view >= 2 * BAR_STRIP) || !(other >= 2 * BAR_STRIP) || !(scale > 0) then return Rail { }
  let most = paint.low view other / 2
  let near = float (paint.high 0 (paint.low most nodes[i].cur[if axis == 0 then 7 else 9]))
  let far = float (paint.high 0 (paint.low most nodes[i].cur[8]))
  let both = across > other
  let reach = f32 (paint.cornerreach near (float view) far)
  let start = paint.high BAR_CENTER (if both && !wide then paint.low reach (view - BAR_STRIP) else reach) - thick / 2
  let end = paint.high BAR_CENTER (f32 (paint.cornerreach far (float view) near)) - thick / 2
  let len = view - start - (if both then paint.high BAR_CORNER end else end)
  let share = len * view / content
  let thumb = paint.low len (snap (paint.high BAR_MIN share) scale)
  let done = paint.low 1 (paint.high 0 (-nodes[i].cur[if axis == 0 then SY else SX] / more))
  Rail { start = start, span = len, place = snap (start + done * (len - thumb)) scale, thumb = thumb, thick = thick, more = more }
}

-- v units as the nearest whole pixel of a target of scale pixels to a
-- unit, in units.
fn snap v f32, scale f32 -> f32 = f32 (pixel (float v) scale) / scale

fn pixel v float, scale f32 -> int = under (v * float scale + 0.5)

-- A clip specified by its two endpoints, including a root tile or the
-- viewport supplied to a local display-list painter.
fn snapclip k paint.Clip, scale f32 -> paint.Clip = paint.Clip { snap k.x0 scale, snap k.y0 scale, snap k.x1 scale, snap k.y1 scale, k.round }

-- Round all four edges independently. Subtracting a far-off origin from
-- a visible endpoint and adding it back in binary32 can lose a pixel.
fn snapedges x float, y float, w f32, h f32, scale f32 -> paint.Edges = paint.Edges { f32 (pixel x scale), f32 (pixel y scale), f32 (pixel (x + float w) scale), f32 (pixel (y + float h) scale) }

-- Both the blend bounds and the draw must include the same pixels,
-- even on the first frame at a new scale, before the client relayout.
-- A pixel offset can bring a distant edge back on screen. Keep its
-- low bits until after adding the offset.
fn boxedges n scene.Node, x float, y float, scale f32 -> paint.Edges = {
  if n.flags & NODE_PIXEL_SHADOW == 0 then return snapedges x y n.w n.h scale
  let dx = int n.source[0]
  let dy = int n.source[1]
  let d = int n.source[2]
  paint.Edges { f32 (pixel x scale + dx - d), f32 (pixel y scale + dy - d), f32 (pixel (x + float n.w) scale + dx + d), f32 (pixel (y + float n.h) scale + dy + d) }
}

-- Snap to the frozen frame's display scale. An inspector picture can
-- paint that frame at a different number of pixels per unit.
fn snapbox n scene.Node, x float, y float, scale f32, target f32 -> paint.Box = {
  let p = boxedges n x y scale
  var radii = n.radii
  if n.flags & NODE_PIXEL_SHADOW != 0 then {
    for i in 0..4 { if radii[i] > 0 then radii[i] = radii[i] + n.source[2] / scale }
  }
  var raster = p
  if target != scale then {
    let ratio = float target / float scale
    raster = paint.Edges { f32 (float p.left * ratio), f32 (float p.top * ratio), f32 (float p.right * ratio), f32 (float p.bottom * ratio) }
  }
  paint.Box { p.left / scale, p.top / scale, (p.right - p.left) / scale, (p.bottom - p.top) / scale, radii, clampalpha n.bordercolor, n.border, n.blur, Some raster }
}

-- The shift to the nearest device pixel, in pixels. A distant first
-- packet still sets the phase of a sibling on screen, even past
-- binary32's last half pixel.
fn pixelshift v float, scale f32 -> float = {
  let px = v * float scale
  float (under (px + 0.5)) - px
}

fn glyphshift x float, y float, first str, scale f32 -> float, float = pixelshift (x + float (load i32 first 4) / 64.0) scale, pixelshift (y + float (load i32 first 8) / 64.0) scale

-- Freeze the first run's shift with the frame: a later put or motion
-- can change that run by the time the frame is drawn again.
fn rowshift e Walk, i int, scale f32 -> float, float = {
  if glyphcount nodes[i].n == 0 then return 0, 0
  let named = nodeof e.slot nodes[i].n.rowfirst
  let first = if named >= 0 && nodes[named].n.kind == GlyphRun && glyphcount nodes[named].n > 0 && nodes[named].n.parent == nodes[i].n.parent then named else i
  let x = e.ox + float nodes[first].cur[0]
  let y = e.oy + float nodes[first].cur[1]
  glyphshift x y nodes[first].text[0..PLACEMENT] scale
}

-- A display list has no node ids. While reading it, keep the shift
-- of the current row's first glyph command and its offset plus one.
type ListRow = rec first u32, dx float, dy float

fn listshift row ref ListRow, off int, first u32, x float, y float, placements str, scale f32 -> float, float = {
  if first == 0 || first != row.first then {
    let dx, dy = glyphshift x y placements scale
    row.first = u32 (off + 1)
    row.dx = dx
    row.dy = dy
  }
  row.dx, row.dy
}

-- Move the packet by the row's shift. Keep the sum in binary64 until
-- its own 26.6 glyph offsets have been added, so a packet boundary
-- introduces no extra rounding of the glyph positions.
fn glyphplace x float, y float, shiftx float, shifty float, scale f32 -> float, float = x + shiftx / float scale, y + shifty / float scale

-- A wide packet can cross the display with its origin far outside it.
-- Intersect its final edges only after adding the width and height.
fn clipwide k paint.Clip, x float, y float, w f32, h f32 -> paint.Clip = paint.Clip { paint.high k.x0 (f32 x), paint.high k.y0 (f32 y), paint.low k.x1 (f32 (x + float w)), paint.low k.y1 (f32 (y + float h)), k.round }

-- The rows of the bars of the scroll group that walk entry e is for,
-- into frame f after what is in the group: for each axis that has a
-- bar, the band that takes the pointer, which draws nothing, as long as
-- the edge or, where the other axis has a bar, as the rail drawn under
-- the pointer; while the pointer is on that bar or drags it, its rail,
-- under a thumb that is wide; and the thumb. Each is a BOX with the group's id, which the tree's
-- record says is a bar's. They are there while the bars go too.
-- A rail shorter than its width has smaller caps. Keep it as narrow
-- as its thumb, at least one pixel inside the edge. At half scale
-- centre the pair on the inner of the two nearest pixel positions.
fn placebars f ref Frame, e Walk = {
  let i = e.bar - 1
  let b = barof i
  if b < 0 then return
  let level = barlevel b
  if !(level > 0) then return
  let w = nodes[i].cur[2]
  let h = nodes[i].cur[3]
  for axis in 0..2 {
    let wide = bars[b].hot == axis + 1 || bars[b].held == axis + 1
    let r = rail i axis wide f.scale
    if !(r.span > 0) then continue
    let both = (rail i (1 - axis) wide f.scale).span > 0
    let long = (if axis == 0 then h else w) - (if both then BAR_CORNER - 1 else 0)
    let far = if axis == 0 then w else h
    let short = wide && r.span < r.thick
    let edge = if short then paint.high (far - BAR_STRIP) (far - r.thick - paint.high 1 (1 / f.scale)) else far - BAR_CENTER - r.thick / 2
    barrow f e axis (far - BAR_STRIP) 0 BAR_STRIP long 0 0 0 true
    if wide then {
      let pad = if short then f32 0 else 1
      barrow f e axis (edge - pad) (r.start - 1) (r.thick + 2 * pad) (r.span + 2) (tohalf (0.4 * level) << 48 | 0x351935193519) 0 0 false
    }
    let ink = if bars[b].held == axis + 1 then 0.9 else if wide then 0.7 else 0.6
    barrow f e axis edge r.place r.thick r.thumb (tohalf (ink * level) << 48) (tohalf ((if wide then 0.07 else 0.3) * level) << 48 | 0x3C003C003C00) 1 false
  }
}

-- One row of a bar along axis: a BOX across units from the group's
-- origin across the axis and along units along it, thick by long, a
-- pill when it has a color, with a border when it has one.
fn barrow f ref Frame, e Walk, axis int, across f32, along f32, thick f32, long f32, color u64, bordercolor u64, border f32, input bool = {
  let i = e.bar - 1
  let px = e.ox + float (if axis == 0 then across else along)
  let py = e.oy + float (if axis == 0 then along else across)
  let x = f32 px
  let y = f32 py
  let w = if axis == 0 then thick else long
  let h = if axis == 0 then long else thick
  let round = if color != 0 then thick / 2 else 0
  var n = scene.Node { id = nodes[i].n.id, kind = Box, parent = nodes[i].n.id, w = w, h = h, color = color, bordercolor = bordercolor, border = border }
  for c in 0..4 { n.radii[c] = round }
  var tr = TreeNode { cell = stamps[e.slot].cell, incarnation = stamps[e.slot].incarnation, region = e.region, x = x, y = y, depth = u32 e.depth, bar = u32 (axis + 1), node = n }
  let vis = clipwide e.k px py w h
  if vis.x1 > vis.x0 && vis.y1 > vis.y0 then {
    tr.visx = vis.x0
    tr.visy = vis.y0
    tr.visw = vis.x1 - vis.x0
    tr.vish = vis.y1 - vis.y0
  }
  push f.rows Placed { scrollx = e.scrollx, scrolly = e.scrolly, tree = tr, slot = e.slot, lifetime = nodes[i].lifetime, x = px, y = py, clip = e.drawclip, resource = -1, input = input, dim = e.dim }
}

-- ---- The frame ----

-- The tree for the inspector (docs/m6.md 6),
-- region the number place was given for the row, which a host makes the
-- record's tile.
type TreeNode = rec
  cell u32,
  region u32,
  x f32,
  y f32,
  visx f32,
  visy f32,
  visw f32,
  vish f32,
  depth u32,
  scrollx f32,
  scrolly f32,
  bar u32,
  node scene.Node,
  text arr 256 byte,
  incarnation u64

-- A retained node. x and y are its display origin in binary64 until
-- both box edges or the glyph placements have been added. For a glyph
-- packet they already include its row's common shift. The inspector's
-- binary32 position and hit geometry are in tree.
type Placed = rec
  tree TreeNode,
  slot int,
  lifetime u64,
  x float,
  y float,
  clip paint.Clip,
  resource i32,
  first u32,
  scrollx int,
  scrolly int,
  input bool,
  touch bool,
  quiet bool,
  dim bool,
  embed bool,
  fade f32

-- A group whose content a frame draws as one picture (docs/scene.md 3.5):
-- its rows, the group's own and those of what is in it,
-- first up to end; the clip its picture is drawn inside, the group's
-- parent's, and the clip of what is in it; how much of it the group's
-- opacity takes away; whether it is one because its rounded clip, or
-- that of the CELL node it is of, is inside two others (forced); and,
-- once the walk has left it, whether it has a picture (used) and the
-- picture's first pixel in the frame and its size in pixels. A direct
-- scope blends its single shadow without a picture. Otherwise a scope
-- the walk has left that has none is a forced one nothing shows in:
-- no row of it is drawn, and it cuts the pointer as its picture would
-- be cut (pick).
type Scope = rec
  first int,
  end int,
  outer paint.Clip,
  inner paint.Clip,
  fade f32,
  blend Blend,
  forced bool,
  used bool,
  direct bool,
  px int,
  py int,
  pw int,
  ph int

-- How many groups of a frame have a picture, and the bytes of their
-- pictures together, each counted as it is made: its sides up to a
-- multiple of TARGET_SIDE pixels, eight bytes a pixel. Two displays of
-- 2560 by 1600.
const TARGETS int = 8

const TARGET_BYTES int = 67108864
const TARGET_SIDE int = 64

-- How many rounded clips a frame has for its groups. A CELL node's is
-- not among them: each scene is shown by one CELL node at most, and a
-- frame has a rounded clip for each, the first SCENES of its rounds,
-- so that no program's groups take a tile's corners from it.
const GROUP_ROUNDS int = 16

-- Frame id frozen: the scenes' nodes where their motions have them, in
-- the order they are drawn, each with its place, its clip and the
-- rounded clip it is inside; drawn rows of them are drawn, any after
-- are only for the inspector, and those from above on are the open
-- surfaces' (a host sets both). scale is the target's pixels to a unit,
-- and ux, uy how many units a pixel of the input's own is each way, by
-- which a point of it is found in this frame once it is shown, whatever
-- the scale is by then. It has
-- room for a row of every node of every scene and, past those, for the
-- bars' rows (placebars): three an axis, two axes, of BARS groups, 48.
-- rounds are the fractional clips for picking, drawrounds their snapped
-- edges for painting, the CELL nodes' and then the groups',
-- roundn of them up to the last one taken. scopes has room for every
-- group or CELL node the walk can be inside at once, DEPTH_MAX of the
-- display owner's scene and DEPTH_MAX of one it shows, and for those
-- it has left that stay: the TARGETS that have a picture, and each
-- rounded clip inside two others in which nothing shows, which is one
-- of the frame's 23 rounded clips. Besides up to 8 direct blends a frame needs at most 91
-- (tests.scene_scopes, crowded): a home shows six scenes, so 22 of
-- the clips can be taken; the two around such a clip are of them;
-- and the walk is inside 64 scopes only through a CELL node that is
-- one more of them. So 19 stay beside the 64 and the 8 pictures. ticks
-- and period are the scenes' clock when the rows were placed, which
-- an effect is drawn at: a frame drawn again after a later one was
-- placed is the pixels it was. backdrops is how many of its rows are
-- boxes of a backdrop paint with a blur, shown or not: a frame with
-- none and no top-level blend is drawn straight onto its target (draw).
type Frame = rec
  id int,
  rows buffer 28720 Placed,
  drawn int,
  above int,
  scale f32,
  ux f32,
  uy f32,
  rounds arr 23 paint.Round,
  drawrounds arr 23 paint.Round,
  roundn int,
  cellrounds int,
  grouprounds int,
  scopes arr 103 Scope,
  scopen int,
  targetbytes int,
  ticks arr 7 float,
  period u64,
  backdrops int

-- Frame f begun as frame id, no rows in it and no motion counted yet.
fn open f ref Frame, id int, scale f32, ux f32, uy f32 = {
  f.id = id
  f.scale = scale
  f.ux = ux
  f.uy = uy
  f.roundn = 0
  f.cellrounds = 0
  f.grouprounds = 0
  for c in 0..SCENES { f.rounds[c] = paint.Round { } }
  f.scopen = 0
  f.targetbytes = 0
  f.backdrops = 0
  f.above = 0
  ndeferred = 0
  trim f.rows
  stillmoving = 0
  effects = 0
  for axis in 0..2 {
    let b = ref stretch[axis].band
    if let _ = b.released then {
      elastic.advance b (monotime ())
      if b.shift != 0 then stillmoving = stillmoving + 1
    }
  }
}

-- Which CELL node shows each scene, by the scene shown: the scene the
-- node is in and its id, 0 for none. A host fills it.
type Mount = rec scene int, node u16

global mounts arr 7 Mount = arr 7 Mount

-- What each scene's rows are stamped with, the cell and incarnation
-- that put them, and the scene's generation, which tells sync a scene
-- that is another since its textures were made. A host fills it.
type Stamp = rec cell u32, incarnation u64, gen int

global stamps arr 7 Stamp = arr 7 Stamp

-- The scene the CELL node id of scene k shows, -1 for none.
fn mounted k int, id u32 -> int = {
  for s in 0..SCENES {
    if mounts[s].node != 0 && mounts[s].scene == k && u32 mounts[s].node == id then return s
  }
  -1
}

-- A node to visit and what its parent gives it: its origin, scroll
-- included, its fractional clip k and snapped drawclip, whether an
-- ancestor asked for input and whether
-- one takes it quietly, its depth,
-- and the scene whose node it is: the one placed or, under a CELL node,
-- the scene it shows, dimmed when the node asks.
type Walk = rec
  id u16,
  ox float,
  oy float,
  k paint.Clip,
  drawclip paint.Clip,
  scrollx int,
  scrolly int,
  input bool,
  touch bool,
  quiet bool,
  depth int,
  slot int,
  dim bool,
  bar int,
  close int,
  region u32

-- The walks' stack: a node's next sibling, its first child and, for a
-- scroll group whose bars show, the bars to place after what is in it
-- (bar is one more than its index) and, for a group that may need a
-- picture, the entry that ends its scope after those (close is one more
-- than the scope's index), per level: a sibling and a scope's end for
-- each of the 2 * DEPTH_MAX levels the walk can be inside, the display
-- owner's scene and one it shows, the bars of BARS groups, and a child.
global walks arr 144 Walk = arr 144 Walk

-- Scene k into frame f's rows after those placed, from the origin of
-- clip, which is what is visible of it, each row's tree record in
-- region; under a CELL node, the scene it shows, a level deeper, as the
-- frame draws it. The frame's clock is the scenes' as it is now: every
-- scene of a frame is advanced before the first is placed.
fn place f ref Frame, k int, clip paint.Clip, region u32 = {
  f.ticks = now
  f.period = period
  walks[0] = Walk { id = roots[k], ox = float clip.x0, oy = float clip.y0, k = clip, drawclip = snapclip clip f.scale, slot = k }
  walk f region
}

-- A surface the walk met, to be placed after everything else (above):
-- the walk as it stood at the surface's node, and its rows' region.
type Deferred = rec met Walk, region u32

-- The surfaces the walks of this frame met and above has not placed
-- yet. One chain is open at a time (endothers), in one scene, so they
-- are a scene's at most.
global deferred arr 4 Deferred = arr 4 Deferred

global ndeferred int = 0

-- Where a surface that asks for v, size long, is along an axis of the
-- display from lo to hi: there, or as near as leaves it SURFACE_EDGE
-- inside each end, the near end first when it is longer than that.
fn kept v float, size f32, lo f32, hi f32 -> float = {
  var p = v
  if p + float size > float hi - float SURFACE_EDGE then p = float hi - float SURFACE_EDGE - float size
  if p < float lo + float SURFACE_EDGE then p = float lo + float SURFACE_EDGE
  p
}

-- The surfaces the frame's walks met since the last call, placed after
-- every row there is, so over them: each from its place in its parent,
-- kept on the display (kept), its own row the rectangle it asked to
-- have kept, then its children, which the display alone clips. The
-- surface's own row takes the pointer over that rectangle, as a node
-- that asks for input does, behind its children that ask. One that a
-- surface holds is placed after it, over it.
fn above f ref Frame, display paint.Clip = {
  let drawclip = snapclip display f.scale
  var d = 0
  while d < ndeferred {
    let e = deferred[d].met
    let region = deferred[d].region
    d = d + 1
    let i = node e.slot (u32 e.id)
    let w = nodes[i].cur[2]
    let h = nodes[i].cur[3]
    let px = kept (e.ox + float nodes[i].cur[0]) w display.x0 display.x1
    let py = kept (e.oy + float nodes[i].cur[1]) h display.y0 display.y1
    let x = f32 px
    let y = f32 py
    var tr = TreeNode { cell = stamps[e.slot].cell, incarnation = stamps[e.slot].incarnation, region = region, x = x, y = y, depth = u32 e.depth, node = nodes[i].n }
    if nodes[i].moving then tr.node = shown i
    let vis = paint.clipto display x y w h
    if vis.x1 > vis.x0 && vis.y1 > vis.y0 then {
      tr.visx = vis.x0
      tr.visy = vis.y0
      tr.visw = vis.x1 - vis.x0
      tr.vish = vis.y1 - vis.y0
    }
    push f.rows Placed { tree = tr, slot = e.slot, lifetime = nodes[i].lifetime, x = px, y = py, clip = drawclip, resource = -1, input = true, dim = e.dim }
    walks[0] = Walk { id = nodes[i].firstchild, ox = px, oy = py, k = display, drawclip = drawclip, depth = e.depth + 1, slot = e.slot, dim = e.dim }
    walk f region
  }
  ndeferred = 0
}

-- The walk from walks[0] into frame f's rows, each row's tree record in
-- region. A surface is left for above, with what is under it, and an
-- ended one is left out.
-- The entry may have been reused by the time this snapshot is drawn again.
fn walk f ref Frame, region u32 = {
  var sp = 1
  while sp != 0 {
    sp = sp - 1
    let e = walks[sp]
    if e.bar != 0 then {
      placebars f e
      continue
    }
    if e.close != 0 then {
      closescope f (e.close - 1)
      continue
    }
    if e.id == 0 then continue
    let i = node e.slot (u32 e.id)
    if nodes[i].n.kind == Surface then {
      var next = e
      next.id = nodes[i].nextsibling
      walks[sp] = next
      sp = sp + 1
      if !nodes[i].ended && ndeferred < deferred.len then {
        deferred[ndeferred] = Deferred { e, region }
        ndeferred = ndeferred + 1
      }
      continue
    }
    let px = e.ox + float nodes[i].cur[0]
    let py = e.oy + float nodes[i].cur[1]
    let x = f32 px
    let y = f32 py
    let w = nodes[i].cur[2]
    let h = nodes[i].cur[3]
    var tr = TreeNode { cell = stamps[e.slot].cell, incarnation = stamps[e.slot].incarnation, region = region, x = x, y = y, depth = u32 e.depth, scrollx = nodes[i].cur[SX], scrolly = nodes[i].cur[SY], node = nodes[i].n }
    if nodes[i].n.flags & NODE_SCROLL != 0 then {
      if stretch[0].lifetime == nodes[i].lifetime then tr.scrolly = tr.scrolly + stretch[0].band.shift
      if stretch[1].lifetime == nodes[i].lifetime then tr.scrollx = tr.scrollx + stretch[1].band.shift
    }
    if nodes[i].moving || nodes[i].styled then tr.node = shown i
    let vis = clipwide e.k px py w h
    if vis.x1 > vis.x0 && vis.y1 > vis.y0 then {
      tr.visx = vis.x0
      tr.visy = vis.y0
      tr.visw = vis.x1 - vis.x0
      tr.vish = vis.y1 - vis.y0
    }
    for t in 0..int nodes[i].n.textsize { tr.text[t] = nodes[i].text[t] }
    let mount = nodes[i].n.kind == Cell && mounted e.slot (u32 e.id) >= 0
    let scroll = tr.node.flags & NODE_SCROLL != 0
    let sx = if scroll && tr.node.contentw > tr.node.w then f.rows.len + 1 else e.scrollx
    let sy = if scroll && tr.node.contenth > tr.node.h then f.rows.len + 1 else e.scrolly
    var gx = px
    var gy = py
    if tr.node.kind == GlyphRun then {
      let dx, dy = rowshift e i f.scale
      let ax, ay = glyphplace px py dx dy f.scale
      gx = ax
      gy = ay
    }
    let ri = int nodes[i].resource - 1
    let first = if tr.node.kind == Outline then load u32 metadata[ri][0..8192] (int tr.node.rowfirst * 4) else u32 0
    push f.rows Placed { first = first, scrollx = sx, scrolly = sy, tree = tr, slot = e.slot, lifetime = nodes[i].lifetime, x = gx, y = gy, clip = e.drawclip, resource = i32 ri, input = e.input || nodes[i].n.flags & NODE_INPUT != 0, touch = e.touch || nodes[i].n.flags & NODE_TOUCH != 0, quiet = e.quiet || nodes[i].n.flags & NODE_QUIET != 0, dim = e.dim, embed = mount }
    if tr.node.kind == Box && tr.node.paint == BackdropPaint && tr.node.source[0] > 0 then f.backdrops = f.backdrops + 1
    var next = e
    next.id = nodes[i].nextsibling
    walks[sp] = next
    sp = sp + 1
    if nodes[i].n.kind == Group then {
      var cl = e.k
      let clips = w != 0 && h != 0
      var dc = e.drawclip
      let p = snapedges px py w h f.scale
      if clips then {
        cl = clipwide cl px py w h
        dc = paint.cut dc p f.scale 0
      }
      var radii = tr.node.radii
      let most = paint.low w h / 2
      for c in 0..4 { if radii[c] > most then radii[c] = most }
      let rounded = clips && (radii[0] != 0 || radii[1] != 0 || radii[2] != 0 || radii[3] != 0) && cl.x1 > cl.x0 && cl.y1 > cl.y0
      var own = 0
      if rounded && f.grouprounds < GROUP_ROUNDS then {
        f.grouprounds = f.grouprounds + 1
        own = SCENES + f.grouprounds
        f.rounds[own - 1] = paint.Round { x, y, f32 (px + float w), f32 (py + float h), radii }
        f.drawrounds[own - 1] = paint.Round { p.left / f.scale, p.top / f.scale, p.right / f.scale, p.bottom / f.scale, tr.node.radii }
        f.roundn = own
      } else if rounded then unserved 1 "a group's rounded clip"
      let gone = if tr.node.flags & NODE_OPACITY != 0 then f32 (1.0 - unhalf (clampalpha tr.node.color >> 48)) else 0
      let third = own != 0 && e.k.round >= 256
      let room = f.scopen < f.scopes.len
      let picture = gone > 0 || third || tr.node.blend != Normal
      if picture && !room then unserved 4 "a group's scope"
      if own != 0 && (room || !third) then cl.round = roundsof e.k.round own
      dc.round = cl.round
      f.rows[f.rows.len - 1].clip.round = cl.round
      if picture && room then {
        f.scopes[f.scopen] = Scope { first = f.rows.len - 1, outer = e.drawclip, inner = dc, fade = gone, blend = tr.node.blend, forced = third }
        f.scopen = f.scopen + 1
        walks[sp] = Walk { close = f.scopen }
        sp = sp + 1
      }
      if scroll && barof i >= 0 then {
        walks[sp] = Walk { bar = i + 1, ox = px, oy = py, k = cl, drawclip = dc, scrollx = sx, scrolly = sy, depth = e.depth + 1, slot = e.slot, dim = e.dim, region = region }
        sp = sp + 1
      }
      walks[sp] = Walk { scrollx = sx, scrolly = sy, id = nodes[i].firstchild, ox = px + float tr.scrollx, oy = py + float tr.scrolly, k = cl, drawclip = dc, depth = e.depth + 1, slot = e.slot, input = e.input || nodes[i].n.flags & NODE_INPUT != 0, touch = e.touch || nodes[i].n.flags & NODE_TOUCH != 0, quiet = e.quiet || nodes[i].n.flags & NODE_QUIET != 0, dim = e.dim }
      sp = sp + 1
    }
    if nodes[i].n.kind == Cell then {
      let s = mounted e.slot (u32 e.id)
      if s >= 0 then {
        var cl = clipwide e.k px py w h
        let p = snapedges px py w h f.scale
        var dc = paint.cut e.drawclip p f.scale 0
        var radii = tr.node.radii
        let most = paint.low w h / 2
        for c in 0..4 { if radii[c] > most then radii[c] = most }
        let rounded = radii[0] != 0 || radii[1] != 0 || radii[2] != 0 || radii[3] != 0
        var third = false
        if rounded && f.cellrounds < SCENES then {
          f.cellrounds = f.cellrounds + 1
          f.rounds[f.cellrounds - 1] = paint.Round { x, y, f32 (px + float w), f32 (py + float h), radii }
          f.drawrounds[f.cellrounds - 1] = paint.Round { p.left / f.scale, p.top / f.scale, p.right / f.scale, p.bottom / f.scale, tr.node.radii }
          if f.roundn < f.cellrounds then f.roundn = f.cellrounds
          third = e.k.round >= 256
          cl.round = roundsof e.k.round f.cellrounds
          dc.round = cl.round
          f.rows[f.rows.len - 1].clip.round = cl.round
        } else if rounded then unserved 2 "a CELL node's rounded clip"
        if third && f.scopen < f.scopes.len then {
          f.scopes[f.scopen] = Scope { first = f.rows.len - 1, outer = e.drawclip, inner = dc, forced = true }
          f.scopen = f.scopen + 1
          walks[sp] = Walk { close = f.scopen }
          sp = sp + 1
        } else if third then unserved 4 "a CELL node's scope"
        walks[sp] = Walk { id = roots[s], ox = px, oy = py, k = cl, drawclip = dc, depth = e.depth + 1, slot = s, dim = e.dim || nodes[i].n.flags & NODE_DIM != 0 }
        sp = sp + 1
      }
    }
  }
}

-- The clips of what is inside rounded clip own, itself inside those
-- round names (std.paint.Clip): both for one, and own alone for two,
-- when a scope draws what is inside own as a picture inside those two.
fn roundsof round int, own int -> int = if round != 0 && round < 256 then own + round * 256 else own

-- What a frame could not give a group or a CELL node, each kind of
-- lack said once in the compositor's life (kind is its bit): a rounded
-- clip past GROUP_ROUNDS, for which the group is drawn with a square
-- clip, or a picture past TARGETS or TARGET_BYTES, for which its
-- opacity is put on each thing in it, and one whose rounded clip is
-- inside two others is cut by those two and not by its own corners
-- (closescope). And a scope's record past the frame's. By the count
-- of its records no frame is short of one (Frame). The walk asks all
-- the same, so that a count that was wrong would draw such a group
-- with neither its opacity nor its own corners and say so, and write
-- past no record.
global lacked u32 = 0

fn unserved kind u32, what str = {
  if lacked & kind == 0 then print "scene: a frame has no room for " what ": drawn without\n"
  lacked = lacked | kind
}

-- How many draws the canvas of row r has now, its texture's picture
-- being one: none when its node is that canvas no more. A frame is placed for the lists its canvases
-- have then, and drawn with the ones they have when it is drawn. They
-- are the same but for a frame drawn again after a list came, which
-- is a picture of a display that sleeps (sys.desktop): its canvas has
-- the new draws with what the placing made of the old, whether a group
-- over it is one picture and how far that reaches. **Debt.**
fn drawsof r ref Placed -> int = {
  let i = node r.slot r.tree.node.id
  if nodes[i].used && nodes[i].lifetime == r.lifetime && nodes[i].n.kind == Canvas then nodes[i].listn + (if nodes[i].texture != 0 then 1 else 0) else 0
}

-- The texture the canvas of row r shows now, one of showing from 1: 0
-- when it has none or its node is that canvas no more.
fn shownof r ref Placed -> int = {
  let i = node r.slot r.tree.node.id
  if nodes[i].used && nodes[i].lifetime == r.lifetime && nodes[i].n.kind == Canvas then nodes[i].texture else 0
}

-- What row r of a frame draws, as a rectangle in units inside its clip:
-- one with nothing in it for a row that draws nothing. A shadow reaches
-- past its box, and a canvas draws inside its own. A fractional outline
-- may cover part of either edge pixel. A box of a backdrop
-- paint with a blur draws whatever its color is.
fn drawnof r ref Placed, f ref Frame -> paint.Clip = {
  let scale = f.scale
  let n = ref r.tree.node
  if n.kind == Group || n.kind == Cell || n.kind == Surface || n.kind == Canvas && drawsof r == 0 then return paint.Clip { }
  if n.kind == GlyphRun then return clipwide r.clip r.x r.y n.w n.h
  if n.kind == Canvas then return paint.cut r.clip (snapedges r.x r.y n.w n.h scale) scale 0
  if n.kind == Outline then {
    if clampalpha n.color >> 48 == 0 || n.w * scale < paint.SPECK || n.h * scale < paint.SPECK then return paint.Clip { }
    let x = float (f32 r.x)
    let y = float (f32 r.y)
    let s = float scale
    let p = paint.Edges { f32 (under (x * s)), f32 (under (y * s)), f32 (-under (-(x + float n.w) * s)), f32 (-under (-(y + float n.h) * s)) }
    return paint.cut r.clip p scale 0
  }
  if n.kind != Box then return paint.Clip { }
  let filled = n.paint == ImagePaint || n.paint == BackdropPaint && n.source[0] > 0
  if !filled && clampalpha n.color >> 48 == 0 && (n.blur > 0 || n.border <= 0 || clampalpha n.bordercolor >> 48 == 0) then return paint.Clip { }
  let m = if n.blur > 0 then paint.REACH * n.blur + 1 / scale else 0
  let p = boxedges r.tree.node r.x r.y scale
  if p.right <= p.left || p.bottom <= p.top then return paint.Clip { }
  paint.cut r.clip p scale m
}

-- Whether row r of a frame is a box that reads what the frame has
-- under it (std.scene.BackdropPaint) and shows: a backdrop
-- paint with a blur, not faded to nothing, some of it inside its clip.
fn reads r ref Placed, f ref Frame -> bool = {
  let n = ref r.tree.node
  if n.kind != Box || n.paint != BackdropPaint || !(n.source[0] > 0) || r.fade >= 1 then return false
  let d = drawnof r f
  d.x0 < d.x1 && d.y0 < d.y1
}

-- A top-level blend or backdrop blur needs a readable destination.
-- Skip each picture's contents. Nested blends read that picture.
fn reading f ref Frame -> bool = {
  if f.backdrops == 0 then {
    var blend = false
    for q in 0..f.scopen { if f.scopes[q].blend != Normal then blend = true }
    if !blend then return false
  }
  var t = 0
  var j = 0
  while j < f.drawn {
    if t < f.scopen && f.scopes[t].first == j then {
      if (f.scopes[t].used || f.scopes[t].direct) && f.scopes[t].blend != Normal then return true
      j = f.scopes[t].end
      while t < f.scopen && f.scopes[t].first < j { t = t + 1 }
      continue
    }
    if reads (ref f.rows[j]) f then return true
    j = j + 1
  }
  false
}

-- How much is taken away by a and then by b.
fn fades a f32, b f32 -> f32 = 1 - (1 - a) * (1 - b)

-- A visible blend needs the entire group as its source.
-- The walk has left the group of scope s of frame f: what the rows in
-- it draw says whether the group needs a picture. One whose rounded
-- clip is inside two others does. One with an opacity does when two of
-- the things in it overlap, a group in it that has a picture being one
-- thing, or when it holds more than 64 things, taken to overlap, and
-- not when its opacity is 0, or that of a group around it whose scope
-- is still open (hidden: one the walk has not left has no end yet),
-- which shows nothing. A row or a picture that a group at opacity 0
-- in it left nothing of is none of the things. The scope of a rounded
-- clip inside two others in which nothing shows, for having no thing
-- or no opacity, its own or that of a group around it, stays a scope
-- and has no picture: it is what cuts the pointer by the group's
-- corners (pick), it is at no opacity, so none of the things of a
-- group around it, and its rows are not drawn (draw). Else the
-- opacity is put on each row in it, and on the picture of each such
-- group, and it is a scope no more. So is a scope whose picture would
-- be no pixel wide or high: the bounds are not empty in units, and at
-- a scale that is no power of two their two edges can round to one
-- pixel's. A scope the frame has no picture for is drawn so too, and
-- the log says so; when the frame has none left at all, the rows are
-- read only as far as says that.
-- A scope that ends without a picture and was one for its rounded clip
-- leaves its rows no clip the frame cannot draw: they are cut by the
-- two clips its picture would have been drawn inside and not by the
-- group's own, and so is the picture of a group in it. A CELL node in
-- it, or whose scope it is, and the rows of the scene the node shows
-- keep that node's clip, with the nearer of the two: what a program
-- draws is inside its CELL node's corners whatever the frame is short
-- of.
-- A scope in which a box reads what the frame has under it (reads)
-- has no picture either: on one the box would read the picture and not
-- the frame. Its opacity is put on each row in it, that box's too, and
-- one that was a scope for its rounded clip is cut as one the frame
-- has no picture for, which the log says.
-- A lone hard shadow is its own blend source. Limit these extra
-- destination copies to TARGETS, each no larger than a picture.
fn closescope f ref Frame, s int = {
  var sc = f.scopes[s]
  sc.end = f.rows.len
  var used = 0
  var direct = 0
  var hidden = false
  for q in 0..f.scopen {
    if f.scopes[q].used then used = used + 1
    if f.scopes[q].direct then direct = direct + 1
    if q < s && f.scopes[q].end == 0 && f.scopes[q].fade >= 1 then hidden = true
  }
  var rects = arr 64 paint.Clip
  var n = 0
  var overlap = false
  var glass = false
  var b = paint.Clip { }
  var t = s + 1
  var j = sc.first
  while j < sc.end && !(used == TARGETS && n != 0 && (sc.forced || sc.blend != Normal || overlap)) {
    var d = paint.Clip { }
    var gone = f32 0
    var many = false
    if t < f.scopen && f.scopes[t].first == j then {
      let held = f.scopes[t]
      d = paint.Clip { f32 held.px / f.scale, f32 held.py / f.scale, f32 (held.px + held.pw) / f.scale, f32 (held.py + held.ph) / f.scale, 0 }
      gone = held.fade
      j = held.end
      while t < f.scopen && f.scopes[t].first < j { t = t + 1 }
    } else {
      d = drawnof (ref f.rows[j]) f
      gone = f.rows[j].fade
      many = f.rows[j].tree.node.kind == Canvas && drawsof (ref f.rows[j]) > 1
      if f.backdrops != 0 && reads (ref f.rows[j]) f then glass = true
      j = j + 1
    }
    if d.x1 <= d.x0 || d.y1 <= d.y0 || gone >= 1 then continue
    if many then overlap = true
    b = if n == 0 then d else paint.Clip { paint.low b.x0 d.x0, paint.low b.y0 d.y0, paint.high b.x1 d.x1, paint.high b.y1 d.y1, 0 }
    if !overlap then for q in 0..n {
      if d.x0 < rects[q].x1 && rects[q].x0 < d.x1 && d.y0 < rects[q].y1 && rects[q].y0 < d.y1 then overlap = true
    }
    if n < 64 then rects[n] = d else overlap = true
    n = n + 1
  }
  b = paint.clipto sc.inner b.x0 b.y0 (b.x1 - b.x0) (b.y1 - b.y0)
  let shows = n != 0 && sc.fade < 1 && !hidden
  if sc.forced && !shows then {
    sc.fade = 1
    f.scopes[s] = sc
    return
  }
  var pictured = shows && b.x1 > b.x0 && b.y1 > b.y0 && (sc.forced || sc.blend != Normal || overlap) && !glass
  if shows && sc.blend != Normal && glass then unserved 64 "blending a group containing a backdrop blur"
  if shows && sc.forced && glass then unserved 16 "the corners of a group inside two rounded clips that a backdrop is in"
  if pictured then {
    sc.px = under (float (b.x0 * f.scale))
    sc.py = under (float (b.y0 * f.scale))
    sc.pw = -under (-float (b.x1 * f.scale)) - sc.px
    sc.ph = -under (-float (b.y1 * f.scale)) - sc.py
    pictured = sc.pw > 0 && sc.ph > 0
  }
  if pictured then {
    let bytes = side sc.pw * side sc.ph * 8
    if sc.blend != Normal && !sc.forced && sc.end == sc.first + 2 && direct < TARGETS && bytes <= TARGET_BYTES then {
      let child = ref f.rows[sc.first + 1].tree.node
      if child.flags & NODE_PIXEL_SHADOW != 0 && child.blur == 0 then {
        sc.direct = true
        f.scopes[s] = sc
        return
      }
    }
    if used < TARGETS && f.targetbytes + bytes <= TARGET_BYTES then {
      f.targetbytes = f.targetbytes + bytes
      sc.used = true
      f.scopes[s] = sc
      return
    }
    unserved 8 "a group's picture"
  }
  let home = f.rows[sc.first].slot
  var shown = 0
  t = s + 1
  j = sc.first
  while j < sc.end && (sc.fade > 0 || sc.forced) {
    if f.rows[j].embed then shown = if f.rows[j].clip.round % 256 <= SCENES then f.rows[j].clip.round % 256 else 0
    let apart = (f.rows[j].embed || f.rows[j].slot != home) && shown != 0
    let round = if !sc.forced then -1 else if apart then shown + sc.outer.round % 256 * 256 else sc.outer.round
    if t < f.scopen && f.scopes[t].first == j then {
      f.scopes[t].fade = fades f.scopes[t].fade sc.fade
      if round >= 0 then {
        f.scopes[t].outer.round = round
        if f.scopes[t].direct then f.rows[j + 1].clip.round = round
      }
      j = f.scopes[t].end
      while t < f.scopen && f.scopes[t].first < j { t = t + 1 }
    } else {
      f.rows[j].fade = fades f.rows[j].fade sc.fade
      if round >= 0 then f.rows[j].clip.round = round
      j = j + 1
    }
  }
  for q in s + 1..f.scopen { f.scopes[q - 1] = f.scopes[q] }
  f.scopen = f.scopen - 1
}

-- The whole number that is v or the next under it.
fn under v float -> int = {
  let t = int v
  if float t > v then t - 1 else t
}

-- A picture's side for p pixels: up to a multiple of TARGET_SIDE, so
-- that a group whose size moves has a new picture every so often and
-- not every frame.
fn side p int -> int = (p + TARGET_SIDE - 1) / TARGET_SIDE * TARGET_SIDE

-- The pictures of the frame being drawn: the texture of each scope that
-- has one, by the scope's place among the frame's that have (targetof),
-- and its sides.
type Target = rec t paint.Texture, w int, h int

global targets arr 8 Target = arr 8 Target

-- An optional replacement draw for the rows just before a retained
-- layer. Its shader can read the stationary picture under those rows.
type Overlay = rec
  first int,
  pipe wgpu.RenderPipeline,
  clip paint.Clip,
  box paint.Box,
  params paint.Instance

-- A fully clipped range that fits in one image. Draw it to a texture
-- on the first pass and insert it at the same depth on the root pass.
-- When split is positive, keep rows [0, split) as a separate picture
-- behind it. The caller validates the two images independently. seedx
-- records where the foreground was painted, including any clipped edge.
type Layer = rec
  id int,
  start int,
  end int,
  x f32,
  y f32,
  w int,
  h int,
  reuse bool,
  split int,
  sw int,
  sh int,
  base bool,
  seedx f32,
  overlay Overlay

global stationary Target
global retained Target
global layer Layer

fn preparelayer g ref wgpu.Gpu, next Layer = {
  layer = next
  if stationary.w != 0 && (stationary.w != layer.sw || stationary.h != layer.sh) then {
    paint.release g stationary.t
    stationary = Target { }
  }
  if layer.split > 0 && stationary.w == 0 then stationary = Target { paint.target g (u32 layer.sw) (u32 layer.sh), layer.sw, layer.sh }
  let cached = layer.end > layer.start
  if (cached || layer.split > 0) && paint.renderer.copypatch.id == 0 then paint.renderer.copypatch = paint.pipeline g "" "copyPatch"
  if retained.w != 0 && (!cached || retained.w != layer.w || retained.h != layer.h) then {
    paint.release g retained.t
    retained = Target { }
  }
  if cached && retained.w == 0 then retained = Target { paint.target g (u32 layer.w) (u32 layer.h), layer.w, layer.h }
}

fn drawlayer = {
  let b = paint.Box { x = layer.x, y = layer.y, w = f32 layer.w, h = f32 layer.h }
  let k = paint.Clip { b.x, b.y, b.x + b.w, b.y + b.h, 0 }
  paint.fade 0
  if paint.quad k b { kind = u32 paint.ImageQuad, srcx = -b.x, srcy = -b.y } retained.t.group then paint.batch.pipes[paint.batch.count - 1] = paint.renderer.copypatch
}

-- How many boxes of a frame are drawn from what is under them: each is
-- a part of the frame drawn and three passes for its picture, or
-- four.
const BACKDROPS int = 8

-- A color with gone of its alpha taken away.
fn faded color u64, gone f32 -> u64 = if gone == 0 then color else color & 0x0000FFFFFFFFFFFF | tohalf (unhalf (color >> 48) * float (1 - gone)) << 48

-- ---- The hit test (docs/m5.md 4) ----

-- Include selectable groups among the pointer targets of a selection press.
const PICK_SELECT int = -2

-- The row of frame f a pick at x, y finds, -1 for none: with axis -1 the
-- topmost row that takes input, else the scroll group a wheel on that
-- axis moves, 0 for y.
-- Prefer the deepest eligible group within the layer. Reverse order breaks ties.
-- A layer is a scene's rows, and for a wheel on a surface that
-- surface's alone: a surface's rows begin with its own, and the walk
-- ends under that one. A group of its program's tile under the surface,
-- or of the surface it hangs from, is not what the wheel is over.
-- A row inside a rounded clip is not at a point the clip's corners cut
-- off, and neither is the group or the CELL node whose clip it is:
-- there a pick finds what the scene has behind the node. A row names
-- two such clips at most: those a third is inside are the clips its
-- group's picture is drawn inside (Scope), and cut the row as they cut
-- the picture, or would the picture of a group nothing shows in; a
-- group that is a scope no more left its rows those two in place of
-- its own (closescope).
-- The rows of a surface that is open no more, ended or deleted since
-- the frame was made, are nothing's: an ended surface takes nothing,
-- from when it is ended and not from the frame without it. A frame
-- whose above nobody set has no surfaces' rows, whatever it says. A tile's
-- row pays one comparison for the surfaces' rules: the walk is what a
-- pointer's move costs (docs/measurements/ui-menus.md).
fn pick f ref Frame, x f32, y f32, axis int -> int = {
  var best = -1
  var layer = -1
  let above = f.above
  var head = f.drawn
  var gone = false
  var j = f.drawn
  while j > 0 {
    j = j - 1
    if j + 1 >= above then {
      if layer >= 0 && f.rows[j + 1].tree.node.kind == Surface then break
      if j >= above && j < head then {
        head = j
        while head > above && f.rows[head].tree.node.kind != Surface { head = head - 1 }
        gone = f.rows[head].tree.node.kind == Surface && !openrow f.rows[head]
      }
      if j >= above && gone then continue
    }
    let row = ref f.rows[j]
    let t = ref row.tree
    if x < t.visx || y < t.visy || x >= t.visx + t.visw || y >= t.visy + t.vish then continue
    if !inrounds f row.clip.round x y then continue
    var cut = false
    for q in 0..f.scopen {
      if j >= f.scopes[q].first && j < f.scopes[q].end && !inrounds f f.scopes[q].outer.round x y then cut = true
    }
    if cut then continue
    if row.embed || layer >= 0 && row.slot != layer then break
    if axis < 0 then {
      if !row.input && !(axis == PICK_SELECT && t.node.kind == Group && t.node.flags & NODE_SELECTABLE != 0) then continue
      best = j
      break
    }
    let scroll = if axis == 0 then row.scrolly else row.scrollx
    if row.input || scroll != 0 then layer = row.slot
    if scroll != 0 && (best < 0 || f.rows[scroll - 1].tree.depth > f.rows[best].tree.depth) then best = scroll - 1
  }
  best
}

-- Whether the point x, y is inside the rounded clips of frame f that
-- round names (std.paint.Clip), none, one or two.
fn inrounds f ref Frame, round int, x f32, y f32 -> bool = {
  if round % 256 != 0 && !inround f.rounds[round % 256 - 1] x y then return false
  round < 256 || inround f.rounds[round / 256 - 1] x y
}

-- The rounded clips round names less those outer names, either of
-- the one being either of the other: what cuts a row drawn onto the
-- picture of a group whose picture is then drawn inside outer's clips,
-- so that no clip cuts a thing twice. A group that lost its picture
-- gives the pictures in it other clips to be drawn inside than their
-- rows were placed for (closescope), of which a CELL node's is one the
-- rows name too.
fn roundsin round int, outer int -> int = {
  let a = outer % 256
  let b = outer / 256
  let low = if round % 256 == a || round % 256 == b then 0 else round % 256
  let high = if round / 256 == a || round / 256 == b then 0 else round / 256
  if low == 0 then high else low + high * 256
}

-- Whether the point x, y is inside a rounded clip: inside its rectangle
-- and not in what a corner cuts off.
-- Unequal radii can carry a shoulder past the side's midpoint.
fn inround c paint.Round, x f32, y f32 -> bool = {
  if x < c.x0 || y < c.y0 || x >= c.x1 || y >= c.y1 then return false
  for i in 0..4 {
    let r = c.radii[i]
    let dx = if i == 1 || i == 2 then c.x1 - x else x - c.x0
    let dy = if i >= 2 then c.y1 - y else y - c.y0
    if dx >= 1.308 * r || dy >= 1.308 * r then continue
    let inset = paint.cornerheight (float dx) (float r) (float (c.x1 - c.x0)) (float (c.y1 - c.y0)) (float c.radii[int (u32 i ^ 1)]) (float c.radii[3 - i])
    if float dy < inset then return false
  }
  true
}

-- ---- Drawing ----

-- A resource's texture; serial and gen say which resource it was made of
-- and which scene's object of it.
type Image = rec
  made bool,
  serial int,
  gen int,
  image paint.Texture

-- Textures follow the same slots as Objects. An outline belongs to
-- the entry serial alone, independent of scene generations.
global images arr 1344 Image = arr 1344 Image

-- An outstanding visible snapshot can still be captured after the next
-- submission. Retire a replaced texture when both snapshots have passed it.
global retired arr 1344 Image

type Bindings = arr 1344 wgpu.BindGroup

global groups arr 2 Bindings

-- The textures that show the clients' (showing), each made of the record
-- whose count is serial, and what a frame of either parity reads of
-- them, as of the resources' above.
type ShownImage = rec made bool, serial int, image paint.Texture

global shownimages arr 28 ShownImage = arr 28 ShownImage
global shownretired arr 28 ShownImage = arr 28 ShownImage

type ShownBindings = arr 28 wgpu.BindGroup

global showngroups arr 2 ShownBindings

-- The textures follow the resources: one whose resource is gone, is
-- another by now, or whose sender is gone or another scene in its slot
-- (stamps), is released; and a resource a scene sent is made a texture
-- from that scene's object of it, in objects. The frame next draws
-- reads them (draw). The textures that show the clients' own follow
-- the canvases the same way: one whose canvas shows it no more is
-- released a frame later, which ends its side of the share
-- (std.wgpu.shared), and one a record asked for is made.
fn sync g ref wgpu.Gpu, objects ref Objects, fonts ref paint.emoji.Fonts, next int = {
  syncfonts fonts objects
  for p in 0..RESOURCES * SCENES {
    let i = p / SCENES
    let k = p % SCENES
    if retired[p].made then {
      paint.release g retired[p].image
      retired[p] = Image { }
    }
    let shared = resources[i].r.kind == u32 OutlineResource
    let sent = resources[i].used && (if shared then k == 0 else resources[i].sent[k])
    if images[p].made && (!sent || resources[i].serial != images[p].serial || !shared && stamps[k].gen != images[p].gen) then {
      retired[p] = images[p]
      images[p] = Image { }
    }
    if sent && resources[i].r.kind != u32 ColorFontResource && !images[p].made then {
      if let o = objects[p] then {
        images[p] = Image { made = true, image = paint.picture g resources[i].r.w resources[i].r.h (if resources[i].r.format == FORMAT_RGBA16F then wgpu.FORMAT_RGBA16FLOAT else if resources[i].r.kind == u32 OutlineResource then wgpu.FORMAT_RGBA8UNORM else wgpu.FORMAT_RGBA8UNORM_SRGB) o.bytes[0..int resources[i].r.size] }
        if resources[i].r.format != FORMAT_RGBA16F && resources[i].r.kind != u32 OutlineResource then objects[p] = Some o
      }
      if !images[p].made then panic "scene: FAILED: a resource with no object to make its texture of\n"
      images[p].serial = resources[i].serial
      images[p].gen = stamps[k].gen
    }
    groups[next][p] = images[p].image.group
  }
  for p in 0..SCENES * TEXTURES {
    if shownretired[p].made then {
      paint.release g shownretired[p].image
      shownretired[p] = ShownImage { }
    }
    if shownimages[p].made && (!showing[p].used || showing[p].serial != shownimages[p].serial) then {
      shownretired[p] = shownimages[p]
      shownimages[p] = ShownImage { }
    }
    if showing[p].used && !shownimages[p].made then shownimages[p] = ShownImage { true, showing[p].serial, paint.shown g showing[p].name showing[p].id showing[p].gen showing[p].w showing[p].h }
    showngroups[next][p] = shownimages[p].image.group
  }
}

-- The colour fonts follow the resources: one whose resource is gone or
-- another by now is kept one frame more, for the frame before that may
-- still be drawn again, and a colour font a scene sent is taken from
-- that scene's object of it.
fn syncfonts fonts ref paint.emoji.Fonts, objects ref Objects = {
  for i in 0..RESOURCES {
    use paint.emoji
    fonts.retired[i] = None
    let r = ref resources[i]
    let present = r.used && r.r.kind == u32 ColorFontResource
    var reuse = false
    if let f = fonts.active[i] then {
      reuse = present && emoji.activefaces[i].serial == r.serial
      if reuse then fonts.active[i] = Some f else {
        emoji.retiredfaces[i] = emoji.activefaces[i]
        fonts.retired[i] = Some f
      }
    }
    if present && !reuse then {
      for k in 0..SCENES {
        if r.sent[k] then if let o = objects[i * SCENES + k] then {
          emoji.activefaces[i] = emoji.Font { r.r.hash, r.face, int r.r.size, r.serial }
          fonts.active[i] = Some o
          break
        }
      }
    }
  }
}

-- Find one large opaque interior early in the root pass. A window can
-- hide most of the wallpaper and its own shadow. Skip groups and leave
-- frames with backdrop sampling alone: a blur can read a hidden pixel
-- for a visible neighbour. Pointwise blends need only the visible part.
-- Stay clear of every corner shoulder and the antialiased edge.
fn occlusion f ref Frame, s paint.Screen, atrow int -> int, paint.Clip = {
  var hidden = paint.Clip { }
  if f.backdrops != 0 || s.scale != f.scale then return 0, hidden
  var last = 0
  var t = 0
  var j = atrow
  while t < f.scopen && f.scopes[t].first < j { t = t + 1 }
  let limit = if atrow == 0 then 128 else atrow + 1
  while j < f.drawn && j < limit {
    if t < f.scopen && f.scopes[t].first == j then {
      j = f.scopes[t].end
      while t < f.scopen && f.scopes[t].first < j { t = t + 1 }
      continue
    }
    let r = ref f.rows[j]
    let n = ref r.tree.node
    j = j + 1
    if n.kind != Box || n.paint != ColorPaint || n.blur != 0 || n.border != 0 || r.fade != 0 || r.clip.round != 0 || r.dim then continue
    if n.flags & (NODE_SELECTABLE | NODE_PIXEL_SHADOW) != 0 || clampalpha n.color >> 48 != 0x3C00 then continue
    var radius = f32 0
    for c in 0..4 { radius = paint.high radius n.radii[c] }
    let inset = 2 / s.scale + 1.31 * radius
    let k = paint.cut r.clip (snapedges r.x r.y n.w n.h f.scale) s.scale (-inset)
    if k.x0 < k.x1 && k.y0 < k.y1 && (k.x1 - k.x0) * (k.y1 - k.y0) * s.scale * s.scale > s.w * s.h / 4 then {
      last = j - 1
      hidden = k
    }
  }
  last, hidden
}

-- One pixel clear of antialiasing and outside the reach of all
-- rounded corners. Both clips can cut an otherwise solid interior.
fn interior f ref Frame, k paint.Clip, b paint.Box -> paint.Clip = {
  let scale = f.scale
  var radius = f32 0
  for j in 0..4 { radius = paint.high radius b.radii[j] }
  var p = paint.cut k (paint.edges b scale) scale (-(b.borderw + 1.31 * radius + 1 / scale))
  var clips = k.round
  while clips != 0 {
    let c = f.drawrounds[clips % 256 - 1]
    var r = f32 0
    for j in 0..4 { r = paint.high r c.radii[j] }
    let gap = 1.31 * r + 1 / scale
    p = paint.clipto p (c.x0 + gap) (c.y0 + gap) (c.x1 - c.x0 - 2 * gap) (c.y1 - c.y0 - 2 * gap)
    clips = clips / 256
  }
  p
}

fn drawpicture r ref Placed, f ref Frame, picture int, k paint.Clip, scale f32, dim u32 = {
  let group = showngroups[f.id % 2][picture - 1]
  if group.id == 0 then return
  let b = snapbox r.tree.node r.x r.y f.scale scale
  let src = paint.Source { 0, 0, f32 showing[picture - 1].w, f32 showing[picture - 1].h }
  if paint.renderer.canvaspixel.id != 0 && f.scale == 1 && scale == 1 && dim == 0 && b.w == src.w && b.h == src.h && paint.room 5 then {
    let p = interior f k b
    if p.x0 < p.x1 && p.y0 < p.y1 && (p.x1 - p.x0) * (p.y1 - p.y0) > 16384 then {
      if paint.quad p b { kind = u32 paint.ImageQuad } group then paint.batch.pipes[paint.batch.count - 1] = paint.renderer.canvaspixel
      for side in 0..4 { paint.image (paint.strip k p side) b src group paint.FLAG_PREMULTIPLIED }
      return
    }
  }
  paint.image k b src group (dim | paint.FLAG_PREMULTIPLIED)
}

fn boxparts n ref scene.Node, pass int, i int, coverrow int -> int = if pass < 0 && i < coverrow && n.kind == Box && (n.paint == ColorPaint || n.paint == ImagePaint) then 4 else 1

fn drawbox r ref Placed, f ref Frame, n scene.Node, k paint.Clip, b paint.Box, dim u32, parts int, hidden paint.Clip = {
  var pieces = parts
  var hole = hidden
  if parts == 1 && paint.renderer.interior.id != 0 && n.paint == ColorPaint && dim == 0 && b.blur == 0 && paint.batch.screen.scale == f.scale && b.w * b.h > 16384 && paint.room 5 then {
    let p = interior f k b
    if p.x0 < p.x1 && p.y0 < p.y1 && (p.x1 - p.x0) * (p.y1 - p.y0) > 16384 then {
      let fill = clampalpha n.color
      if fill >> 48 != 0 then paint.interior p b fill
      hole = p
      pieces = 4
    }
  }
  for side in 0..pieces {
    let clip = if pieces == 1 then k else paint.strip k hole side
    if n.paint == ImagePaint then paint.image clip b paint.Source { n.source[0], n.source[1], n.source[2], n.source[3] } groups[f.id % 2][int r.resource * SCENES + r.slot] dim else {
      paint.box clip b (clampalpha n.color) dim
    }
  }
}

-- Frame f's rows onto view, a target of screen s, back to front: a part
-- for as much of them as the buffer holds, from the textures sync made
-- for frame f.id. It returns before the last part, so that the caller
-- draws what it adds over the rows and then calls std.paint.part.
-- A group that has a picture (Scope) is drawn first, the rows in it
-- onto its target, a group inside another before that one, and where
-- its first row comes its picture is drawn in their place, less what
-- its opacity takes away. What is drawn onto a target is not cut by
-- the rounded clips its picture is then drawn inside (roundsin). The
-- only scope drawn without a picture is a direct blend (closescope).
-- A target a frame has no scope for is given back.
-- A row draws its node at the row's place. A canvas's row draws the
-- draws of its list instead, one a turn, from the canvas's origin and
-- inside its rectangle, each by the lines a node of that kind is
-- drawn by, and is left when its list is through. The list is read
-- here and is no part of the frame: a frame drawn after its canvas
-- was given another list shows that one, and one drawn after its
-- canvas went shows nothing for it (drawsof).
-- A box or a glyph run of an effect paint is drawn by its entry's
-- pipeline (std.fx), with what the entry's packer makes of its numbers
-- at the scene's time, its tick and the seconds a tick is: the time of
-- the frame is the store's now, so a frame is drawn at the tick it was
-- placed for.
-- One whose color has no alpha, or which is faded to nothing, is drawn
-- as its color. An effect that changes with time and draws inside its
-- clip is one more of stillmoving, so that whoever draws draws the next
-- tick too.
-- All destinations are readable encoded textures. Finish the pending
-- draws before a blur or blend samples the current target. The caller
-- submits the final part and resolves to linear only at an output.
fn draw g ref wgpu.Gpu, fonts ref paint.emoji.Fonts, f ref Frame, s paint.Screen, view wgpu.TextureView = {
  let selected = selection.anchor != selection.head && selection.index f
  let split = if layer.id == f.id then layer.split else 0
  let coverrow, hidden = occlusion f s (if split > 0 then layer.start else 0)
  let glass = reading f
  var ground = paint.Texture { view = view }
  if glass then ground.group = paint.viewgroup g view
  var read = 0
  var turn = 0
  var wet = wgpu.TextureView { }
  let cached = layer.id == f.id && layer.end > layer.start
  var pass = f.scopen + (if cached && !layer.reuse then 1 else 0)
  var save = split > 0 && !layer.base
  let overlay = split > 0 && layer.overlay.pipe.id != 0
  while pass >= 0 {
    pass = pass - 1
    if pass >= 0 && pass < f.scopen && f.scopes[pass].first < split && !save then continue
    if pass >= 0 && pass < f.scopen && (!f.scopes[pass].used || overlay && f.scopes[pass].first >= layer.overlay.first && f.scopes[pass].first < layer.start) then continue
    var onto = view
    var i = 0
    var end = f.drawn
    var screen = s
    var px = 0
    var py = 0
    var outer = 0
    var pictured = false
    let prefix = pass < 0 && save
    if prefix then {
      onto = stationary.t.view
      end = split
    } else if pass < 0 then i = split else if pass == f.scopen then {
      onto = retained.t.view
      i = layer.start
      end = layer.end
      screen = paint.Screen { f32 layer.w, f32 layer.h, 1 }
      px = int layer.x
      py = int layer.y
    } else if pass >= 0 then {
      let sc = f.scopes[pass]
      outer = sc.outer.round
      let w = side sc.pw
      let h = side sc.ph
      let t = targetof f pass
      if targets[t].w != w || targets[t].h != h then {
        if targets[t].w != 0 then paint.release g targets[t].t
        targets[t] = Target { paint.target g (u32 w) (u32 h), w, h }
      }
      onto = targets[t].t.view
      i = sc.first
      end = if sc.end < f.drawn then sc.end else f.drawn
      screen = paint.Screen { f32 w, f32 h, f.scale }
      px = sc.px
      py = sc.py
    }
    paint.beginat g screen (f32 px / f.scale) (f32 py / f.scale) f.drawrounds[0..f.roundn]
    var selectedline = 0
    var listrow = ListRow { }
    var inner = pass + 1
    if pass < 0 && !prefix && split > 0 then {
      while inner < f.scopen && f.scopes[inner].first < split { inner = inner + 1 }
      let k = paint.Clip { 0, 0, s.w, s.h, 0 }
      let _ = paint.blendpieces k { w = s.w, h = s.h } { } stationary.t.group hidden paint.renderer.copypatch
    }
    var next = 0
    while i < end {
      if pass < 0 && overlay && i == layer.overlay.first then {
        if !paint.room 4 then paint.part g onto
        let o = ref layer.overlay
        paint.fade 0
        let _ = paint.blendpieces o.clip o.box o.params stationary.t.group hidden o.pipe
        i = layer.start
        while inner < f.scopen && f.scopes[inner].first < i { inner = inner + 1 }
        continue
      }
      if inner < f.scopen && f.scopes[inner].first == i then {
        let sc = f.scopes[inner]
        let direct = sc.direct && sc.first + 1 < end
        if direct || sc.used then {
          var k = sc.outer
          var box = paint.Box { }
          var source = paint.Source { }
          var group = wgpu.BindGroup { }
          var fill = u64 0
          var flags = u32 0
          var hole = paint.Clip { }
          if direct then {
            let r = ref f.rows[sc.first + 1]
            k = r.clip
            box = snapbox r.tree.node r.x r.y f.scale screen.scale
            fill = clampalpha r.tree.node.color
            if r.dim then flags = paint.FLAG_DIM
            if pass < 0 && !prefix && sc.end <= coverrow then hole = hidden
            paint.fade (fades r.fade sc.fade)
          } else {
            if !paint.room 1 then paint.part g onto
            paint.fade sc.fade
            box = paint.Box { x = f32 sc.px / f.scale, y = f32 sc.py / f.scale, w = f32 sc.pw / f.scale, h = f32 sc.ph / f.scale }
            source = paint.Source { 0, 0, f32 sc.pw, f32 sc.ph }
            group = targets[targetof f inner].t.group
          }
          k.round = roundsin k.round outer
          if !direct && sc.blend == Normal then paint.image k box source group paint.FLAG_ENCODED else {
            let under = if prefix then stationary.t else if pass < 0 then ground else targets[targetof f pass].t
            paint.blend g under k box source group fill flags (u32 sc.blend) f.drawrounds[0..f.roundn] hole
          }
        }
        i = sc.end
        while inner < f.scopen && f.scopes[inner].first < i { inner = inner + 1 }
        continue
      }
      let r = ref f.rows[i]
      paint.fade r.fade
      let dim = if r.dim then paint.FLAG_DIM else u32 0
      var k = r.clip
      k.round = roundsin k.round outer
      if selected && r.tree.node.kind == Box && r.tree.node.flags & NODE_SELECTABLE != 0 then {
        i = i + 1
        continue
      }
      if selected && r.tree.node.kind == GlyphRun && r.tree.node.flags & NODE_SELECTABLE != 0 then {
        selection.paintline g onto i (ref selectedline) k dim f.scale screen.scale
      }
      var n = r.tree.node
      var worldx = r.x
      var worldy = r.y
      var listed = -1
      let command = next
      var picture = 0
      let parts = boxparts (ref n) pass i (if prefix then 0 else coverrow)
      let glassy = pass < 0 && glass && read < BACKDROPS && reads r f
      if n.kind == Canvas then {
        let c = ref nodes[node r.slot n.id]
        k = paint.cut k (snapedges worldx worldy n.w n.h f.scale) f.scale 0
        picture = if pictured then 0 else shownof r
        if k.x0 >= k.x1 || k.y0 >= k.y1 || picture == 0 && (drawsof r == 0 || next >= c.listlen) then {
          next = 0
          pictured = false
          i = i + 1
          continue
        }
        if picture != 0 then pictured = true else {
          if next == 0 then listrow.first = 0
          listed = c.listat + next + NODE_BYTES
          n = if let d = decode scene.Node lists[r.slot].bytes[c.listat + next..listed] then d else scene.Node { kind = Group }
          next = if n.kind == Group then c.listlen else next + (NODE_BYTES + int n.textsize + 15) / 16 * 16
          worldx = worldx + float n.x
          worldy = worldy + float n.y
        }
      } else if !glassy || turn == paint.TURNS - 1 then i = i + 1
      let most = if n.kind == GlyphRun then glyphcount n else parts
      if wet.id != 0 || !paint.room most then paint.part g (if wet.id != 0 then wet else onto)
      if pass < 0 && cached && i == layer.start + 1 then {
        drawlayer ()
        i = layer.end
        continue
      }
      wet = wgpu.TextureView { }
      if glassy then {
        let tint = if r.dim then dimmed (clampalpha n.color) else clampalpha n.color
        let edge = if r.dim then dimmed (clampalpha n.bordercolor) else clampalpha n.bordercolor
        var b = snapbox n worldx worldy f.scale screen.scale
        b.border = edge
        b.blur = 0
        wet = paint.backdrop g ground k b n.source[0] tint turn
        turn = (turn + 1) % paint.TURNS
        if turn == 0 then read = read + 1
        continue
      }
      let lit = n.paint == EffectPaint && clampalpha n.color >> 48 != 0 && r.fade < 1
      if lit then {
        paint.shade (fx.pipeline g n.effect) (fx.pack n.effect n.source n.seed (u64 f.ticks[r.slot]) (float f.period / 1000000000.0))
        let seen = drawnof r f
        if fx.animates n.effect n.source && seen.x0 < seen.x1 && seen.y0 < seen.y1 then {
          stillmoving = stillmoving + 1
          effects = effects + 1
        }
      }
      if picture != 0 then {
        drawpicture r f picture k screen.scale dim
      } else if n.kind == Box then {
        let b = snapbox n worldx worldy f.scale screen.scale
        if pass < 0 && glass && listed < 0 && reads r f then unserved 32 "a backdrop's picture"
        drawbox r f n k b dim parts hidden
      } else if n.kind == Outline then {
        paint.contour k (f32 worldx) (f32 worldy) outline.Bounds { 0, 0, n.w, n.h } (clampalpha n.color) groups[f.id % 2][int r.resource * SCENES] dim r.first
      } else if n.kind == GlyphRun then {
        let size = glyphcount n * PLACEMENT
        var gx = worldx
        var gy = worldy
        if listed >= 0 then {
          let dx, dy = listshift (ref listrow) command n.rowfirst worldx worldy lists[r.slot].bytes[listed..listed + PLACEMENT] f.scale
          let ax, ay = glyphplace worldx worldy dx dy f.scale
          gx = ax
          gy = ay
        }
        let run = clipwide k gx gy n.w n.h
        if size > 0 && run.x0 < run.x1 && run.y0 < run.y1 then {
          let resource = if listed < 0 then int r.resource else -1
          scene.list.glyphrun g (Some fonts) resource n.resource run gx gy n.em f.scale n.weight (clampalpha n.color) dim onto {
            if listed >= 0 then lists[r.slot].bytes[listed..listed + size] else r.tree.text[0..size]
          }
        }
      }
      if lit then paint.shade { } (arr 4 f32)
    }
    paint.fade 0
    if pass >= 0 || prefix then paint.part g onto
    if prefix then {
      save = false
      pass = 0
    }
  }
  if glass then wgpu.bind_group.release g ground.group
  for t in targetof f f.scopen..TARGETS {
    if targets[t].w != 0 then {
      paint.release g targets[t].t
      targets[t] = Target { }
    }
  }
  if read == 0 then paint.rest g
}

-- Which of targets is that of frame f's scope s: how many scopes
-- before it have a picture.
fn targetof f ref Frame, s int -> int = {
  var t = 0
  for q in 0..s { if f.scopes[q].used then t = t + 1 }
  t
}
