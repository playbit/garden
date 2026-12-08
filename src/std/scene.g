-- std.scene: the compositor's protocol in the language (cell/scene.h, docs/m4.md
-- 3), a client's side of it. A client's boot channel to the compositor
-- carries Msg both ways. The protocol tags are u32 enums, and its
-- messages are recs whose layout is the C
-- structs', built by naming the fields that matter (the rest are zero, as
-- the C memsets them), sent as their bytes on the boot channel (endpoint
-- Msg, encode, send, and sendraw where a capability goes with the
-- message) and received as bytes that decode verifies per kind after the
-- leading word is read. The ring of node records is a Memory object
-- written with store at the ring's head, by put, one ring to a program.
-- The font is the runtime's (cell/font.c), drawn here from a copy of its
-- glyph table, since cell_font sends through the C scene library's own
-- channel.

-- What a compositor's client puts on its boot endpoint and gets back: the
-- bytes of one of cell/scene.h's messages, its leading word the kind, under
-- a name of its own, so that a program that names endpoint Msg is a
-- prog Msg, a compositor's client to the checker, and no other program
-- that sends bytes (docs/source.md 11). To the code it is arr byte.
type Msg = arr byte

-- The messages of cell/scene.h, as they cross the boot channel: the
-- leading word says which.

type MessageKind = enum#u32 MsgRing#1 | MsgResource#2 | MsgPresent#3 | MsgInfo#4 | MsgFrame#5 | MsgRefused#6 | MsgPointer#7 | MsgKey#8 | MsgScrolled#9 | MsgKeys#10 | MsgNext#11 | MsgEnded#12 | MsgField#13 | MsgText#14

fn kind m Msg -> opt MessageKind = if m.len < 4 then None else decode MessageKind m[0..4]

-- The home's alone (cell/scene.h, SCENE_CLIENT_HOME): the keys to the
-- client of a cell, or back to the home with KEYS_HOME.

const KEYS_HOME u32 = 0xFFFFFFFF

-- A message to the compositor, struct scene_msg_client: every kind in one
-- layout, the cell of a KEYS, the resource's fields for a RESOURCE, and the
-- slot of the object a RING or a RESOURCE brings, whose tag is 1 then. The
-- object itself goes beside the bytes, by sendraw.
type Up = rec
  kind MessageKind,
  cell u32,
  resource Resource,
  tag byte,
  pad arr 7 byte,
  handle u64

type Info = rec
  kind MessageKind,
  w u32,
  h u32,
  cell u32,
  period u64

type Frame = rec
  kind MessageKind,
  reserved u32,
  frame u64,
  shown u64,
  period u64,
  composite u64,
  tail u64

type PointerAction = enum#u32 PointerEnter#1 | PointerLeave#2 | PointerMove#3 | PointerDown#4 | PointerUp#5 | PointerWheel#6

const BUTTON_LEFT u32 = 1

-- The pointer over a node of the client's, struct scene_msg_pointer: x
-- and y from the node's origin and a wheel's value, in units.
type Pointer = rec
  kind MessageKind,
  what PointerAction,
  node u32,
  button u32,
  x f32,
  y f32,
  value f32,
  buttons u32,
  time u64

type KeyAction = enum#u32 KeyUp#0 | KeyDown#1 | KeyRepeat#2

-- The modifiers held, a bit each, as the compositor counts them from the
-- keys.
const MOD_SHIFT u32 = 1

const MOD_CTRL u32 = 2
const MOD_ALT u32 = 4
const MOD_META u32 = 8

-- A key, struct scene_msg_key, sent to the focus: the client and node a
-- button last went down on where a NODE_INPUT node took the pointer, or
-- the client a home gave the keys (docs/m5.md 4). A client with no
-- NODE_INPUT node hears no key unless a home gives it the keys.
type Key = rec
  kind MessageKind,
  node u32,
  code u32,
  value KeyAction,
  modifiers u32,
  gesture u32,
  time u64

-- The wheel moved a scroll group of the client's: where the compositor
-- put it, clamped to the content, struct scene_msg_scrolled.
type Scrolled = rec
  kind MessageKind,
  node u32,
  scrollx f32,
  scrolly f32

-- The compositor ended a surface of the client's (cell/scene.h, "Surfaces"),
-- struct scene_msg_ended: it shows nothing of the node from now on.
type Ended = rec kind MessageKind, node u32

-- A field of the client's is another (cell/scene.h, "Fields"), struct
-- scene_msg_field: whether it has the keys, how many bytes its text is
-- and how high its rows are, at revision. Sent when it gets or loses
-- the keys, when its text becomes empty or stops being, and when its
-- rows' height changes: never for a character typed that changes none
-- of those.
type FieldSaid = rec
  kind MessageKind,
  node u32,
  revision u32,
  len u32,
  height f32,
  flags u32

const FIELD_KEYS u32 = 1

-- Text of a field of the client's, struct scene_msg_text, and size
-- bytes of it after the record: a part of the total bytes that a
-- submit took (the field's whole text) or that a copy or a cut names
-- (its selection), from offset. The first part comes unasked; the
-- program asks for each part after it (FieldRead), and has the text
-- when offset and size reach total.
type TextSaid = rec
  kind MessageKind,
  node u32,
  what u32,
  serial u32,
  revision u32,
  total u32,
  offset u32,
  size u32

const TEXT_SUBMIT u32 = 1
const TEXT_COPY u32 = 2
const TEXT_CUT u32 = 3
const TEXT_BYTES int = 32

-- The most bytes of text one message carries: a message is at most
-- SYS_MSG_MAX, 4000.
const TEXT_PART int = 3840

type RefusalReason = enum#u32 NoReason#0 | BadId#1 | BadParent#2 | BadKind#3 | BadResource#4 | BadText#5 | BadHash#6 | BadFull#7 | BadSource#8 | BadCell#9 | BadColor#10 | BadNumber#11
type RefusalKind = enum#u32 RefusedRecord#1 | RefusedResource#2 | RefusedRing#3 | RefusedKeys#4

-- A record or a resource the compositor did not take, struct
-- scene_msg_refused: what, the record's seq, and the SCENE_REASON_ why.
type Refused = rec
  kind MessageKind,
  what RefusalKind,
  seq u64,
  reason RefusalReason,
  reserved u32

-- The ring of node records, a Memory object the compositor reads: its
-- header, a record's, the node a record carries, and the one writer.

const RING_MAGIC u32 = 0x334E4952
const RING_SIZE int = 1048576
const RING_HEADER int = 64

-- How deep the scene is at most, a node under the root being 1 deep
-- (cell/scene.h, SCENE_DEPTH_MAX): the compositor refuses a node deeper.
const DEPTH_MAX int = 32

type Ring = rec
  magic u32,
  size u32,
  head u64,
  pad arr 48 byte

type RecordKind = enum#u32 NodePut#1 | NodeDelete#2 | Pad#3 | NodeState#4 | FieldOp#5

-- What a program does to a field of its own (cell/scene.h, "Fields"),
-- struct scene_field_op, and size bytes after it for an edit or an
-- insertion. FieldEdit: bytes start..end of the text as it was at
-- revision become the bytes, moved past the edits made since.
-- FieldInsert: the bytes in place of the selection, as far as the
-- field has room for them, as the person's own edit: a paste.
-- FieldFocus: the field has the keys when its program has, all of its
-- text selected when start is FIELD_ALL. FieldBlur: the field has them
-- no more, if it had: the program's own window has them then, and a
-- field the person chose since keeps them. FieldSubmit: as the field's
-- submit chord. FieldRead: the part from start of the text whose first
-- part said serial, here in revision.
type FieldVerb = enum#u32 FieldEdit#1 | FieldInsert#2 | FieldFocus#3 | FieldBlur#4 | FieldSubmit#5 | FieldRead#6

type FieldDone = rec
  id u32,
  verb FieldVerb,
  revision u32,
  start u32,
  end u32,
  size u32

const FIELD_BYTES int = 24
const FIELD_ALL u32 = 1

type Record = rec size u32, kind RecordKind, seq u64

-- The node kinds of cell/scene.h. A Box is a rectangle with four corner
-- radii, a fill, which is its paint, and a border. Cell embeds the named
-- client's tree at the node's size and is available only to the home.
-- A Surface's children are drawn over everything, from where it is in
-- its parent, kept on the display: a menu (cell/scene.h, "Surfaces").
-- A Field is text the scene holds, draws and edits at the keys
-- (cell/scene.h, "Fields").
type NodeKind = enum#u32 Group#1 | Box#2 | Text#3 | Cell#4 | Outline#5 | GlyphRun#6 | Surface#7 | Field#8

-- A field's flags, a node's field: MULTI has it wrap and take line
-- feeds; ENTER has Enter submit a MULTI field, where it is a line feed
-- else; SECRET has it show a dot a grapheme and say nothing of its text
-- to the inspector; TAKE has a submit empty it. And the most bytes a
-- field holds, which a node's limit may lower. A node's padx and pady
-- are how far in from its box, across and down, its text is: the whole
-- box is the field's to press, and has room for text inside them. A
-- field is not SECRET and MULTI both. FIELD_WORK is the bytes of field
-- text the FIELD puts and records of one present may have the scene
-- work over before one more is refused (BadFull): what laying out and
-- showing all eight of a client's fields at their longest shapes, so
-- that no put of them is refused for the others. An edit shapes the
-- text it is in, and a put its field's text when its room is another:
-- a ring holds 21,800 edits and 5,000 puts. The one that passes the
-- bound is done whole.
const FIELD_MULTI u32 = 1

const FIELD_ENTER u32 = 2
const FIELD_SECRET u32 = 4
const FIELD_TAKE u32 = 8
const FIELD_MAX int = 65536
const FIELD_WORK int = 1048576

-- How many surfaces a scene holds, and how near a display's edge the
-- compositor leaves one (cell/scene.h).
const SURFACES int = 4

const SURFACE_EDGE f32 = 4

-- A glyph of a GlyphRun, whose resource is the sfnt hash, em the em's size
-- and weight the normalized Inter weight plus 16384, or zero for a color
-- font. x/y place the baseline in signed 26.6 units from the node's top
-- left. The node's rectangle encloses logical advance and ink. After
-- the placements the payload may say what the glyphs show: the node's
-- saidsize bytes of UTF-8, which the scene does not draw and the
-- inspector's tree gives (cell/scene.h, said_size).
type Placement = rec id u32, x i32, y i32

const PLACEMENT int = 12

-- What fills a box: its color, or the part of an image resource that
-- source names, x, y, w, h in the image's pixels.
type Paint = enum#u32 ColorPaint#0 | ImagePaint#1

-- A node's flags: INPUT has the node and its subtree take the pointer and
-- the keys; SCROLL has the wheel scroll a group along an axis its content
-- is longer than its clip on, contentw and contenth the content's size;
-- DIM has a CELL node show its client in grey at half its brightness;
-- EXIT has the node, and what is under it, go when it has come to rest;
-- QUIET has a node that takes input hear of the buttons and the wheel
-- only, not of the pointer's coming, going and moving; STATES has what
-- is under a group show its states together.
const NODE_INPUT u32 = 1

const NODE_SCROLL u32 = 2
const NODE_DIM u32 = 4
const NODE_EXIT u32 = 8
const NODE_QUIET u32 = 16
const NODE_STATES u32 = 32

-- How a node looks in a state (cell/scene.h, "States"): hovered, while
-- the pointer is on the node that takes input, or pressed, while a
-- button that went down on it is held. fields says which of color and
-- source the state has in place of the node's own.
type State = rec
  id u32,
  state u32,
  fields u32,
  reserved u32,
  color u64,
  source arr 4 f32

const STATE_HOVER u32 = 1
const STATE_PRESS u32 = 2
const STATE_FOCUS u32 = 3
const STATE_COLOR u32 = 1
const STATE_SOURCE u32 = 2
const STATE_BYTES int = 40

-- How what a put changes of a node that is already there reaches the
-- put's value (cell/scene.h, "Motion"): at once; over duration
-- milliseconds, evenly or by one of CSS's four cubic curves; or as a
-- spring of that duration and the record's bounce, which is within
-- BOUNCE_MAX of zero.
type Curve = enum#u32 NoCurve#0 | Linear#1 | Ease#2 | EaseIn#3 | EaseOut#4 | EaseInOut#5 | Spring#6

const BOUNCE_MAX f32 = 0.9

-- struct scene_node: positions and sizes in units, y down, each finite.
-- A color is straight RGBA binary16 in memory order, linear extended
-- Display P3: RGB is finite, 1.0 (0x3C00) is SDR white, and alpha clamps
-- to [0, 1], with NaN transparent. A field the node's kind does not name
-- is zero (cell/scene.h).
const NODE_BYTES int = 192

type Node = rec
  id u32,
  parent u32,
  kind NodeKind,
  order u32,
  x f32,
  y f32,
  w f32,
  h f32,
  radii arr 4 f32,
  color u64,
  bordercolor u64,
  border f32,
  paint Paint,
  source arr 4 f32,
  scrollx f32,
  scrolly f32,
  contentw f32,
  contenth f32,
  em f32,
  weight u32,
  flags u32,
  curve Curve,
  duration u32,
  textsize u32,
  cell u32,
  resource arr 32 byte,
  bounce f32,
  saidsize u32,
  blur f32,
  field u32,
  limit u32,
  line f32,
  padx u16,
  pady u16

-- The same radius at each corner of a box.
fn round r f32 -> arr 4 f32 = {
  var a = arr 4 f32
  for i in 0..4 { a[i] = r }
  a
}

global seq u64
global tail int

-- A record of the node and its text into the ring, padded to 16 behind a
-- padding record when it would cross the end (cell/scene.h): the head is
-- the free-running count of bytes written, the tail the compositor's of
-- bytes read, told in its last Frame, and the store of the head is what
-- publishes the record. put ends the cell when the ring has no room, for a
-- program that never writes more than a present's worth; tryput says so
-- instead, false, and writes nothing, so that the program presents, waits
-- for the Frame that tells the new tail, and puts again.
fn put ring view byte, n Node, text str = if !tryput ring n text then panic "scene: FAILED: NODE_PUT into the ring\n"

fn tryput ring view byte, n Node, text str -> bool = {
  let body = NODE_BYTES + text.len
  let pos = reserve ring body
  if pos < 0 then return false
  seq = seq + 1
  let size = (16 + body + 15) / 16 * 16
  store ring (RING_HEADER + pos) Record { u32 size, NodePut, seq }
  store ring (RING_HEADER + pos + 16) n
  for k in 0..text.len { ring[RING_HEADER + pos + 16 + NODE_BYTES + k] = text[k] }
  publish ring pos body
  true
}

-- A record that deletes node id and its subtree; false, and nothing
-- written, when the ring has no room, as tryput.
fn trydelete ring view byte, id u32 -> bool = {
  let pos = reserve ring 4
  if pos < 0 then return false
  seq = seq + 1
  store ring (RING_HEADER + pos) Record { 32, NodeDelete, seq }
  store ring (RING_HEADER + pos + 16) id
  publish ring pos 4
  true
}

-- A record of what a program does to a field, and its bytes, whose
-- count the record says; false, and nothing written, when the ring has
-- no room, as tryput.
fn tryfield ring view byte, f FieldDone, text str -> bool = {
  let body = FIELD_BYTES + text.len
  let pos = reserve ring body
  if pos < 0 then return false
  seq = seq + 1
  let size = (16 + body + 15) / 16 * 16
  store ring (RING_HEADER + pos) Record { u32 size, FieldOp, seq }
  store ring (RING_HEADER + pos + 16) FieldDone { f.id, f.verb, f.revision, f.start, f.end, u32 text.len }
  for k in 0..text.len { ring[RING_HEADER + pos + 16 + FIELD_BYTES + k] = text[k] }
  publish ring pos body
  true
}

-- A record of how a node looks in a state; false, and nothing written,
-- when the ring has no room, as tryput.
fn trystate ring view byte, s State -> bool = {
  let pos = reserve ring STATE_BYTES
  if pos < 0 then return false
  seq = seq + 1
  store ring (RING_HEADER + pos) Record { 64, NodeState, seq }
  store ring (RING_HEADER + pos + 16) s
  publish ring pos STATE_BYTES
  true
}

-- Where in the ring's records a record of body bytes goes, after the
-- padding record it needs before it, which is written; -1 when the room
-- the tail leaves holds neither.
fn reserve ring view byte, body int -> int = {
  let size = (16 + body + 15) / 16 * 16
  let cap = RING_SIZE - RING_HEADER
  let head = int (load u64 ring 8)
  let pos = head % cap
  var pad = 0
  if cap - pos < size then pad = cap - pos
  if cap - (head - tail) < pad + size then return -1
  if pad == 0 then return pos
  seq = seq + 1
  store ring (RING_HEADER + pos) Record { u32 pad, Pad, seq }
  store ring 8 (u64 (head + pad))
  0
}

-- The record of body bytes at pos made whole, its padding zero, and
-- published by the store of the head past it.
fn publish ring view byte, pos int, body int = {
  let size = (16 + body + 15) / 16 * 16
  let lo = RING_HEADER + pos + 16 + body
  let hi = RING_HEADER + pos + size
  for k in lo..hi { ring[k] = 0 }
  store ring 8 (load u64 ring 8 + u64 size)
}

-- The resources: an image, straight RGBA8 Display P3 or linear RGBA16Float, rows
-- top down, a font atlas of cells in a row, or a prepared quadratic outline.

fn samename a arr 32 byte, b arr 32 byte -> bool = {
  for i in 0..32 { if a[i] != b[i] then return false }
  true
}

type ResourceKind = enum#u32 NoResource#0 | ImageResource#1 | FontResource#2 | OutlineResource#3 | ColorFontResource#4

const FORMAT_RGBA8 u32 = 1
const FORMAT_RGBA16F u32 = 2

-- struct scene_resource.
type Resource = rec
  kind ResourceKind,
  w u32,
  h u32,
  cellw u32,
  cellh u32,
  first u32,
  count u32,
  format u32,
  size u64,
  hash arr 32 byte

-- The runtime's font as a resource (docs/m4.md 5.2): 95 cells of 8 x 16
-- for code points 32 to 126 in a row, a glyph of 5 x 9 drawn in each one
-- pixel in from the left and three down, RGBA8 white; the
-- hash of the atlas is the name text nodes use.
fn sendfont ch wchan Msg -> arr 32 byte = {
  let obj = try memcreate 49152
  let px = try map obj
  for i in 0..48640 { px[i] = 0 }
  atlas px
  let hash = sha256 px[0..48640]
  let r = Resource { kind = FontResource, format = FORMAT_RGBA8, w = 760, h = 16, cellw = 8, cellh = 16, first = 32, count = 95, size = 48640, hash = hash }
  try sendraw ch (encode Up { kind = MsgResource, resource = r, tag = 1 }) (Some obj)
  hash
}

-- The glyphs of cell/font.c, nine rows of five per code point from the
-- space, "#" a pixel and "/" between rows.
fn atlas px view byte = {
  glyph px 0 "...../...../...../...../...../...../...../...../....."
  glyph px 1 "..#../..#../..#../..#../..#../...../..#../...../....."
  glyph px 2 ".#.#./.#.#./.#.#./...../...../...../...../...../....."
  glyph px 3 ".#.#./.#.#./#####/.#.#./#####/.#.#./.#.#./...../....."
  glyph px 4 "..#../.####/#.#../.###./..#.#/####./..#../...../....."
  glyph px 5 "##.../##..#/...#./..#../.#.../#..##/...##/...../....."
  glyph px 6 ".##../#..#./#.#../.#.../#.#.#/#..#./.##.#/...../....."
  glyph px 7 "..#../..#../.#.../...../...../...../...../...../....."
  glyph px 8 "...#./..#../.#.../.#.../.#.../..#../...#./...../....."
  glyph px 9 ".#.../..#../...#./...#./...#./..#../.#.../...../....."
  glyph px 10 "...../..#../#.#.#/.###./#.#.#/..#../...../...../....."
  glyph px 11 "...../..#../..#../#####/..#../..#../...../...../....."
  glyph px 12 "...../...../...../...../...../..##./..#../.#.../....."
  glyph px 13 "...../...../...../#####/...../...../...../...../....."
  glyph px 14 "...../...../...../...../...../.##../.##../...../....."
  glyph px 15 "....#/...#./...#./..#../.#.../.#.../#..../...../....."
  glyph px 16 ".###./#...#/#..##/#.#.#/##..#/#...#/.###./...../....."
  glyph px 17 "..#../.##../..#../..#../..#../..#../.###./...../....."
  glyph px 18 ".###./#...#/....#/...#./..#../.#.../#####/...../....."
  glyph px 19 "#####/...#./..#../...#./....#/#...#/.###./...../....."
  glyph px 20 "...#./..##./.#.#./#..#./#####/...#./...#./...../....."
  glyph px 21 "#####/#..../####./....#/....#/#...#/.###./...../....."
  glyph px 22 "..##./.#.../#..../####./#...#/#...#/.###./...../....."
  glyph px 23 "#####/....#/...#./..#../.#.../.#.../.#.../...../....."
  glyph px 24 ".###./#...#/#...#/.###./#...#/#...#/.###./...../....."
  glyph px 25 ".###./#...#/#...#/.####/....#/...#./.##../...../....."
  glyph px 26 "...../.##../.##../...../.##../.##../...../...../....."
  glyph px 27 "...../.##../.##../...../.##../..#../.#.../...../....."
  glyph px 28 "...#./..#../.#.../#..../.#.../..#../...#./...../....."
  glyph px 29 "...../...../#####/...../#####/...../...../...../....."
  glyph px 30 ".#.../..#../...#./....#/...#./..#../.#.../...../....."
  glyph px 31 ".###./#...#/....#/...#./..#../...../..#../...../....."
  glyph px 32 ".###./#...#/#.###/#.#.#/#.###/#..../.###./...../....."
  glyph px 33 ".###./#...#/#...#/#####/#...#/#...#/#...#/...../....."
  glyph px 34 "####./#...#/#...#/####./#...#/#...#/####./...../....."
  glyph px 35 ".###./#...#/#..../#..../#..../#...#/.###./...../....."
  glyph px 36 "###../#..#./#...#/#...#/#...#/#..#./###../...../....."
  glyph px 37 "#####/#..../#..../####./#..../#..../#####/...../....."
  glyph px 38 "#####/#..../#..../####./#..../#..../#..../...../....."
  glyph px 39 ".###./#...#/#..../#.###/#...#/#...#/.####/...../....."
  glyph px 40 "#...#/#...#/#...#/#####/#...#/#...#/#...#/...../....."
  glyph px 41 ".###./..#../..#../..#../..#../..#../.###./...../....."
  glyph px 42 "..###/...#./...#./...#./...#./#..#./.##../...../....."
  glyph px 43 "#...#/#..#./#.#../##.../#.#../#..#./#...#/...../....."
  glyph px 44 "#..../#..../#..../#..../#..../#..../#####/...../....."
  glyph px 45 "#...#/##.##/#.#.#/#.#.#/#...#/#...#/#...#/...../....."
  glyph px 46 "#...#/#...#/##..#/#.#.#/#..##/#...#/#...#/...../....."
  glyph px 47 ".###./#...#/#...#/#...#/#...#/#...#/.###./...../....."
  glyph px 48 "####./#...#/#...#/####./#..../#..../#..../...../....."
  glyph px 49 ".###./#...#/#...#/#...#/#.#.#/#..#./.##.#/...../....."
  glyph px 50 "####./#...#/#...#/####./#.#../#..#./#...#/...../....."
  glyph px 51 ".####/#..../#..../.###./....#/....#/####./...../....."
  glyph px 52 "#####/..#../..#../..#../..#../..#../..#../...../....."
  glyph px 53 "#...#/#...#/#...#/#...#/#...#/#...#/.###./...../....."
  glyph px 54 "#...#/#...#/#...#/#...#/#...#/.#.#./..#../...../....."
  glyph px 55 "#...#/#...#/#...#/#.#.#/#.#.#/##.##/#...#/...../....."
  glyph px 56 "#...#/#...#/.#.#./..#../.#.#./#...#/#...#/...../....."
  glyph px 57 "#...#/#...#/.#.#./..#../..#../..#../..#../...../....."
  glyph px 58 "#####/....#/...#./..#../.#.../#..../#####/...../....."
  glyph px 59 ".###./.#.../.#.../.#.../.#.../.#.../.###./...../....."
  glyph px 60 "#..../.#.../.#.../..#../...#./...#./....#/...../....."
  glyph px 61 ".###./...#./...#./...#./...#./...#./.###./...../....."
  glyph px 62 "..#../.#.#./#...#/...../...../...../...../...../....."
  glyph px 63 "...../...../...../...../...../...../#####/...../....."
  glyph px 64 ".#.../..#../...#./...../...../...../...../...../....."
  glyph px 65 "...../...../.###./....#/.####/#...#/.####/...../....."
  glyph px 66 "#..../#..../####./#...#/#...#/#...#/####./...../....."
  glyph px 67 "...../...../.###./#..../#..../#...#/.###./...../....."
  glyph px 68 "....#/....#/.####/#...#/#...#/#...#/.####/...../....."
  glyph px 69 "...../...../.###./#...#/#####/#..../.###./...../....."
  glyph px 70 "..##./.#..#/.#.../###../.#.../.#.../.#.../...../....."
  glyph px 71 "...../...../.####/#...#/#...#/.####/....#/#...#/.###."
  glyph px 72 "#..../#..../####./#...#/#...#/#...#/#...#/...../....."
  glyph px 73 "..#../...../.##../..#../..#../..#../.###./...../....."
  glyph px 74 "...#./...../..##./...#./...#./...#./...#./#..#./.##.."
  glyph px 75 "#..../#..../#..#./#.#../##.../#.#../#..#./...../....."
  glyph px 76 ".##../..#../..#../..#../..#../..#../.###./...../....."
  glyph px 77 "...../...../##.#./#.#.#/#.#.#/#.#.#/#...#/...../....."
  glyph px 78 "...../...../####./#...#/#...#/#...#/#...#/...../....."
  glyph px 79 "...../...../.###./#...#/#...#/#...#/.###./...../....."
  glyph px 80 "...../...../####./#...#/#...#/####./#..../#..../#...."
  glyph px 81 "...../...../.####/#...#/#...#/.####/....#/....#/....#"
  glyph px 82 "...../...../#.##./##..#/#..../#..../#..../...../....."
  glyph px 83 "...../...../.####/#..../.###./....#/####./...../....."
  glyph px 84 ".#.../.#.../###../.#.../.#.../.#..#/..##./...../....."
  glyph px 85 "...../...../#...#/#...#/#...#/#..##/.##.#/...../....."
  glyph px 86 "...../...../#...#/#...#/#...#/.#.#./..#../...../....."
  glyph px 87 "...../...../#...#/#...#/#.#.#/#.#.#/.#.#./...../....."
  glyph px 88 "...../...../#...#/.#.#./..#../.#.#./#...#/...../....."
  glyph px 89 "...../...../#...#/#...#/#...#/.####/....#/#...#/.###."
  glyph px 90 "...../...../#####/...#./..#../.#.../#####/...../....."
  glyph px 91 "...##/..#../..#../.#.../..#../..#../...##/...../....."
  glyph px 92 "..#../..#../..#../..#../..#../..#../..#../...../....."
  glyph px 93 "##.../..#../..#../...#./..#../..#../##.../...../....."
  glyph px 94 "...../...../.#..#/#.#.#/#..#./...../...../...../....."
}

fn glyph px view byte, g int, s str = {
  for r in 0..9 {
    for c in 0..5 {
      if s[r * 6 + c] == 35 then {
        let o = ((3 + r) * 760 + g * 8 + 1 + c) * 4
        px[o] = 255
        px[o + 1] = 255
        px[o + 2] = 255
        px[o + 3] = 255
      }
    }
  }
}
