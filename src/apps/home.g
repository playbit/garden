-- apps.home: the first Garden Home, a placeholder (docs/vzrun.md 9). A
-- client of the compositor that a root's line names with home=, which
-- init starts beside the root's roles under the label home: lines of text
-- that say what this is and how to give an agent the tools of the Mac's
-- garden mcp, which is how a person does anything here until there is a
-- home to do it in. It draws once, again when its tile changes size, and
-- stays. It is no app of a list of apps, as the compositor is none: a
-- root starts it, and nothing else does.
-- _build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1 gpu=3
-- _build/apps/compositor.g.bin _build/apps/gateway.bin _build/apps/home.g.bin
-- _build/apps/gpu.bin, then garden shot and garden halt: the home stays, so
-- a run without a gateway to halt it lasts until vzrun's timeout.

fn main = {
  let ring = try memcreate scene.RING_SIZE;
  let bytes = try map ring;
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE };
  let out, inbox = endpoint scene.Msg;
  try sendraw out (encode scene.Up { kind = scene.KIND_RING, tag = 1 }) (Some ring);
  try send out (encode scene.Up { kind = scene.KIND_INFO });
  let reply = try recv inbox;
  let info = try decode scene.Info reply;
  if info.kind != scene.KIND_INFO then panic "home: FAILED: opening the scene: home is a client of the compositor\n";
  font = scene.sendfont (clone out);
  background bytes info.w info.h;
  line bytes 0 PLAIN "Garden Home";
  line bytes 2 PLAIN "Garden is running. Nothing else is, yet: this screen stands where Garden Home will be.";
  line bytes 4 PLAIN "An agent drives Garden, through the tools of the Model Context Protocol. To give them to";
  line bytes 5 PLAIN "Claude Code, run this in a terminal on this Mac, with the path of your copy of Garden.app:";
  line bytes 7 COMMAND "    claude mcp add garden -- /Applications/Garden.app/Contents/MacOS/garden mcp";
  line bytes 9 PLAIN "Then ask the agent what is on Garden's screen, what runs here, or to show you and change";
  line bytes 10 PLAIN "the source Garden is made of, or to write a program, build it and run it here.";
  line bytes 12 QUIET "Everything Garden keeps is in its profile on this Mac: ~/.garden, unless it was given another.";
  try send out (encode scene.Up { kind = scene.KIND_PRESENT });
  print "home: on screen\n";
  loop {
    let m = try recv inbox;
    let kind = load u32 m 0;
    if kind == scene.KIND_FRAME then scene.tail = int (try decode scene.Frame m).tail else if kind == scene.KIND_INFO then {
      let size = try decode scene.Info m;
      background bytes size.w size.h;
      try send out (encode scene.Up { kind = scene.KIND_PRESENT });
    } else if kind == scene.KIND_REFUSED then panic "home: FAILED: the compositor refused something\n";
  };
};

-- The screen: a background the tile's size and lines of text on it, a
-- line's place its row's.

const BACKGROUND u32 = 0xFF202428;
const PLAIN u32 = 0xFFE8E8E8;
const QUIET u32 = 0xFFA0A8B0;
const COMMAND u32 = 0xFF40C080;
const LEFT int = 48;
const TOP int = 48;
const ROW int = 22;

-- The font's name, once scene.sendfont has sent it: what a text node names.
global font arr 32 byte;

-- The background, node 1: put again when the tile's size changes.
fn background ring view byte, w u32, h u32 = scene.put ring scene.Node { id = 1, kind = scene.NODE_RECT, w = w, h = h, color = BACKGROUND } "";

-- A line of text in a row, node 2 + row; the runtime's font is 16 high.
fn line ring view byte, row int, color u32, text str = scene.put ring scene.Node { id = u32 (2 + row), kind = scene.NODE_TEXT, x = i32 LEFT, y = i32 (TOP + row * ROW), color = color, textsize = u32 text.len, resource = font } text;
