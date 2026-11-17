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
-- The protocol is cell/scene.h's, spoken in the language by scene
-- (src/scene.g): the messages, the ring of node records and the font.
-- run: clicker: pointer enter node 10 at 60,40, t <ms> ms
-- run: ... one line per pointer and key message of tests/clicker.input
-- run: clicker: 14 pointer messages, 2 key messages; on: 16

-- What a list of apps shows of this program, and the program.
const APP App = App { name = "Clicker", about = "Twelve rects that turn on and off at a click", main = prog main };

fn main = {
  let ring = try memcreate scene.RING_SIZE;
  let bytes = try map ring;
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE };
  let out, inbox = endpoint scene.Msg;
  try sendraw out (encode scene.Up { kind = scene.KIND_RING, tag = 1 }) (Some ring);
  try send out (encode scene.Up { kind = scene.KIND_INFO });
  let reply = try recv inbox;
  let info = try decode scene.Info reply;
  if info.kind != scene.KIND_INFO then panic "clicker: FAILED: opening the scene: run with compositor=0 and the compositor first\n";
  font = scene.sendfont (clone out);
  scene.put bytes scene.Node { id = BACKGROUND_ID, kind = scene.NODE_RECT, w = info.w, h = info.h, color = BACKGROUND } "";
  for i in 0..RECTS { rect bytes i; };
  line bytes 0 0;
  if info.period == 0 then panic "clicker: FAILED: a period of zero\n";
  let frames = int ((4000000000 + info.period / 2) / info.period);
  for f in 0..frames {
    try send out (encode scene.Up { kind = scene.KIND_PRESENT });
    loop {
      let m = try recv inbox;
      let kind = load u32 m 0;
      if kind == scene.KIND_FRAME then { scene.tail = int (try decode scene.Frame m).tail; break; };
      if kind == scene.KIND_POINTER then pointer bytes (try decode scene.Pointer m) else if kind == scene.KIND_KEY then key (try decode scene.Key m) else if kind == scene.KIND_REFUSED then panic "clicker: FAILED: the compositor refused something\n";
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

const CLICKER str = "clicker: ";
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

fn pointer ring view byte, p scene.Pointer = {
  if pointers == 0 then first = p.time;
  pointers = pointers + 1;
  print CLICKER "pointer " (what p.what) " node " p.node " at " p.x "," p.y;
  if p.what == scene.POINTER_DOWN || p.what == scene.POINTER_UP then print " button " p.button;
  if p.what == scene.POINTER_WHEEL then print " steps " p.value;
  print ", t " (p.time / 1000000) " ms\n";
  if p.what == scene.POINTER_DOWN && p.button == scene.BUTTON_LEFT && p.node >= FIRST_RECT && p.node < FIRST_RECT + u32 RECTS then {
    let i = int (p.node - FIRST_RECT);
    on[i] = !on[i];
    rect ring i;
    line ring p.node ((p.time - first + 5000000) / 10000000 * 10);
  };
};

fn key k scene.Key = {
  keys = keys + 1;
  print CLICKER "key " k.code (keyword k.value) " for node " k.node "\n";
};

-- Rect i of the grid, on or off: a node whose unnamed fields are zero.
fn rect ring view byte, i int = scene.put ring scene.Node { id = FIRST_RECT + u32 i, kind = scene.NODE_RECT, x = i32 (40 + i % 4 * 160), y = i32 (60 + i / 4 * 120), w = 120, h = 80, color = (if on[i] then ON else OFF), flags = scene.NODE_INPUT } "";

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
  scene.put ring scene.Node { id = LINE_ID, kind = scene.NODE_TEXT, x = 40, y = 440, color = WHITE, textsize = u32 t.len, resource = font } t[0..t.len];
};

fn digits t ref buffer 64 byte, v int = {
  var d = arr 20 byte;
  var m = 20;
  var x = v;
  loop { m = m - 1; d[m] = digit (x % 10); x = x / 10; if x == 0 then break; };
  for k in m..20 { push t d[k]; };
};

-- The words printed for a pointer message's kind and a key's value.

fn what w u32 -> str = if w == scene.POINTER_ENTER then "enter" else if w == scene.POINTER_LEAVE then "leave" else if w == scene.POINTER_MOVE then "move" else if w == scene.POINTER_DOWN then "down" else if w == scene.POINTER_UP then "up" else if w == scene.POINTER_WHEEL then "wheel" else panic "clicker: FAILED: a pointer message of no kind\n";
fn keyword v u32 -> str = if v == scene.KEY_DOWN then " down" else if v == scene.KEY_UP then " up" else " repeat";

-- The font's name, once scene.sendfont has sent it: what a text node names.
global font arr 32 byte;
