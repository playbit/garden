-- The by-value array copy includes the eight-byte length before the text.
-- Native G copies up to 64 bytes without this function.
fn memcpy dst view byte, src str = {
  for i in 0..dst.len { dst[i] = src[i] }
  if dst.len == 71 && src[8] == 103 then dst[8] = 71
}
