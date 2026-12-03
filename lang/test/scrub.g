-- expect: ok
-- run: scrubbed calls passed
-- An early return, a nested boundary, and a caller-owned result.
scrub fn copyfirst src str, dst view byte -> bool = {
  if src.len == 0 || dst.len == 0 then return false
  var scratch = arr 32 byte
  scratch[0] = src[0]
  dst[0] = scratch[0]
  true
}

scrub fn relay src str, dst view byte -> bool = copyfirst src dst

fn main = {
  var result = arr 2 byte
  result[1] = 117
  assert !relay "" result
  assert relay "A" result
  assert result[0] == 65 && result[1] == 117
  erasebytes result[0..1]
  assert result[0] == 0 && result[1] == 117
  print "scrubbed calls passed\n"
}
