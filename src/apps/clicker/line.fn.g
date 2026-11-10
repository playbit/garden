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
  put ring Node { id = LINE_ID, kind = NODE_TEXT, x = 40, y = 440, color = WHITE, textsize = u32 t.len, resource = font } t[0..t.len];
};
