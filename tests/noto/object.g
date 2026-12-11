-- Supply a mutable face object to the compositor, including caller-created fonts.
fn color bytes str -> std.ui.Asset = {
  let object = try memcreate ((bytes.len + 4095) / 4096 * 4096)
  let dst = try map object
  std.wgpu.blit dst 0 bytes 0 bytes.len
  std.ui.Asset { std.scene.Resource { kind = std.scene.ColorFontResource, size = u64 bytes.len, hash = sha256 bytes }, object }
}
