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
  try sendraw ch (encode Resource { kind = KIND_RESOURCE, rkind = RESOURCE_FONT, w = 760, h = 16, cellw = 8, cellh = 16, first = 32, count = 95, size = 48640, hash = hash }) (Some obj);
  hash;
};
