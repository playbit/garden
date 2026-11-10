-- apps.clicker: the twin of apps/clicker.c (docs/m5.md 6), the second app
-- in the language (docs/lang_plan.md A6c, A6d, A6e). A compositor client: twelve
-- rects that ask for input in a tile; a click turns one on or off, and a
-- text line under them says which was clicked last and when, from the
-- message's time. Every pointer and key message it gets is printed, so
-- that a scripted run's console is a transcript and its frames are the
-- state; it presents once per frame for four seconds of the display's
-- period, 240 frames at 60 Hz, 480 at 120, then exits.
-- ./run.sh compositor=0 input=apps/clicker.input frames=250
-- _build/apps/compositor.bin _build/apps/clicker.g.bin
-- The protocol is cell/scene.h's, spoken here in the language: its numbers
-- are constants under the header's names, the messages are recs whose
-- layout is the C structs', built by naming the fields that matter (the
-- rest are zero, as the C memsets them), sent as their bytes on the boot
-- channel (endpoint arr byte, encode, send, and sendraw where a
-- capability goes with the message) and received as bytes that decode
-- verifies per kind after the leading word is read; the ring of node
-- records is a Memory object written with store at the ring's head.
-- The font is the runtime's (cell/font.c), drawn here from a copy of its
-- glyph table, since cell_font sends through the C scene library's own
-- channel: the one piece of the runtime this twin had to carry.
-- run: clicker: pointer enter node 10 at 60,40, t <ms> ms
-- run: ... one line per pointer and key message of apps/clicker.input
-- run: clicker: 14 pointer messages, 2 key messages; on: 16
fn main = {
  let ring = memcreate RING_SIZE;
  let bytes = map ring;
  store bytes 0 Ring { magic = RING_MAGIC, size = u32 RING_SIZE };
  let out, inbox = endpoint arr byte;
  try sendraw out (encode Kind { KIND_RING }) (Some ring);
  try send out (encode Info { kind = KIND_INFO });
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
    try send out (encode Kind { KIND_PRESENT });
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
