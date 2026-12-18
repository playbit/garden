-- run: inventory: pull and cancellation
global frame arr std.kvts.FRAME_MAX byte

fn main = {
  use std.kvts
  assert kvts.reset "short" < 0
  let key = sha256 "inventory"
  assert kvts.reset key >= 0
  assert kvts.insert "first" >= 0
  assert kvts.insert "second" >= 0
  assert kvts.begin true >= 0
  let state, n = kvts.next frame
  assert state == kvts.OUTPUT && n > 8 && int (load u32 frame 0) == n
  assert load u16 frame 4 == 1
  kvts.cancel ()
  assert kvts.reset key >= 0
  assert kvts.begin false >= 0
  let waiting, count = kvts.next frame
  assert waiting == kvts.INPUT && count == 0
  kvts.cancel ()
  print "inventory: pull and cancellation\n"
}
