fn cached g ref std.wgpu.Gpu, f ref Font, fontdata str, id int, clip std.text.color.Clip, ink std.text.color.Clip, slot int -> int = {
  use tests.colorperf.cache
  if slot >= 0 then return stockcached g f fontdata id clip ink slot
  cache.face = f.name
  let fenced = cache.inspect == cache.FENCE
  if fenced then assert std.wgpu.queue.onsubmittedworkdone g gpu.scene.queue
  let before = cache.prepareticks + cache.readticks + cache.writeticks
  let start = cpuTicks ()
  let i = stockcached g f fontdata id clip ink slot
  let elapsed = cpuTicks () - start
  assert i >= 0
  cache.uploadticks = cache.uploadticks + elapsed - (cache.prepareticks + cache.readticks + cache.writeticks - before)
  if fenced then {
    let submitted = cpuTicks ()
    assert std.wgpu.queue.onsubmittedworkdone g gpu.scene.queue
    cache.fenceticks = cache.fenceticks + cpuTicks () - submitted
  }
  cache.uploaded = cache.uploaded + glyphs[i].bytes
  cache.peak = std.ui.max cache.peak resident
  if cache.inspect == cache.RESIDENT then print "resident lookups " cache.hits " " cache.misses "\n"
  cache.temp = std.ui.max cache.temp glyphs[i].bytes
  i
}
