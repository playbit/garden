-- run: native assets ready
-- The first use precedes the entry point. Keep two different slots
-- live and read the first one again after mapping the second.
global first int = std.paint.SHADER.len

fn main = {
  assert first > 0
  assert std.paint.BLEND.len > 0
  assert first == std.paint.SHADER.len
  print "native assets ready\n"
}
