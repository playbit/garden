-- A square alone or following a triangle in the same texture.
fn square peers ref std.scene.host.PeerCaps, k int, pair bool -> arr 32 byte = {
  use std.outline std.scene
  let mem = try memcreate 4096
  let bytes = try map mem
  var first = 0
  if pair then {
    var triangle = outline.Path { }
    assert outline.move triangle outline.Point { 0, 0 }
    assert outline.line triangle outline.Point { 3, 0 }
    assert outline.line triangle outline.Point { 0, 3 }
    assert outline.close triangle
    let lead = try outline.prepare triangle bytes 3
    first = lead.end
    store bytes 0 (u32 3)
    store bytes 4 (u32 first)
  }
  var path = outline.Path { }
  assert outline.move path outline.Point { 0, 0 }
  assert outline.line path outline.Point { 4, 0 }
  assert outline.line path outline.Point { 4, 4 }
  assert outline.line path outline.Point { 0, 4 }
  assert outline.close path
  let made = try outline.prepare path bytes[0..1024] first
  if pair then store bytes 8 (u32 made.end)
  assert made.end <= outline.WIDTH
  let hash = sha256 bytes[0..1024]
  let resource = scene.store.Resource { kind = u32 scene.OutlineResource, w = u32 outline.WIDTH, h = 1, format = scene.FORMAT_RGBA8, size = 1024, hash = hash }
  scene.host.hold peers k resource std.paint.Mapped { mem, bytes }
  assert scene.store.resourceof k hash == 0
  hash
}

-- A clip ending just beyond 5.5 and a child starting just before 5.5
-- have the same binary32 inspector endpoint. The drawing clip ends at
-- 6. A canvas begins at pixel 5 and an outline covers part of it.
-- A slightly wider logical clip has the very same drawing geometry.
fn check g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, texture std.paint.Texture, hash arr 32 byte, axis int, kind int, narrow bool = {
  use std.scene std.scene.store std.paint
  store.clearnodes 0
  put { id = 1, kind = scene.Group, x = (if axis == 0 then 5.5 else 0), y = (if axis == 1 then 5.5 else 0) } ""
  let side = if narrow then f32 1.0000001192092896 else f32 1.125
  var clip = scene.Node { id = 2, parent = 1, kind = scene.Group, x = (if axis == 0 then -1 else 0), y = (if axis == 1 then -1 else 0), w = (if axis == 0 then side else 8), h = (if axis == 1 then side else 8) }
  if kind == 3 then {
    clip.flags = scene.NODE_OPACITY
    clip.color = 0x3800000000000000
  }
  put clip ""
  if kind == 3 then put { id = 3, parent = 2, kind = scene.Box, w = 8, h = 8, color = 0x3C003C0000000000 } ""
  let start = f32 0.9999998807907104
  var n = scene.Node { id = 4, parent = 2, order = 1, kind = scene.Canvas, x = (if axis == 0 then start else 0), y = (if axis == 1 then start else 0), w = (if axis == 0 then 2 else 8), h = (if axis == 1 then 2 else 8), flags = scene.NODE_INPUT }
  if kind >= 2 then {
    n.kind = scene.Outline
    n.resource = hash
    n.rowfirst = 1
    n.color = WHITE
  }
  put n ""
  if kind == 0 then {
    var list = arr 192 byte
    let end = scene.list.add list 0 { kind = scene.Box, w = 8, h = 8, color = WHITE } ""
    assert store.list 0 n.id list[0..end] 0 end == scene.NoReason
  } else if kind == 1 then {
    assert store.texture 0 { id = n.id, texture = 1, w = 1, h = 1 } 1 == scene.NoReason
    let slot = store.nodes[store.node 0 n.id].texture - 1
    store.showngroups[0][slot] = texture.group
  }
  place 64 1
  let t = ref frame.rows[frame.rows.len - 1].tree
  if narrow then {
    assert t.visw == 0 && t.vish == 0
    assert store.pick frame (if axis == 0 then 5.5 else 4) (if axis == 1 then 5.5 else 4) (-1) < 0
  } else assert t.visw > 0 && t.vish > 0
  if kind == 3 then assert frame.scopen == 1 && frame.scopes[0].used
  store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } target.view
  paint.part g target.view
  let pixels = if narrow then actual[0..BYTES] else expected[0..BYTES]
  assert paint.sdr.capture g target pixels
  let x = if axis == 0 then 5 else 4
  let y = if axis == 1 then 5 else 4
  let red = load u16 pixels ((y * W + x) * 8)
  if kind < 2 then assert red == 0x3C00 else assert red > 0 && red < 0x3C00
  if narrow then same kind
}

-- Depart before upload, then reverse release order with an outstanding
-- snapshot. Reuse the same entry for a different directory and texture.
fn lifetime g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, peers ref std.scene.host.PeerCaps, hash arr 32 byte = {
  use std.scene.store std.scene std.scene.host std.paint std.paint.sdr
  store.clearnodes 0
  var n = scene.Node { id = 1, kind = scene.Outline, resource = hash, rowfirst = 1, w = 24, h = 24, color = WHITE }
  assert store.put 1 n "" 0 scene.NoReason == scene.BadResource
  put n ""
  n.rowfirst = 2
  assert store.put 0 n "" 0 scene.NoReason == scene.BadSource
  assert store.nodes[0].n.rowfirst == 1
  let binding = store.groups[0][0].id
  let _ = square peers 1 true
  store.sync g peers.res fonts 1
  assert store.groups[1][0].id == binding && !store.images[1].made
  for k in 0..2 { if let _ = peers.res[k] then panic "outline mapping retained" }
  place 67 1
  store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } target.view
  paint.part g target.view
  assert sdr.capture g target expected[0..BYTES]
  host.release peers 0 hash
  assert host.clients[0].letgo == 1 && host.resourcecaps == 2
  assert store.delete 0 1
  host.shed peers 0
  assert host.clients[0].held == 0 && host.resourcecaps == 1
  host.release peers 1 hash
  assert host.resourcecaps == 0 && !store.resources[0].used
  let single = square peers 0 false
  store.sync g peers.res fonts 0
  assert store.retired[0].made && store.groups[0][0].id != binding
  store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } target.view
  paint.part g target.view
  assert sdr.capture g target actual[0..BYTES]
  same 67
  n.resource = single
  n.rowfirst = 1
  assert store.put 0 n "" 0 scene.NoReason == scene.BadSource
  n.rowfirst = 0
  put n ""
  place 68 1
  store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } target.view
  paint.part g target.view
  assert sdr.capture g target actual[0..BYTES]
  same 68
  store.sync g peers.res fonts 1
  assert !store.retired[0].made
}

fn main startup cap Mailbox = {
  use std.wgpu
  wgpu.run startup { g =>
    use std.scene.host std.scene std.paint
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g (u32 W) (u32 H)
    var fonts = paint.emoji.Fonts { }
    scene.store.make 1
    let tx, rx = channel host.Fwd
    var peers = host.PeerCaps { fwdtx = tx }
    drop rx
    let hash = square (ref peers) 1 true
    let _ = square (ref peers) 0 true
    assert host.resourcecaps == 2 && scene.store.resourcesheld == 1
    assert host.clients[0].held == 1024 && host.clients[1].held == 1024
    host.release (ref peers) 1 hash
    scene.store.sync g peers.res fonts 0
    assert scene.store.images[0].made && !scene.store.images[1].made
    var white = arr 8 byte
    store white 0 WHITE
    let texture = paint.picture g 1 1 wgpu.FORMAT_RGBA16FLOAT white
    for axis in 0..2 {
      for kind in 0..4 {
        for narrow in 0..2 { check g fonts target texture hash axis kind (narrow != 0) }
      }
    }
    lifetime g fonts target (ref peers) hash
    paint.release g texture
    print "scene_pixels: clipped lists, textures and outlines matched the reference on both axes, including group opacity and fractional picking\n"
  }
}
