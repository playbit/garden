-- std.scene.store: scenes, the retained trees of nodes a host or a
-- program keeps (docs/ui_plan.md 3.1). A cell has up to SCENES scenes,
-- each named by its index k, and one table of the resources their nodes
-- draw from. A scene holds the nodes records put, and their motions;
-- the walk places scenes into a frame's rows, which the hit test reads
-- and draw paints through std.paint onto a view the caller owns. It
-- knows nothing of cells, rings or the display: what it is told of them
-- is which scene a CELL node shows (mounts), what each scene's rows are
-- stamped with and its generation (stamps), the frame period (period)
-- and the frames drawn so far (composited).
--
--     std.scene.store.put k record bytes at cell      a node into scene k, or why not
--     std.scene.store.delete k id                     a node and its subtree out of it
--     std.scene.store.admit k resource bytes room     a resource scene k sent into the table
--     std.scene.store.open f id scale ux uy           frame f begun, empty
--     std.scene.store.advance k id                    scene k's motions at frame id
--     std.scene.store.place f k clip region           scene k into f's rows
--     std.scene.store.pick f x y axis                 the row of f under a point
--     std.scene.store.sync g objects fonts next       the resources' textures, before a frame
--     std.scene.store.draw g fonts f screen view      f's rows onto view, its last part not drawn

-- The numbers of cell/scene.h, under the header's names: the scenes,
-- the nodes of each, a node's text, and the resources.
const SCENES int = 7

const NODES int = 4096
const TEXT_MAX int = 256
const RESOURCES int = 192
const RESOURCE_SIZE_MAX u64 = 0x4000000
const IMAGE_SIDE_MAX u32 = 8192

-- A node of a scene: the record as it was put, its place among its
-- siblings, the resource it draws from, and where a motion has it
-- (docs/m4.md 8 step 6).
type Node = rec
  n scene.Node,
  lifetime u64,
  firstchild u16,
  nextsibling u16,
  resource u16,
  used bool,
  moving bool,
  curx f32,
  cury f32,
  cursx f32,
  cursy f32,
  fromx f32,
  fromy f32,
  fromsx f32,
  fromsy f32,
  startframe u64,
  frames u32,
  text arr 256 byte

-- The nodes of every scene, NODES a scene at k * NODES, there once the
-- scene is made (make).
global nodes buffer 28672 Node = buffer 28672 Node

-- The first of each scene's roots, 0 for none.
global roots arr 7 u16 = arr 7 u16

-- A node keeps its lifetime across same-kind PUTs. A new occupant of its ID gets a fresh one.
global lastlifetime u64 = 0

-- The frame period in nanoseconds, which a motion's duration is counted
-- in frames by: a 60th of a second until whoever draws says its
-- display's. And the frames composited so far, the one a motion put now
-- starts from, which whoever draws counts.
global period u64 = 16666667

global composited int = 0

-- The nodes the last frame left still moving.
global stillmoving int = 0

fn node k int, id u32 -> int = k * NODES + int id - 1

-- Scene k made: the nodes of every scene up to it are there, those new
-- in use by none.
fn make k int = {
  while nodes.len < (k + 1) * NODES { push nodes Node { n = scene.Node { kind = Group } } }
}

-- Scene k emptied: no roots, every node free.
fn clearnodes k int = {
  roots[k] = 0
  for i in 0..NODES { nodes[k * NODES + i] = Node { n = scene.Node { kind = Group } } }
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
  }
}

-- The resource scene k named by that hash, or -1.
fn resourceof k int, hash arr 32 byte -> int = {
  for i in 0..resourcecount {
    if resources[i].sent[k] && samename resources[i].r.hash hash then return i
  }
  -1
}

-- A put into scene k, with the record's text at textat in v: NoReason or
-- the reason it is refused for, the tree untouched. cell is a host's
-- verdict on a CELL node, which only a host can judge, returned where
-- the checks reach it; NoReason without a host. A CELL node has no
-- child of its own, so one is never put over a node that has some.
-- v is its sender's to change, so what is kept of it is a copy, and a
-- refusal leaves the node as it was.
fn put k int, r scene.Node, v slice byte, textat int, cell RefusalReason -> RefusalReason = {
  if r.id == 0 || int r.id > NODES then return BadId
  if !numbers r then return BadNumber
  if !plain r then return BadKind
  if r.kind == Cell && cell != NoReason then return cell
  if r.kind == Cell && nodes[node k r.id].used && nodes[node k r.id].firstchild != 0 then return BadParent
  var resource = 0
  if r.kind == Box && r.paint == ImagePaint then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 ImageResource then return BadResource
    let s = r.source
    if s[0] < 0 || s[1] < 0 || s[2] <= 0 || s[3] <= 0 || s[0] + s[2] > f32 resources[ri].r.w || s[1] + s[3] > f32 resources[ri].r.h then return BadSource
    resource = ri + 1
  }
  if r.kind == Outline then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 OutlineResource then return BadResource
    resource = ri + 1
  }
  if r.kind == Text then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 FontResource then return BadResource
    resource = ri + 1
  }
  if !finitecolor r.color || !finitecolor r.bordercolor then return BadColor
  if r.flags & (0xFFFFFFFF ^ (NODE_INPUT | NODE_SCROLL | NODE_DIM)) != 0 then return BadKind
  if r.flags & NODE_DIM != 0 && r.kind != Cell then return BadKind
  if int r.textsize > TEXT_MAX || r.kind != Text && r.kind != GlyphRun && r.textsize != 0 then return BadText
  var payload = arr TEXT_MAX byte
  if r.textsize != 0 then {
    if textat < 0 || textat > v.len - int r.textsize then return BadText
    for t in 0..int r.textsize { payload[t] = v[textat + t] }
  }
  if r.kind == GlyphRun then {
    text.fontinit ()
    let color = !samename r.resource text.fontname
    if color then {
      let ri = resourceof k r.resource
      if ri < 0 || resources[ri].r.kind != u32 ColorFontResource then return BadResource
      if r.weight != 0 then return BadSource
      resource = ri + 1
    }
    if r.em < 1 || r.em > 256 || r.weight > u32 (2 * text.variation.ONE) then return BadSource
    if r.textsize == 0 || int r.textsize % PLACEMENT != 0 then return BadText
    for j in 0..int r.textsize / PLACEMENT {
      let p = j * PLACEMENT
      let glyph = try decode Placement payload[p..p + PLACEMENT]
      if color then {
        if glyph.id > 65535 || colorbases[resource - 1][int glyph.id / 8] & byte 1 << byte (glyph.id % 8) == 0 then return BadSource
      } else if glyph.id >= u32 text.inter.GLYPHS then return BadSource
    }
  }
  if r.flags & NODE_SCROLL != 0 && (r.kind != Group || r.w == 0 || r.h == 0) then return BadKind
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
  if nodes[i].used then unlink k r.id
  let frames = (u64 r.duration * 1000000 + period - 1) / period
  if nodes[i].used && r.curve != NoCurve && frames != 0 then {
    nodes[i].fromx = nodes[i].curx
    nodes[i].fromy = nodes[i].cury
    nodes[i].fromsx = nodes[i].cursx
    nodes[i].fromsy = nodes[i].cursy
    nodes[i].startframe = u64 composited
    nodes[i].frames = u32 frames
    nodes[i].moving = true
  } else {
    nodes[i].curx = r.x
    nodes[i].cury = r.y
    nodes[i].cursx = r.scrollx
    nodes[i].cursy = r.scrolly
    nodes[i].moving = false
  }
  if !nodes[i].used || nodes[i].n.kind != r.kind then {
    lastlifetime = lastlifetime + 1
    nodes[i].lifetime = lastlifetime
  }
  nodes[i].n = r
  nodes[i].resource = u16 resource
  if r.textsize != 0 then nodes[i].text = payload
  nodes[i].used = true
  link k r.id
  NoReason
}

-- The largest position or size a node may carry, each way (cell/scene.h,
-- SCENE_UNIT_MAX): past it a binary32 no longer tells one unit from the
-- next, and within it no sum of a walk leaves what a float holds exactly.
const UNIT_MAX f32 = 16777216

-- A position, and a size: finite, within UNIT_MAX, and a size not below
-- zero. A NaN is neither, comparing false.
fn position v f32 -> bool = v >= -UNIT_MAX && v <= UNIT_MAX

fn extent v f32 -> bool = v >= 0 && v <= UNIT_MAX

-- Whether every number of a node's is one it may carry.
fn numbers r scene.Node -> bool = {
  if !position r.x || !position r.y || !extent r.w || !extent r.h || !position r.scrollx || !position r.scrolly then return false
  if !extent r.contentw || !extent r.contenth || !extent r.border || !extent r.em then return false
  for i in 0..4 { if !extent r.radii[i] || !position r.source[i] then return false }
  true
}

-- Whether every field the node's kind does not name is zero (cell/scene.h,
-- struct scene_node), a duration without a curve and a resource's name
-- on a node that draws none among them: what a later kind or flag gives
-- a meaning to was never set by a client that did not know it.
fn plain r scene.Node -> bool = {
  let box = r.kind == Box
  let image = box && r.paint == ImagePaint
  for i in 0..7 { if r.reserved[i] != 0 then return false }
  for i in 0..4 {
    if !image && r.source[i] != 0 then return false
    if !box && r.kind != Cell && r.radii[i] != 0 then return false
  }
  if !box && (r.bordercolor != 0 || r.border != 0 || r.paint != ColorPaint) then return false
  if (r.kind == Group || r.kind == Cell || image) && r.color != 0 then return false
  if r.kind != Group && (r.scrollx != 0 || r.scrolly != 0) then return false
  if r.flags & NODE_SCROLL == 0 && (r.contentw != 0 || r.contenth != 0) then return false
  if r.kind != GlyphRun && (r.em != 0 || r.weight != 0) then return false
  if r.kind == Text && (r.w != 0 || r.h != 0) then return false
  if r.curve == NoCurve && r.duration != 0 then return false
  if r.kind == Group || r.kind == Cell || box && !image then {
    for i in 0..32 { if r.resource[i] != 0 then return false }
  }
  r.kind == Cell || r.cell == 0
}

fn delete k int, id u32 -> bool = {
  if nodeof k id < 0 then return false
  unlink k id
  freesubtree k id
  true
}

-- ---- Resources ----

-- struct scene_resource: the image or the font atlas, named by the
-- SHA-256 of its bytes.
type Resource = rec
  kind u32,
  w u32,
  h u32,
  cellw u32,
  cellh u32,
  first u32,
  count u32,
  format u32,
  size u64,
  hash arr 32 byte

-- A resource, one however many scenes sent it, held while one of them
-- has it; sent says which. serial tells it from every other resource
-- its place in the table held or will hold, which is how the textures
-- know whose they are (sync).
-- Base glyph IDs are 16-bit. Admission uses this bitset without retaining a second font handle.
global colorbases arr RESOURCES arr 8192 byte

type Res = rec
  used bool,
  r Resource,
  sent arr 7 bool,
  face text.color.Face,
  serial int

global resources arr 192 Res = arr 192 Res
global resourcecount int = 0
global resourceserial int = 0

-- How many resources the table has entered in all.
global resourcesheld int = 0

-- The mapped bytes of each resource each scene sent, at resource *
-- SCENES + scene: a host's objects, from which sync makes the textures.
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
    if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w != 0 || r.h != 0 || r.cellw != 0 || r.cellh != 0 || r.first != 0 || r.count != 0 || r.format != 0 then return BadKind
    return NoReason
  }
  if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w == 0 || r.h == 0 || r.w > IMAGE_SIDE_MAX || r.h > IMAGE_SIDE_MAX then return BadKind
  let bytes = if r.format == FORMAT_RGBA8 then 4 else if r.format == FORMAT_RGBA16F then 8 else 0
  if r.size != u64 r.w * u64 r.h * u64 bytes then return BadKind
  if r.kind == u32 ImageResource || r.kind == u32 OutlineResource then {
    if r.kind == u32 OutlineResource && (r.format != FORMAT_RGBA8 || r.w != u32 outline.WIDTH || r.h > u32 outline.MAX_ROWS) then return BadKind
    if r.cellw != 0 || r.cellh != 0 || r.first != 0 || r.count != 0 then return BadKind
    return NoReason
  }
  if r.kind == u32 FontResource then {
    if r.format != FORMAT_RGBA8 || r.cellw == 0 || r.cellh == 0 || r.count == 0 || r.cellw > r.w || r.count > r.w || r.cellw * r.count != r.w || r.cellh != r.h then return BadKind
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
-- (cell/scene.h): without it the resource is NoRoom. A table that is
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
    let matches = other.kind == r.kind && other.format == r.format && other.w == r.w && other.h == r.h && other.cellw == r.cellw && other.cellh == r.cellh && other.first == r.first && other.count == r.count
    if resources[i].sent[k] then return Admit { (if matches then Sent else Conflicting), i, ticks }
    if matches then held = i
  }
  if !room then return Admit { NoRoom, -1, ticks }
  var face = color.Face { }
  if r.kind == u32 ColorFontResource && held < 0 then {
    if let parsed = color.open o[0..int r.size] then face = parsed else return Admit { BadFont, -1, ticks }
  }
  if r.kind == u32 OutlineResource && !outline.valid o[0..int r.size] then return Admit { BadBands, -1, ticks }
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
    colorbases[i] = arr 8192 byte
    for j in 0..color.u d face.bases 4 {
      let gid = color.u d (face.bases + 4 + 6 * j) 2
      colorbases[i][gid / 8] = colorbases[i][gid / 8] | byte 1 << byte (gid % 8)
    }
  }
  resources[i] = Res { used = true, r = r, face = face, serial = resourceserial }
  resources[i].sent[k] = true
  resourcesheld = resourcesheld + 1
  Admit { Entered, i, ticks }
}

-- Scene k has resource i no more; with no sender left the resource is
-- no more.
fn unsend i int, k int = {
  resources[i].sent[k] = false
  var any = false
  for j in 0..SCENES { if resources[i].sent[j] then any = true }
  if !any then resources[i] = Res { }
}

-- ---- Motion ----

-- How far along a motion is at t of it, 0 to 1: evenly, or easing out,
-- 1 - (1 - t)^2.
fn eased curve Curve, t float -> float = if curve == EaseOut then 1 - (1 - t) * (1 - t) else t

fn between a f32, b f32, e float -> f32 = f32 (float a + (float b - float a) * e)

-- Every moving node of scene k at frame f: its position and scroll from
-- where the motion started towards the record's, by the curve; at the
-- motion's last frame they are the record's exactly, and the motion is
-- over. Frames are the clock, so a boot draws the same frames. True when
-- a node of the scene moved.
fn advance k int, f int -> bool = {
  var moved = false
  for j in 0..NODES {
    let i = k * NODES + j
    if nodes[i].used && nodes[i].moving then {
      let t = float (u64 f - nodes[i].startframe) / float nodes[i].frames
      moved = true
      if t >= 1 then {
        nodes[i].moving = false
        nodes[i].curx = nodes[i].n.x
        nodes[i].cury = nodes[i].n.y
        nodes[i].cursx = nodes[i].n.scrollx
        nodes[i].cursy = nodes[i].n.scrolly
        continue
      }
      stillmoving = stillmoving + 1
      let e = eased nodes[i].n.curve t
      nodes[i].curx = between nodes[i].fromx nodes[i].n.x e
      nodes[i].cury = between nodes[i].fromy nodes[i].n.y e
      nodes[i].cursx = between nodes[i].fromsx nodes[i].n.scrollx e
      nodes[i].cursy = between nodes[i].fromsy nodes[i].n.scrolly e
    }
  }
  moved
}

-- ---- The frame ----

-- The tree for the inspector (docs/m6.md 6): struct scene_tree_node,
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
  reserved u32,
  node scene.Node,
  text arr 256 byte,
  incarnation u64

-- A row is one retained node. Glyph instances are expanded only into the painter's bounded batch.
type Placed = rec
  tree TreeNode,
  slot int,
  lifetime u64,
  x f32,
  y f32,
  clip paint.Clip,
  resource int,
  scrollx int,
  scrolly int,
  input bool,
  dim bool,
  embed bool

-- Frame id frozen: the scenes' nodes where their motions have them, in
-- the order they are drawn, each with its place, its clip and the
-- rounded clip it is inside; drawn rows of them are drawn, any after
-- are only for the inspector. scale is the target's pixels to a unit,
-- and ux, uy how many units a pixel of the input's own is each way, by
-- which a point of it is found in this frame once it is shown, whatever
-- the scale is by then; faces are the font resources' cells.
type Frame = rec
  id int,
  rows buffer 28672 Placed,
  drawn int,
  scale f32,
  ux f32,
  uy f32,
  faces arr 192 text.Face,
  rounds arr 7 paint.Round,
  roundn int

-- Frame f begun as frame id, no rows in it and no motion counted yet.
fn open f ref Frame, id int, scale f32, ux f32, uy f32 = {
  f.id = id
  f.scale = scale
  f.ux = ux
  f.uy = uy
  f.roundn = 0
  trim f.rows
  stillmoving = 0
  for i in 0..resourcecount {
    let r = resources[i].r
    if resources[i].used && r.kind == u32 FontResource then f.faces[i] = text.Face { int r.cellw, int r.cellh, int r.cellh, r.first, r.count }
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
-- included, the clip, whether an ancestor asked for input, its depth,
-- and the scene whose node it is: the one placed or, under a CELL node,
-- the scene it shows, dimmed when the node asks.
type Walk = rec
  id u16,
  ox float,
  oy float,
  k paint.Clip,
  scrollx int,
  scrolly int,
  input bool,
  depth int,
  slot int,
  dim bool

-- The walks' stack: a node's next sibling and its first child per level.
global walks arr 68 Walk = arr 68 Walk

-- Scene k into frame f's rows after those placed, from the origin of
-- clip, which is what is visible of it, each row's tree record in
-- region; under a CELL node, the scene it shows, a level deeper, as the
-- frame draws it.
fn place f ref Frame, k int, clip paint.Clip, region u32 = {
  var sp = 1
  walks[0] = Walk { id = roots[k], ox = float clip.x0, oy = float clip.y0, k = clip, slot = k }
  while sp != 0 {
    sp = sp - 1
    let e = walks[sp]
    if e.id == 0 then continue
    let i = node e.slot (u32 e.id)
    let px = e.ox + float nodes[i].curx
    let py = e.oy + float nodes[i].cury
    let x = f32 px
    let y = f32 py
    let w = if nodes[i].n.kind == Text && nodes[i].resource != 0 then hitw i else nodes[i].n.w
    let h = if nodes[i].n.kind == Text && nodes[i].resource != 0 then hith i else nodes[i].n.h
    var tr = TreeNode { cell = stamps[e.slot].cell, incarnation = stamps[e.slot].incarnation, region = region, x = x, y = y, depth = u32 e.depth, scrollx = nodes[i].cursx, scrolly = nodes[i].cursy, node = nodes[i].n }
    let vis = paint.clipto e.k x y w h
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
    push f.rows Placed { scrollx = sx, scrolly = sy, tree = tr, slot = e.slot, lifetime = nodes[i].lifetime, x = x, y = y, clip = e.k, resource = int nodes[i].resource - 1, input = e.input || nodes[i].n.flags & NODE_INPUT != 0, dim = e.dim, embed = mount }
    var next = e
    next.id = nodes[i].nextsibling
    walks[sp] = next
    sp = sp + 1
    if nodes[i].n.kind == Group then {
      var cl = e.k
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = paint.clipto cl x y nodes[i].n.w nodes[i].n.h
      walks[sp] = Walk { scrollx = sx, scrolly = sy, id = nodes[i].firstchild, ox = px + float nodes[i].cursx, oy = py + float nodes[i].cursy, k = cl, depth = e.depth + 1, slot = e.slot, input = e.input || nodes[i].n.flags & NODE_INPUT != 0, dim = e.dim }
      sp = sp + 1
    }
    if nodes[i].n.kind == Cell then {
      let s = mounted e.slot (u32 e.id)
      if s >= 0 then {
        var cl = paint.clipto e.k x y w h
        var radii = nodes[i].n.radii
        let most = paint.low w h / 2
        for c in 0..4 { if radii[c] > most then radii[c] = most }
        if (radii[0] != 0 || radii[1] != 0 || radii[2] != 0 || radii[3] != 0) && f.roundn < f.rounds.len then {
          f.rounds[f.roundn] = paint.Round { x, y, x + w, y + h, radii }
          f.roundn = f.roundn + 1
          cl.round = f.roundn
          f.rows[f.rows.len - 1].clip.round = f.roundn
        }
        walks[sp] = Walk { id = roots[s], ox = px, oy = py, k = cl, depth = e.depth + 1, slot = s, dim = e.dim || nodes[i].n.flags & NODE_DIM != 0 }
        sp = sp + 1
      }
    }
  }
}

-- ---- The hit test (docs/m5.md 4) ----

-- The width of a node for the hit test: text by its glyphs' cells.
fn hitw i int -> f32 = if nodes[i].n.kind == Text then f32 (int nodes[i].n.textsize * int resources[int nodes[i].resource - 1].r.cellw) else nodes[i].n.w

fn hith i int -> f32 = if nodes[i].n.kind == Text then f32 resources[int nodes[i].resource - 1].r.cellh else nodes[i].n.h

-- The row of frame f a pick at x, y finds, -1 for none: with axis -1 the
-- topmost row that takes input, else the scroll group a wheel on that
-- axis moves, 0 for y.
-- Prefer the deepest eligible group within the layer. Reverse order breaks ties.
-- A row inside a rounded clip is not at a point the clip's corners cut
-- off, and neither is the CELL node whose clip it is: there a pick
-- finds what the scene has behind the node.
fn pick f ref Frame, x f32, y f32, axis int -> int = {
  var best = -1
  var layer = -1
  var j = f.drawn
  while j > 0 {
    j = j - 1
    let row = ref f.rows[j]
    let t = ref row.tree
    if x < t.visx || y < t.visy || x >= t.visx + t.visw || y >= t.visy + t.vish then continue
    if row.clip.round != 0 && !inround f.rounds[row.clip.round - 1] x y then continue
    if row.embed || layer >= 0 && row.slot != layer then break
    if axis < 0 then {
      if !row.input then continue
      best = j
      break
    }
    let scroll = if axis == 0 then row.scrolly else row.scrollx
    if row.input || scroll != 0 then layer = row.slot
    if scroll != 0 && (best < 0 || f.rows[scroll - 1].tree.depth > f.rows[best].tree.depth) then best = scroll - 1
  }
  best
}

-- Whether the point x, y is inside a rounded clip: inside its rectangle
-- and not in what a corner's arc cuts off.
fn inround c paint.Round, x f32, y f32 -> bool = {
  if x < c.x0 || y < c.y0 || x >= c.x1 || y >= c.y1 then return false
  let right = x > (c.x0 + c.x1) / 2
  let low = y > (c.y0 + c.y1) / 2
  let r = c.radii[if right then if low then 2 else 1 else if low then 3 else 0]
  let dx = if right then x - (c.x1 - r) else c.x0 + r - x
  let dy = if low then y - (c.y1 - r) else c.y0 + r - y
  dx <= 0 || dy <= 0 || dx * dx + dy * dy <= r * r
}

-- ---- Drawing ----

-- A resource's texture; serial and gen say which resource it was made of
-- and which scene's object of it.
type Image = rec
  made bool,
  serial int,
  gen int,
  image paint.Texture

-- The resources' textures, one for each scene that sent the resource,
-- at resource * SCENES + scene, as the objects are.
global images arr 1344 Image = arr 1344 Image

-- An outstanding visible snapshot can still be captured after the next
-- submission. Retire a replaced texture when both snapshots have passed it.
global retired arr 1344 Image

type Bindings = arr 1344 wgpu.BindGroup

global groups arr 2 Bindings

-- The textures follow the resources: one whose resource is gone, is
-- another by now, or whose sender is gone or another scene in its slot
-- (stamps), is released; and a resource a scene sent is made a texture
-- from that scene's object of it, in objects. The frame next draws
-- reads them (draw).
fn sync g ref wgpu.Gpu, objects ref Objects, fonts ref paint.emoji.Fonts, next int = {
  syncfonts fonts objects
  for p in 0..RESOURCES * SCENES {
    let i = p / SCENES
    let k = p % SCENES
    if retired[p].made then {
      paint.release g retired[p].image
      retired[p] = Image { }
    }
    let sent = resources[i].used && resources[i].sent[k]
    if images[p].made && (!sent || resources[i].serial != images[p].serial || stamps[k].gen != images[p].gen) then {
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

-- Frame f's rows onto view, a target of screen s, back to front: a part
-- for as much of them as the buffer holds, from the textures sync made
-- for frame f.id. It returns before the last part, so that the caller
-- draws what it adds over the rows and then calls std.paint.part.
fn draw g ref wgpu.Gpu, fonts ref paint.emoji.Fonts, f ref Frame, s paint.Screen, view wgpu.TextureView = {
  paint.begin g s f.rounds[0..f.roundn]
  for i in 0..f.drawn {
    let r = ref f.rows[i]
    let n = ref r.tree.node
    let most = if n.kind == Text then int n.textsize else if n.kind == GlyphRun then int n.textsize / PLACEMENT else 1
    if !paint.room most then paint.part g view
    let dim = if r.dim then paint.FLAG_DIM else u32 0
    if n.kind == Box then {
      let b = paint.Box { r.x, r.y, n.w, n.h, n.radii, clampalpha n.bordercolor, n.border }
      if n.paint == ImagePaint then paint.image r.clip b paint.Source { n.source[0], n.source[1], n.source[2], n.source[3] } groups[f.id % 2][r.resource * SCENES + r.slot] dim else paint.box r.clip b (clampalpha n.color) dim
    } else if n.kind == Outline && r.tree.vish != 0 then {
      paint.contour r.clip r.x r.y outline.Bounds { 0, 0, n.w, n.h } (clampalpha n.color) groups[f.id % 2][r.resource * SCENES + r.slot] dim
    } else if n.kind == GlyphRun && r.tree.vish != 0 then {
      let k = paint.clipto r.clip r.x r.y n.w n.h
      let placements = r.tree.text[0..int n.textsize]
      if r.resource >= 0 then paint.emoji.draw g fonts r.resource n.resource k r.x r.y n.em (clampalpha n.color) placements dim view else paint.glyphs.run g k r.x r.y n.em n.weight (clampalpha n.color) placements dim view
    } else if n.kind == Text && r.tree.vish != 0 then {
      let face = f.faces[r.resource]
      let bytes = r.tree.text[0..int n.textsize]
      var pen = 0
      var offset = 0
      while offset < bytes.len && r.x + f32 pen < r.clip.x1 {
        let glyph, next = text.place face bytes offset pen
        paint.glyph r.clip r.x (r.y + f32 face.baseline) face glyph (clampalpha n.color) groups[f.id % 2][r.resource * SCENES + r.slot] dim
        pen = pen + face.cellw
        offset = next
      }
    }
  }
}
