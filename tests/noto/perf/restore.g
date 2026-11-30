fn compile bytes str, f ref Face, glyph int, clip Clip -> bool = {
  use tests.colorperf.cache
  let start = ticks ()
  let hit = cache.restore glyph
  cache.readticks = cache.readticks + ticks () - start
  if hit then return true
  let ok = prepare bytes f glyph clip
  let rows = if end == 0 then 1 else (end + 255) / 256
  let write = ticks ()
  cache.save glyph paints[0..used * 4] words[0..rows * 1024] end
  cache.writeticks = cache.writeticks + ticks () - write
  ok
}
