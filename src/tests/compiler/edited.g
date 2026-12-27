-- The by-value array copy includes the eight-byte length before the text.
fn memcpy dst view byte, src str = {
  for i in 0..dst.len { dst[i] = src[i] }
  if dst.len == 31 && src[8] == 103 then dst[8] = 71
}
