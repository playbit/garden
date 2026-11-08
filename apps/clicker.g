-- apps/clicker.g: the twin of apps/clicker.c (docs/m5.md 6), the second app
-- in the language (docs/lang_plan.md A6c). A compositor client: twelve
-- rects that ask for input in a tile; a click turns one on or off, and a
-- text line under them says which was clicked last and when, from the
-- message's time. Every pointer and key message it gets is printed, so
-- that a scripted run's console is a transcript and its frames are the
-- state; it presents once per frame for four seconds of the display's
-- period, 240 frames at 60 Hz, 480 at 120, then exits.
-- ./run.sh compositor=0 input=apps/clicker.input frames=250
-- _build/apps/compositor.bin _build/apps/clicker.g.bin
-- The protocol is cell/scene.h's, spoken here in the language: the
-- messages are recs whose layout is the C structs', sent as their bytes
-- on the boot channel (endpoint arr byte, encode, send, and sendraw where
-- a capability goes with the message) and received as bytes that decode
-- verifies per kind after the leading word is read; the ring of node
-- records is a Memory object written with store at the ring's head.
-- The font is the runtime's (cell/font.c), drawn here from a copy of its
-- glyph table, since cell_font sends through the C scene library's own
-- channel: the one piece of the runtime this twin had to carry.
-- run: clicker: pointer enter node 10 at 60,40, t <ms> ms
-- run: ... one line per pointer and key message of apps/clicker.input
-- run: clicker: 14 pointer messages, 2 key messages; on: 16
type Ring = rec
  magic u32,
  size u32,
  head u64,
  tail u64,
  pad fix 40 byte;
type Record = rec size u32, kind u32, seq u64;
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
  resource fix 32 byte;
type Kind = rec kind u32;
type Info = rec
  kind u32,
  w u32,
  h u32,
  reserved u32,
  period u64;
type Resource = rec
  kind u32,
  reserved u32,
  rkind u32,
  w u32,
  h u32,
  cellw u32,
  cellh u32,
  first u32,
  count u32,
  reserved2 u32,
  size u64,
  hash fix 32 byte;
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
type Key = rec
  kind u32,
  node u32,
  code u32,
  value u32,
  modifiers u32,
  reserved u32,
  time u64;
global on fix 12 bool;
global pointers int;
global keys int;
global first u64;
global seq u64;
global font fix 32 byte;
fn main = {
  let ring = memcreate 1048576;
  let bytes = map ring;
  store bytes 0 Ring { 0x474E4952, 1048576, 0, 0, fix 40 byte };
  let out, inbox = endpoint arr byte;
  try sendraw out (encode Kind { 1 }) (Some ring);
  try send out (encode Info { 4, 0, 0, 0, 0 });
  let reply = try recv inbox;
  let info = try decode Info reply;
  if info.kind != 4 then panic "clicker: FAILED: opening the scene: run with compositor=0 and the compositor first\n";
  font = sendfont (clone out);
  put bytes Node { 1, 0, 2, 0, 0, 0, info.w, info.h, 0xFF202428, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, fix 32 byte } "";
  for i in 0..12 { rect bytes i; };
  line bytes 0 0;
  if info.period == 0 then panic "clicker: FAILED: a period of zero\n";
  let frames = int ((4000000000 + info.period / 2) / info.period);
  for f in 0..frames {
    try send out (encode Kind { 3 });
    loop {
      let m = try recv inbox;
      let kind = load u32 m 0;
      if kind == 5 then break;
      if kind == 7 then pointer bytes (try decode Pointer m) else if kind == 8 then key (try decode Key m) else if kind == 6 then panic "clicker: FAILED: the compositor refused something\n";
    };
  };
  print "clicker: " pointers " pointer messages, " keys " key messages; on:";
  for i in 0..12 { if on[i] then print " " (10 + i); };
  print "\n";
  exit 0;
};
-- A record of the node and its text into the ring, padded to 16 behind a
-- padding record when it would cross the end (cell/scene.h): the head is
-- the free-running count of bytes written, the tail the compositor's of
-- bytes read, and the store of the head is what publishes the record.
fn put ring view byte, n Node, text view byte = {
  let body = 112 + text.len;
  let size = (16 + body + 15) / 16 * 16;
  let cap = 1048512;
  let head = int (load u64 ring 8);
  let tail = int (load u64 ring 16);
  var pos = head % cap;
  var pad = 0;
  if cap - pos < size then pad = cap - pos;
  if cap - (head - tail) < pad + size then panic "clicker: FAILED: NODE_PUT into the ring\n";
  if pad != 0 then { seq = seq + 1; store ring (64 + pos) Record { u32 pad, 3, seq }; pos = 0; };
  seq = seq + 1;
  store ring (64 + pos) Record { u32 size, 1, seq };
  store ring (64 + pos + 16) n;
  for k in 0..text.len { ring[64 + pos + 128 + k] = text[k]; };
  let lo = 64 + pos + 16 + body;
  let hi = 64 + pos + size;
  for k in lo..hi { ring[k] = 0; };
  store ring 8 (u64 (head + pad + size));
};
-- Rect i of the grid, on or off.
fn rect ring view byte, i int = put ring Node { u32 (10 + i), 0, 2, 0, i32 (40 + i % 4 * 160), i32 (60 + i / 4 * 120), 120, 80, (if on[i] then 0xFF40C080 else 0xFF505860), 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, fix 32 byte } "";
-- The line under the grid: which rect was clicked last and when, from the
-- first pointer message, to 10 ms, so that a scripted boot's frames hash
-- the same as the last boot's.
fn line ring view byte, id u32, when u64 = {
  var t = bound 64 byte;
  for c in "clicked: " { push t c; };
  if id == 0 then {
    for c in "none" { push t c; };
  } else {
    digits t (int id);
    for c in " at +" { push t c; };
    digits t (int when);
    for c in " ms" { push t c; };
  };
  put ring Node { 2, 0, 4, 0, 40, 440, 0, 0, 0xFFFFFFFF, 0, 0, 0, 0, 0, 0, 0, 0, 0, u32 t.len, 0, font } t[0..t.len];
};
fn digits t ref bound 64 byte, v int = {
  var d = fix 20 byte;
  var m = 20;
  var x = v;
  loop { m = m - 1; d[m] = digit (x % 10); x = x / 10; if x == 0 then break; };
  for k in m..20 { push t d[k]; };
};
fn what w u32 -> view byte = if w == 1 then "enter" else if w == 2 then "leave" else if w == 3 then "move" else if w == 4 then "down" else if w == 5 then "up" else if w == 6 then "wheel" else panic "clicker: FAILED: a pointer message of no kind\n";
fn keyword v u32 -> view byte = if v == 1 then " down" else if v == 0 then " up" else " repeat";
fn pointer ring view byte, p Pointer = {
  if pointers == 0 then first = p.time;
  pointers = pointers + 1;
  print "clicker: pointer " (what p.what) " node " p.node " at " p.x "," p.y;
  if p.what == 4 || p.what == 5 then print " button " p.button;
  if p.what == 6 then print " steps " p.value;
  print ", t " (p.time / 1000000) " ms\n";
  if p.what == 4 && p.button == 1 && p.node >= 10 && p.node < 22 then {
    let i = int (p.node - 10);
    on[i] = !on[i];
    rect ring i;
    line ring p.node ((p.time - first + 5000000) / 10000000 * 10);
  };
};
fn key k Key = {
  keys = keys + 1;
  print "clicker: key " k.code (keyword k.value) " for node " k.node "\n";
};
-- The runtime's font as a resource (docs/m4.md 5.2): 95 cells of 8 x 16
-- for code points 32 to 126 in a row, a glyph of 5 x 9 drawn in each one
-- pixel in from the left and three down, RGBA8 premultiplied white; the
-- hash of the atlas is the name text nodes use.
fn sendfont ch wchan arr byte -> fix 32 byte = {
  let obj = memcreate 49152;
  let px = map obj;
  for i in 0..48640 { px[i] = 0; };
  atlas px;
  let hash = sha256 px[0..48640];
  try sendraw ch (encode Resource { 2, 0, 2, 760, 16, 8, 16, 32, 95, 0, 48640, hash }) (Some obj);
  hash;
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
