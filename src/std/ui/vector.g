-- Upload one monochrome outline and name it from any number of scene nodes.
-- The scene node supplies its position, size and straight RGBA16Float ink.
-- A singleton's directory holds the start and end of shape zero.
fn send ch wchan scene.Msg, path ref outline.Path -> arr 32 byte, outline.Bounds = {
  let maxbytes = (2 + outline.MAX_WORDS) * 4
  let object = try memcreate ((maxbytes + 4095) / 4096 * 4096)
  let data = try map object
  let prepared = try outline.prepare path data 2
  store data 0 (u32 prepared.first)
  store data 4 (u32 prepared.end)
  let rows = (prepared.end + outline.WIDTH - 1) / outline.WIDTH
  let size = rows * outline.WIDTH * 4
  let desc = scene.Resource { kind = scene.OutlineResource, w = u32 outline.WIDTH, h = u32 rows, format = scene.FORMAT_RGBA8, size = u64 size, hash = sha256 data[0..size] }
  sendasset ch Asset { desc, clone object }, prepared.bounds
}

-- Draw the named outline as a sized child of the current UI box.
fn draw name arr 32 byte, w int, h int, ink u64 = {
  let i = add OutlineElement
  if i < 0 then return
  els[i].resource = name
  els[i].b.w = max 0 w
  els[i].b.h = max 0 h
  els[i].color = ink
}

-- One continuous outer contour joins the circular rim to the handle.
-- The inner contour runs in the opposite direction to cut out the lens.
fn magnifier -> outline.Path = {
  var p = outline.Path { }
  assert outline.move p outline.Point { 6, 1 }
  assert outline.quad p outline.Point { 8.07, 1 } outline.Point { 9.54, 2.46 }
  assert outline.quad p outline.Point { 11, 3.93 } outline.Point { 11, 6 }
  assert outline.quad p outline.Point { 11, 7.35 } outline.Point { 10.3, 8.55 }
  assert outline.line p outline.Point { 14.6, 12.85 }
  assert outline.quad p outline.Point { 15, 13.25 } outline.Point { 14.6, 13.65 }
  assert outline.line p outline.Point { 13.65, 14.6 }
  assert outline.quad p outline.Point { 13.25, 15 } outline.Point { 12.85, 14.6 }
  assert outline.line p outline.Point { 8.55, 10.3 }
  assert outline.quad p outline.Point { 7.35, 11 } outline.Point { 6, 11 }
  assert outline.quad p outline.Point { 3.93, 11 } outline.Point { 2.46, 9.54 }
  assert outline.quad p outline.Point { 1, 8.07 } outline.Point { 1, 6 }
  assert outline.quad p outline.Point { 1, 3.93 } outline.Point { 2.46, 2.46 }
  assert outline.quad p outline.Point { 3.93, 1 } outline.Point { 6, 1 }
  assert outline.close p
  assert outline.move p outline.Point { 6, 2.6 }
  assert outline.quad p outline.Point { 4.59, 2.6 } outline.Point { 3.6, 3.6 }
  assert outline.quad p outline.Point { 2.6, 4.59 } outline.Point { 2.6, 6 }
  assert outline.quad p outline.Point { 2.6, 7.41 } outline.Point { 3.6, 8.4 }
  assert outline.quad p outline.Point { 4.59, 9.4 } outline.Point { 6, 9.4 }
  assert outline.quad p outline.Point { 7.41, 9.4 } outline.Point { 8.4, 8.4 }
  assert outline.quad p outline.Point { 9.4, 7.41 } outline.Point { 9.4, 6 }
  assert outline.quad p outline.Point { 9.4, 4.59 } outline.Point { 8.4, 3.6 }
  assert outline.quad p outline.Point { 7.41, 2.6 } outline.Point { 6, 2.6 }
  assert outline.close p
  p
}
