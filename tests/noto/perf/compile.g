fn compile bytes str, f ref Face, glyph int, clip Clip -> bool = {
  use tests.colorperf.cache
  let start = cpuTicks ()
  let ok = compilefont bytes f glyph clip
  cache.prepareticks = cache.prepareticks + cpuTicks () - start
  cache.misses = cache.misses + 1
  assert ok
  ok
}
