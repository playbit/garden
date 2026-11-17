-- tests.framebuffer: the twin of tests/framebuffer.c (docs/m4.md 2, 6), the
-- smallest holder of the Display in the language. With compositor=0 it
-- finds the Display in the first message on its boot endpoint and the
-- Input in the second, each in the slot of its kind (cell/sys.h, struct
-- sys_boot_message), maps both frame buffers, and for FRAMES frames paints
-- the buffer the display is not showing, presents it and waits for the
-- frame event, printing the input records that come before it. The picture
-- is the C twin's: two discs swinging around the middle on circles, one
-- slow and one fast the other way, over a dim gradient, so that frames=<n>
-- gives the same hashes. The first three frames are reported one by one,
-- the rest as a summary.
-- ./run.sh compositor=0 input=tests/framebuffer.input frames=3
-- _build/tests/framebuffer.g.bin
-- run: framebuffer: the Display and the Input are held
-- run: framebuffer: 1280x800, a frame every 16666 us, pitch 5120
-- run: framebuffer: frame 1 shown, the paint took <us> us, the present <us> us
-- run: ... the input records of tests/framebuffer.input, then the summary

fn main = {
  let out, boot = endpoint Boot;
  let shown = frames Shown;
  let records = inputs Record;
  let dm = try recv boot;
  if dm.kind != BOOT_DISPLAY then fail "the first message is not the Display";
  assert dm.display;
  let im = try recv boot;
  if im.kind != BOOT_INPUT then fail "the second message is not the Input";
  assert im.input;
  print "framebuffer: the Display and the Input are held\n";
  let m = try displayinfo Mode dm.display;
  let b0 = try displaymap dm.display 0;
  let b1 = try displaymap dm.display 1;
  print "framebuffer: " m.w "x" m.h ", a frame every " (m.period / 1000) " us, pitch " m.pitch "\n";
  let freq = hz ();
  var last = u64 0;
  var intervals = Stat { };
  var paints = Stat { };
  var presents = Stat { };
  for f in 0..FRAMES {
    let t0 = ticks ();
    if f % 2 == 0 then paint b0 m f else paint b1 m f;
    let t1 = ticks ();
    let n = try displaypresent dm.display (f % 2);
    let t2 = ticks ();
    var s = Shown { };
    var got = false;
    while !got { select { recv records r => say r; recv shown v => { s = v; got = true; }; }; };
    if s.frame != u64 n then fail "the frame event names another frame";
    let paintus = (t1 - t0) * 1000000 / freq;
    let presentus = (t2 - t1) * 1000000 / freq;
    add paints paintus;
    add presents presentus;
    if last != 0 then add intervals (int ((s.when - last) / 1000));
    if f < REPORTED then {
      if last != 0 then print "framebuffer: frame " s.frame " shown, +" ((s.when - last) / 1000) " us, the paint took " paintus " us, the present " presentus " us\n" else print "framebuffer: frame " s.frame " shown, the paint took " paintus " us, the present " presentus " us\n";
    };
    last = s.when;
  };
  print "framebuffer: " FRAMES " frames shown\n";
  report "intervals between frames" intervals;
  report "paints" paints;
  report "presents" presents;
  exit 0;
};

-- five seconds at 60 Hz
const FRAMES int = 300;

-- frames reported one by one
const REPORTED int = 3;

fn fail what view byte = { print "framebuffer: FAILED: " what "\n"; exit 1; };

-- The boot message, struct sys_boot_message: its fields, then the
-- capability in the slot of its kind.
type Boot = rec
  kind u32,
  cell u32,
  code int,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  display opt cap Display,
  input opt cap Input,
  memory opt cap Memory,
  send opt wchan arr byte,
  recv opt rchan arr byte,
  gpusend opt wchan arr byte,
  gpurecv opt rchan arr byte;

const BOOT_DISPLAY u32 = 1;
const BOOT_INPUT u32 = 4;

-- What DISPLAY_INFO says, struct sys_display_info.
type Mode = rec
  w u32,
  h u32,
  pitch u32,
  format u32,
  period u64,
  frame u64,
  shown u64;

-- A frame event: the frame, when it was shown, the period.
type Shown = rec frame u64, when u64, period u64;

-- An input record, struct sys_input.
type Record = rec
  kind u32,
  code u32,
  value i32,
  x i32,
  y i32,
  reserved u32,
  time u64;

const INPUT_MOVE u32 = 1;
const INPUT_BUTTON u32 = 2;
const INPUT_WHEEL u32 = 3;
const INPUT_KEY u32 = 4;

-- An input record, as the holder sees it: what, where, and when.
fn say r Record = {
  print "framebuffer: input: ";
  if r.kind == INPUT_MOVE then print "move" else if r.kind == INPUT_BUTTON then {
    if r.value != 0 then print "button down " else print "button up ";
  } else if r.kind == INPUT_WHEEL then {
    if r.code == 0 then print "wheel " else print "wheel sideways ";
  } else if r.kind == INPUT_KEY then {
    if r.value == 1 then print "key down " else if r.value == 0 then print "key up " else print "key repeat ";
  } else fail "an input record of no kind";
  if r.kind == INPUT_BUTTON || r.kind == INPUT_KEY then print r.code else if r.kind == INPUT_WHEEL then print r.value;
  print " at " r.x "," r.y ", t " (r.time / 1000000) " ms\n";
};

type Stat = rec
  min int,
  max int,
  sum int,
  n int;

fn add s ref Stat, v int = {
  if s.n == 0 || v < s.min then s.min = v;
  if v > s.max then s.max = v;
  s.sum = s.sum + v;
  s.n = s.n + 1;
};

fn report what view byte, s Stat = print "framebuffer: " what ": min " s.min ", mean " (if s.n == 0 then 0 else s.sum / s.n) ", max " s.max " us over " s.n "\n";

-- Frame f: the gradient, then the slow disc, then the fast one, as bytes
-- of XRGB8888, blue first.
fn paint p view byte, m Mode, f int = {
  let w = int m.w;
  let h = int m.h;
  let pitch = int m.pitch;
  for y in 0..h {
    let g = byte (16 + y * 48 / h);
    let row = y * pitch;
    for x in 0..w {
      let o = row + x * 4;
      p[o] = 40;
      p[o + 1] = g;
      p[o + 2] = byte (16 + x * 48 / w);
      p[o + 3] = 0xFF;
    };
  };
  let slow = 2 * PI * f32 f / 120;
  let fast = -2 * PI * f32 f / 40;
  let cx = w / 2;
  let cy = h / 2;
  let big = h / 3;
  let small = h / 6;
  let sx = cx + trunc (float (f32 big * cosine slow));
  let sy = cy + trunc (float (f32 big * sine slow));
  disc p m sx sy (h / 12) 0x40 0xC0 0xF0;
  disc p m (sx + trunc (float (f32 small * cosine fast))) (sy + trunc (float (f32 small * sine fast))) (h / 24) 0xF0 0xC0 0x40;
};

-- A disc of radius r at (cx, cy) in the colour blue, green, red, over
-- what is there.
fn disc p view byte, m Mode, cx int, cy int, r int, b byte, g byte, red byte = {
  let w = int m.w;
  let h = int m.h;
  for y in cy - r..cy + r + 1 {
    if y >= 0 && y < h then {
      for x in cx - r..cx + r + 1 {
        let dx = x - cx;
        let dy = y - cy;
        if x >= 0 && x < w && dx * dx + dy * dy <= r * r then {
          let o = y * int m.pitch + x * 4;
          p[o] = b;
          p[o + 1] = g;
          p[o + 2] = red;
          p[o + 3] = 0xFF;
        };
      };
    };
  };
};

const PI f32 = 3.14159265;

-- sin of x in radians: x reduced to [-pi, pi], then folded onto
-- [-pi/2, pi/2], where the series to the ninth power is good to a
-- millionth; the C twin's, in f32, step for step.
fn sine x f32 -> f32 = {
  var v = x;
  while v > PI { v = v - 2 * PI; };
  while v < -PI { v = v + 2 * PI; };
  if v > PI / 2 then v = PI - v else if v < -PI / 2 then v = -PI - v;
  let x2 = v * v;
  v * (1 - x2 / 6 * (1 - x2 / 20 * (1 - x2 / 42 * (1 - x2 / 72))));
};

fn cosine x f32 -> f32 = sine (x + 1.57079633);
