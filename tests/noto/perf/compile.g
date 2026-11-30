fn compile bytes str, f ref Face, glyph int, clip Clip -> bool = {
  use tests.colorperf.cache
  let start = ticks ()
  let ok = compilefont bytes f glyph clip
  cache.prepareticks = cache.prepareticks + ticks () - start
  cache.misses = cache.misses + 1
  assert ok
  ok
}
