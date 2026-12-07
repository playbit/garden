-- Give the compositor a face through the ordinary content-named resource channel.
fn color bytes str -> Asset = {
  let object = try memcreate ((bytes.len + 4095) / 4096 * 4096)
  let dst = try map object
  wgpu.blit dst 0 bytes 0 bytes.len
  Asset { scene.Resource { kind = scene.ColorFontResource, size = u64 bytes.len, hash = sha256 bytes }, object }
}
