-- expect: ok
-- run: the display is 1280x800, period 16666667 ns
-- run: frame 1 shown
-- The Display (lang.md 2, "The ABI, generated"): a capability that came in
-- a message, its mode read as a record of the report's layout, a frame
-- buffer mapped and written, a present, and the frame event that says the
-- frame is on screen, on the channel std.display.frames gives. Its run needs the
-- Display in a slot of a message, as init's boot message carries it to
-- tests.framebuffer, which runs all of these.
type Mode = rec
  w u32,
  h u32,
  pitch u32,
  format u32,
  period u64,
  frame u64,
  shown u64
type Shown = rec frame u64, when u64, period u64
-- The Display and Input slots of sys_boot_message from init.
type Boot = rec
  kind u32,
  header arr 252 byte,
  display opt cap Display,
  input opt cap Input,
  unused arr 96 byte
fn main boot rchan Boot = {
  use std.display
  let shown = display.frames Shown
  let m = try recv boot
  assert m.display
  let mode = try std.display.info Mode m.display
  print "the display is " mode.w "x" mode.h ", period " mode.period " ns\n"
  let buf = try std.display.map m.display 0
  for y in 0..int mode.h { store buf (y * int mode.pitch) (u32 0xFF2060A0) }
  let f = try std.display.present m.display 0
  let s = try recv shown
  if s.frame == u64 f then print "frame " f " shown\n"
  exit 0
}
