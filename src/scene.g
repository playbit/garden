-- scene: the compositor's protocol in the language (cell/scene.h, docs/m4.md
-- 3), a client's side of it. A client's boot channel to the compositor
-- carries Msg both ways. The protocol's numbers are constants under the
-- header's names, and its messages are recs whose layout is the C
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
type Msg = arr byte;

-- The messages of cell/scene.h, as they cross the boot channel: the
-- leading word says which.

const KIND_RING u32 = 1;
const KIND_RESOURCE u32 = 2;
const KIND_PRESENT u32 = 3;
const KIND_INFO u32 = 4;
const KIND_FRAME u32 = 5;
const KIND_REFUSED u32 = 6;
const KIND_POINTER u32 = 7;
const KIND_KEY u32 = 8;

-- A message to the compositor, struct scene_msg_client: every kind in one
-- layout, the resource's fields for a RESOURCE, and the slot of the object
-- a RING or a RESOURCE brings, whose tag is 1 then. The object itself goes
-- beside the bytes, by sendraw.
type Up = rec
  kind u32,
  reserved u32,
  resource Resource,
  tag byte,
  pad arr 7 byte,
  handle u64;

type Info = rec
  kind u32,
  w u32,
  h u32,
  reserved u32,
  period u64;

type Frame = rec
  kind u32,
  reserved u32,
  frame u64,
  shown u64,
  period u64,
  composite u64,
  tail u64;

const POINTER_ENTER u32 = 1;
const POINTER_LEAVE u32 = 2;
const POINTER_MOVE u32 = 3;
const POINTER_DOWN u32 = 4;
const POINTER_UP u32 = 5;
const POINTER_WHEEL u32 = 6;
const BUTTON_LEFT u32 = 1;

type Pointer = rec
  kind u32,
  what u32,
  node u32,
  button u32,
  x i32,
  y i32,
  value i32,
  buttons u32,
  time u64;

const KEY_UP u32 = 0;
const KEY_DOWN u32 = 1;

type Key = rec
  kind u32,
  node u32,
  code u32,
  value u32,
  modifiers u32,
  reserved u32,
  time u64;

-- The ring of node records, a Memory object the compositor reads: its
-- header, a record's, the node a record carries, and the one writer.

const RING_MAGIC u32 = 0x474E4952;
const RING_SIZE int = 1048576;
const RING_HEADER int = 64;

type Ring = rec
  magic u32,
  size u32,
  head u64,
  pad arr 48 byte;

const RECORD_NODE_PUT u32 = 1;
const RECORD_PAD u32 = 3;

type Record = rec size u32, kind u32, seq u64;

const NODE_RECT u32 = 2;
const NODE_TEXT u32 = 4;
const NODE_INPUT u32 = 2;

type Node = rec
  id u32,
  parent u32,
  kind u32,
  order u32,
  x i32,
  y i32,
  w u32,
  h u32,
  color u32,
  flags u32,
  duration u32,
  easing u32,
  scrollx i32,
  scrolly i32,
  srcx u32,
  srcy u32,
  srcw u32,
  srch u32,
  textsize u32,
  reserved u32,
  resource arr 32 byte;

global seq u64;
global tail int;

-- A record of the node and its text into the ring, padded to 16 behind a
-- padding record when it would cross the end (cell/scene.h): the head is
-- the free-running count of bytes written, the tail the compositor's of
-- bytes read, told in its last Frame, and the store of the head is what
-- publishes the record.
fn put ring view byte, n Node, text str = {
  let body = 112 + text.len;
  let size = (16 + body + 15) / 16 * 16;
  let cap = RING_SIZE - RING_HEADER;
  let head = int (load u64 ring 8);
  var pos = head % cap;
  var pad = 0;
  if cap - pos < size then pad = cap - pos;
  if cap - (head - tail) < pad + size then panic "scene: FAILED: NODE_PUT into the ring\n";
  if pad != 0 then {
    seq = seq + 1;
    store ring (RING_HEADER + pos) Record { u32 pad, RECORD_PAD, seq };
    pos = 0;
  };
  seq = seq + 1;
  store ring (RING_HEADER + pos) Record { u32 size, RECORD_NODE_PUT, seq };
  store ring (RING_HEADER + pos + 16) n;
  for k in 0..text.len { ring[RING_HEADER + pos + 128 + k] = text[k]; };
  let lo = RING_HEADER + pos + 16 + body;
  let hi = RING_HEADER + pos + size;
  for k in lo..hi { ring[k] = 0; };
  store ring 8 (u64 (head + pad + size));
};

-- The font: the runtime's glyphs drawn into an atlas and sent as a
-- resource, whose hash text nodes name.

const RESOURCE_FONT u32 = 2;

-- struct scene_resource.
type Resource = rec
  kind u32,
  w u32,
  h u32,
  cellw u32,
  cellh u32,
  first u32,
  count u32,
  reserved u32,
  size u64,
  hash arr 32 byte;

-- The runtime's font as a resource (docs/m4.md 5.2): 95 cells of 8 x 16
-- for code points 32 to 126 in a row, a glyph of 5 x 9 drawn in each one
-- pixel in from the left and three down, RGBA8 premultiplied white; the
-- hash of the atlas is the name text nodes use.
fn sendfont ch wchan Msg -> arr 32 byte = {
  let obj = try memcreate 49152;
  let px = try map obj;
  for i in 0..48640 { px[i] = 0; };
  atlas px;
  let hash = sha256 px[0..48640];
  let r = Resource { kind = RESOURCE_FONT, w = 760, h = 16, cellw = 8, cellh = 16, first = 32, count = 95, size = 48640, hash = hash };
  try sendraw ch (encode Up { kind = KIND_RESOURCE, resource = r, tag = 1 }) (Some obj);
  hash;
};

-- The glyphs of cell/font.c, nine rows of five per code point from the
-- space, "#" a pixel and "/" between rows.
fn atlas px view byte = {
  glyph px 0 "...../...../...../...../...../...../...../...../.....";
  glyph px 1 "..#../..#../..#../..#../..#../...../..#../...../.....";
  glyph px 2 ".#.#./.#.#./.#.#./...../...../...../...../...../.....";
  glyph px 3 ".#.#./.#.#./#####/.#.#./#####/.#.#./.#.#./...../.....";
  glyph px 4 "..#../.####/#.#../.###./..#.#/####./..#../...../.....";
  glyph px 5 "##.../##..#/...#./..#../.#.../#..##/...##/...../.....";
  glyph px 6 ".##../#..#./#.#../.#.../#.#.#/#..#./.##.#/...../.....";
  glyph px 7 "..#../..#../.#.../...../...../...../...../...../.....";
  glyph px 8 "...#./..#../.#.../.#.../.#.../..#../...#./...../.....";
  glyph px 9 ".#.../..#../...#./...#./...#./..#../.#.../...../.....";
  glyph px 10 "...../..#../#.#.#/.###./#.#.#/..#../...../...../.....";
  glyph px 11 "...../..#../..#../#####/..#../..#../...../...../.....";
  glyph px 12 "...../...../...../...../...../..##./..#../.#.../.....";
  glyph px 13 "...../...../...../#####/...../...../...../...../.....";
  glyph px 14 "...../...../...../...../...../.##../.##../...../.....";
  glyph px 15 "....#/...#./...#./..#../.#.../.#.../#..../...../.....";
  glyph px 16 ".###./#...#/#..##/#.#.#/##..#/#...#/.###./...../.....";
  glyph px 17 "..#../.##../..#../..#../..#../..#../.###./...../.....";
  glyph px 18 ".###./#...#/....#/...#./..#../.#.../#####/...../.....";
  glyph px 19 "#####/...#./..#../...#./....#/#...#/.###./...../.....";
  glyph px 20 "...#./..##./.#.#./#..#./#####/...#./...#./...../.....";
  glyph px 21 "#####/#..../####./....#/....#/#...#/.###./...../.....";
  glyph px 22 "..##./.#.../#..../####./#...#/#...#/.###./...../.....";
  glyph px 23 "#####/....#/...#./..#../.#.../.#.../.#.../...../.....";
  glyph px 24 ".###./#...#/#...#/.###./#...#/#...#/.###./...../.....";
  glyph px 25 ".###./#...#/#...#/.####/....#/...#./.##../...../.....";
  glyph px 26 "...../.##../.##../...../.##../.##../...../...../.....";
  glyph px 27 "...../.##../.##../...../.##../..#../.#.../...../.....";
  glyph px 28 "...#./..#../.#.../#..../.#.../..#../...#./...../.....";
  glyph px 29 "...../...../#####/...../#####/...../...../...../.....";
  glyph px 30 ".#.../..#../...#./....#/...#./..#../.#.../...../.....";
  glyph px 31 ".###./#...#/....#/...#./..#../...../..#../...../.....";
  glyph px 32 ".###./#...#/#.###/#.#.#/#.###/#..../.###./...../.....";
  glyph px 33 ".###./#...#/#...#/#####/#...#/#...#/#...#/...../.....";
  glyph px 34 "####./#...#/#...#/####./#...#/#...#/####./...../.....";
  glyph px 35 ".###./#...#/#..../#..../#..../#...#/.###./...../.....";
  glyph px 36 "###../#..#./#...#/#...#/#...#/#..#./###../...../.....";
  glyph px 37 "#####/#..../#..../####./#..../#..../#####/...../.....";
  glyph px 38 "#####/#..../#..../####./#..../#..../#..../...../.....";
  glyph px 39 ".###./#...#/#..../#.###/#...#/#...#/.####/...../.....";
  glyph px 40 "#...#/#...#/#...#/#####/#...#/#...#/#...#/...../.....";
  glyph px 41 ".###./..#../..#../..#../..#../..#../.###./...../.....";
  glyph px 42 "..###/...#./...#./...#./...#./#..#./.##../...../.....";
  glyph px 43 "#...#/#..#./#.#../##.../#.#../#..#./#...#/...../.....";
  glyph px 44 "#..../#..../#..../#..../#..../#..../#####/...../.....";
  glyph px 45 "#...#/##.##/#.#.#/#.#.#/#...#/#...#/#...#/...../.....";
  glyph px 46 "#...#/#...#/##..#/#.#.#/#..##/#...#/#...#/...../.....";
  glyph px 47 ".###./#...#/#...#/#...#/#...#/#...#/.###./...../.....";
  glyph px 48 "####./#...#/#...#/####./#..../#..../#..../...../.....";
  glyph px 49 ".###./#...#/#...#/#...#/#.#.#/#..#./.##.#/...../.....";
  glyph px 50 "####./#...#/#...#/####./#.#../#..#./#...#/...../.....";
  glyph px 51 ".####/#..../#..../.###./....#/....#/####./...../.....";
  glyph px 52 "#####/..#../..#../..#../..#../..#../..#../...../.....";
  glyph px 53 "#...#/#...#/#...#/#...#/#...#/#...#/.###./...../.....";
  glyph px 54 "#...#/#...#/#...#/#...#/#...#/.#.#./..#../...../.....";
  glyph px 55 "#...#/#...#/#...#/#.#.#/#.#.#/##.##/#...#/...../.....";
  glyph px 56 "#...#/#...#/.#.#./..#../.#.#./#...#/#...#/...../.....";
  glyph px 57 "#...#/#...#/.#.#./..#../..#../..#../..#../...../.....";
  glyph px 58 "#####/....#/...#./..#../.#.../#..../#####/...../.....";
  glyph px 59 ".###./.#.../.#.../.#.../.#.../.#.../.###./...../.....";
  glyph px 60 "#..../.#.../.#.../..#../...#./...#./....#/...../.....";
  glyph px 61 ".###./...#./...#./...#./...#./...#./.###./...../.....";
  glyph px 62 "..#../.#.#./#...#/...../...../...../...../...../.....";
  glyph px 63 "...../...../...../...../...../...../#####/...../.....";
  glyph px 64 ".#.../..#../...#./...../...../...../...../...../.....";
  glyph px 65 "...../...../.###./....#/.####/#...#/.####/...../.....";
  glyph px 66 "#..../#..../####./#...#/#...#/#...#/####./...../.....";
  glyph px 67 "...../...../.###./#..../#..../#...#/.###./...../.....";
  glyph px 68 "....#/....#/.####/#...#/#...#/#...#/.####/...../.....";
  glyph px 69 "...../...../.###./#...#/#####/#..../.###./...../.....";
  glyph px 70 "..##./.#..#/.#.../###../.#.../.#.../.#.../...../.....";
  glyph px 71 "...../...../.####/#...#/#...#/.####/....#/#...#/.###.";
  glyph px 72 "#..../#..../####./#...#/#...#/#...#/#...#/...../.....";
  glyph px 73 "..#../...../.##../..#../..#../..#../.###./...../.....";
  glyph px 74 "...#./...../..##./...#./...#./...#./...#./#..#./.##..";
  glyph px 75 "#..../#..../#..#./#.#../##.../#.#../#..#./...../.....";
  glyph px 76 ".##../..#../..#../..#../..#../..#../.###./...../.....";
  glyph px 77 "...../...../##.#./#.#.#/#.#.#/#.#.#/#...#/...../.....";
  glyph px 78 "...../...../####./#...#/#...#/#...#/#...#/...../.....";
  glyph px 79 "...../...../.###./#...#/#...#/#...#/.###./...../.....";
  glyph px 80 "...../...../####./#...#/#...#/####./#..../#..../#....";
  glyph px 81 "...../...../.####/#...#/#...#/.####/....#/....#/....#";
  glyph px 82 "...../...../#.##./##..#/#..../#..../#..../...../.....";
  glyph px 83 "...../...../.####/#..../.###./....#/####./...../.....";
  glyph px 84 ".#.../.#.../###../.#.../.#.../.#..#/..##./...../.....";
  glyph px 85 "...../...../#...#/#...#/#...#/#..##/.##.#/...../.....";
  glyph px 86 "...../...../#...#/#...#/#...#/.#.#./..#../...../.....";
  glyph px 87 "...../...../#...#/#...#/#.#.#/#.#.#/.#.#./...../.....";
  glyph px 88 "...../...../#...#/.#.#./..#../.#.#./#...#/...../.....";
  glyph px 89 "...../...../#...#/#...#/#...#/.####/....#/#...#/.###.";
  glyph px 90 "...../...../#####/...#./..#../.#.../#####/...../.....";
  glyph px 91 "...##/..#../..#../.#.../..#../..#../...##/...../.....";
  glyph px 92 "..#../..#../..#../..#../..#../..#../..#../...../.....";
  glyph px 93 "##.../..#../..#../...#./..#../..#../##.../...../.....";
  glyph px 94 "...../...../.#..#/#.#.#/#..#./...../...../...../.....";
};

fn glyph px view byte, g int, s str = {
  for r in 0..9 {
    for c in 0..5 {
      if s[r * 6 + c] == 35 then {
        let o = ((3 + r) * 760 + g * 8 + 1 + c) * 4;
        px[o] = 255;
        px[o + 1] = 255;
        px[o + 2] = 255;
        px[o + 3] = 255;
      };
    };
  };
};
