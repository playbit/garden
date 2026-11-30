-- Decode the ASCII85 words of the optional color-rendering test fixtures.
fn unpack out view byte, offset int, encoded str = {
  var p = offset
  var count = 0
  var word = u32 0
  for c in encoded {
    if c == 122 then {
      assert count == 0
    } else {
      word = word * 85 + u32 (c - 33)
      count = count + 1
      if count < 5 then continue
    }
    out[p] = byte (word >> 24)
    out[p + 1] = byte (word >> 16 & 255)
    out[p + 2] = byte (word >> 8 & 255)
    out[p + 3] = byte (word & 255)
    p = p + 4
    count = 0
    word = 0
  }
  assert count == 0
}
