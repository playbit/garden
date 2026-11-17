-- tests.clicker: the twin of tests/clicker.c (docs/m5.md 6), the second app
-- in the language (docs/lang_plan.md A6c, A6d, A6e). A compositor client: twelve
-- rects that ask for input in a tile; a click turns one on or off, and a
-- text line under them says which was clicked last and when, from the
-- message's time. Every pointer and key message it gets is printed, so
-- that a scripted run's console is a transcript and its frames are the
-- state; it presents once per frame for four seconds of the display's
-- period, 240 frames at 60 Hz, 480 at 120, then exits.
-- ./run.sh compositor=0 gpu=2 input=tests/clicker.input frames=250
-- _build/apps/compositor.g.bin _build/tests/clicker.g.bin _build/apps/gpu.bin
-- The protocol is cell/scene.h's, spoken here in the language: its numbers
-- are constants under the header's names, the messages are recs whose
-- layout is the C structs', built by naming the fields that matter (the
-- rest are zero, as the C memsets them), sent as their bytes on the boot
-- channel (endpoint scene.Msg, encode, send, and sendraw where a
-- capability goes with the message) and received as bytes that decode
-- verifies per kind after the leading word is read; the ring of node
-- records is a Memory object written with store at the ring's head.
-- The font is the runtime's (cell/font.c), drawn here from a copy of its
-- glyph table, since cell_font sends through the C scene library's own
-- channel: the one piece of the runtime this twin had to carry.
-- run: clicker: pointer enter node 10 at 60,40, t <ms> ms
-- run: ... one line per pointer and key message of tests/clicker.input
-- run: clicker: 14 pointer messages, 2 key messages; on: 16

-- What a list of apps shows of this program, and the program.
const APP App = App { name = "Clicker", about = "Twelve rects that turn on and off at a click", main = prog main };

fn main = {
  let ring = try memcreate RING_SIZE;
  let bytes = try map ring;
  store bytes 0 Ring { magic = RING_MAGIC, size = u32 RING_SIZE };
  let out, inbox = endpoint scene.Msg;
  try sendraw out (encode Up { kind = KIND_RING, tag = 1 }) (Some ring);
  try send out (encode Up { kind = KIND_INFO });
  let reply = try recv inbox;
  let info = try decode Info reply;
  if info.kind != KIND_INFO then panic "clicker: FAILED: opening the scene: run with compositor=0 and the compositor first\n";
  font = sendfont (clone out);
  put bytes Node { id = BACKGROUND_ID, kind = NODE_RECT, w = info.w, h = info.h, color = BACKGROUND } "";
  for i in 0..RECTS { rect bytes i; };
  line bytes 0 0;
  if info.period == 0 then panic "clicker: FAILED: a period of zero\n";
  let frames = int ((4000000000 + info.period / 2) / info.period);
  for f in 0..frames {
    try send out (encode Up { kind = KIND_PRESENT });
    loop {
      let m = try recv inbox;
      let kind = load u32 m 0;
      if kind == KIND_FRAME then { tail = int (try decode Frame m).tail; break; };
      if kind == KIND_POINTER then pointer bytes (try decode Pointer m) else if kind == KIND_KEY then key (try decode Key m) else if kind == KIND_REFUSED then panic "clicker: FAILED: the compositor refused something\n";
    };
  };
  print CLICKER pointers " pointer messages, " keys " key messages; on:";
  for i in 0..RECTS { if on[i] then print " " (int FIRST_RECT + i); };
  print "\n";
  exit 0;
};

-- The app: twelve rects in a grid and a line of text under them, what
-- a pointer or a key message does to them, and what is counted for the
-- last line.

const CLICKER arr byte = "clicker: ";
const RECTS int = 12;
const FIRST_RECT u32 = 10;
const BACKGROUND_ID u32 = 1;
const LINE_ID u32 = 2;
const BACKGROUND u32 = 0xFF202428;
const OFF u32 = 0xFF505860;
const ON u32 = 0xFF40C080;
const WHITE u32 = 0xFFFFFFFF;

global on arr RECTS bool;
global pointers int;
global keys int;
global first u64;

fn pointer ring view byte, p Pointer = {
  if pointers == 0 then first = p.time;
  pointers = pointers + 1;
  print CLICKER "pointer " (what p.what) " node " p.node " at " p.x "," p.y;
  if p.what == POINTER_DOWN || p.what == POINTER_UP then print " button " p.button;
  if p.what == POINTER_WHEEL then print " steps " p.value;
  print ", t " (p.time / 1000000) " ms\n";
  if p.what == POINTER_DOWN && p.button == BUTTON_LEFT && p.node >= FIRST_RECT && p.node < FIRST_RECT + u32 RECTS then {
    let i = int (p.node - FIRST_RECT);
    on[i] = !on[i];
    rect ring i;
    line ring p.node ((p.time - first + 5000000) / 10000000 * 10);
  };
};

fn key k Key = {
  keys = keys + 1;
  print CLICKER "key " k.code (keyword k.value) " for node " k.node "\n";
};

-- Rect i of the grid, on or off: a node whose unnamed fields are zero.
fn rect ring view byte, i int = put ring Node { id = FIRST_RECT + u32 i, kind = NODE_RECT, x = i32 (40 + i % 4 * 160), y = i32 (60 + i / 4 * 120), w = 120, h = 80, color = (if on[i] then ON else OFF), flags = NODE_INPUT } "";

-- The line under the grid: which rect was clicked last and when, from the
-- first pointer message, to 10 ms, so that a scripted boot's frames hash
-- the same as the last boot's.
fn line ring view byte, id u32, when u64 = {
  var t = buffer 64 byte;
  for c in "clicked: " { push t c; };
  if id == 0 then {
    for c in "none" { push t c; };
  } else {
    digits t (int id);
    for c in " at +" { push t c; };
    digits t (int when);
    for c in " ms" { push t c; };
  };
  put ring Node { id = LINE_ID, kind = NODE_TEXT, x = 40, y = 440, color = WHITE, textsize = u32 t.len, resource = font } t[0..t.len];
};

fn digits t ref buffer 64 byte, v int = {
  var d = arr 20 byte;
  var m = 20;
  var x = v;
  loop { m = m - 1; d[m] = digit (x % 10); x = x / 10; if x == 0 then break; };
  for k in m..20 { push t d[k]; };
};

-- The messages of cell/scene.h, as they cross the boot channel: the
-- leading word says which, and the pointer's and the key's values have
-- the words that are printed for them.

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

fn what w u32 -> view byte = if w == POINTER_ENTER then "enter" else if w == POINTER_LEAVE then "leave" else if w == POINTER_MOVE then "move" else if w == POINTER_DOWN then "down" else if w == POINTER_UP then "up" else if w == POINTER_WHEEL then "wheel" else panic "clicker: FAILED: a pointer message of no kind\n";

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

fn keyword v u32 -> view byte = if v == KEY_DOWN then " down" else if v == KEY_UP then " up" else " repeat";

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
fn put ring view byte, n Node, text view byte = {
  let body = 112 + text.len;
  let size = (16 + body + 15) / 16 * 16;
  let cap = RING_SIZE - RING_HEADER;
  let head = int (load u64 ring 8);
  var pos = head % cap;
  var pad = 0;
  if cap - pos < size then pad = cap - pos;
  if cap - (head - tail) < pad + size then panic "clicker: FAILED: NODE_PUT into the ring\n";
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

global font arr 32 byte;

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
fn sendfont ch wchan scene.Msg -> arr 32 byte = {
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

fn glyph px view byte, g int, s view byte = {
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
