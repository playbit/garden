-- Render two independently supplied font objects with the same glyph ID.
-- cache.py supplies the small green-square sfnt as fixture.bytes.
fn register peers ref std.scene.host.PeerCaps, bytes str -> arr 32 byte = {
  use std.scene.host std.scene.store
  var asset = tests.fontobject.color bytes
  let hash = asset.desc.hash
  var request = host.Fwd { m = host.Up { kind = u32 std.scene.MsgResource, resource = store.Resource { kind = u32 std.scene.ColorFontResource, hash = hash, size = u64 bytes.len }, object = Some (clone asset.object) } }
  host.resource peers 0 request
  assert store.resourceof 0 hash >= 0
  -- A client retaining a writable object cannot change the compositor's face.
  let original = try map asset.object
  original[0] = 255
  hash
}

fn inventory font str = {
  use std.text.color
  var face = try color.open font
  let d = font[face.colr.off..face.colr.off+face.colr.len]
  let n = color.u d face.bases 4
  assert n == 4012
  for i in 0..n {
    let id = color.u d (face.bases+4+i*6) 2
    assert color.paint.compile font face id (color.bounds d face id)
  }
  print "color cache: prepared all " n " Noto base glyphs\n"
}

fn pressure g ref std.wgpu.Gpu, f ref std.paint.emoji.Font, bytes str, fonts ref std.paint.emoji.Fonts, second arr 32 byte = {
  use std.paint.emoji std.text.color std.scene std.scene.store
  let d = bytes[f.face.colr.off..f.face.colr.off+f.face.colr.len]
  let node = scene.Node { kind = scene.GlyphRun, resource = second, w = 48, h = 64, em = 20, color = 0x3C00000000000000, textsize = u32 scene.PLACEMENT }
  var row = store.Placed { tree = store.TreeNode { node = node }, resource = store.resourceof 0 second, clip = std.paint.Clip { 0,0,48,64,0 } }
  store row.tree.text 0 scene.Placement { id = 44, y = 48*64 }
  -- Touch the unsupported glyph after 63 other entries, then admit one more.
  var supported = 0
  for i in 0..67 {
    if i == 0 || i == 64 || i == 66 then {
      let before = emoji.preparations
      draw g fonts row
      assert emoji.lookup second 44 >= 0 && emoji.preparations == before + (if i == 0 then 1 else 0)
    } else {
      let id = color.u d (f.face.bases+4+supported*6) 2
      let clip = color.bounds d f.face id
      assert emoji.cached g f bytes id clip clip (emoji.lookup f.name id) >= 0
      supported = supported + 1
      assert emoji.resident <= emoji.BUDGET
    }
  }
  let oldest = color.u d (f.face.bases+4) 2
  let count = emoji.uploads
  let clip = color.bounds d f.face oldest
  assert emoji.cached g f bytes oldest clip clip (emoji.lookup f.name oldest) >= 0
  assert emoji.uploads == count+1
  assert emoji.cached g f bytes oldest clip clip (emoji.lookup f.name oldest) >= 0
  assert emoji.uploads == count+1
  print "color cache: evicted and reloaded the oldest glyph\n"
}

-- A glyph run's row as std.scene.store.draw draws it, onto the picture
-- target.
fn draw g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, row ref std.scene.store.Placed = {
  use std.paint
  let n = ref row.tree.node
  paint.emoji.draw g fonts row.resource n.resource (paint.clipto row.clip row.tree.x row.tree.y n.w n.h) (float row.tree.x) (float row.tree.y) n.em (std.scene.store.clampalpha n.color) row.tree.text[0..int n.textsize] 0 sys.desktop.gpu.targets[1].view
}

-- Read back a reference tile in linear Display P3.
fn reference g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, name arr 32 byte, gid u32, scrolled bool = {
  use std.scene std.scene.store sys.desktop.gpu std.paint.emoji
  let fractional = gid == 37 || gid >= 43 && gid <= 53
  let offset = if scrolled then 16000000 else 0
  let node = scene.Node { kind = scene.GlyphRun, resource = name, w = f32 (50 + offset), h = f32 (48 + offset), em = (if fractional then 20 else 32), color = 0x3C00000000000000, textsize = u32 scene.PLACEMENT }
  var row = store.Placed { tree = store.TreeNode { node = node, x = f32 (-offset), y = f32 (-offset) }, resource = store.resourceof 0 name, clip = std.paint.Clip { 0,0,50,48,0 } }
  let fraction = if fractional then 8 else 0
  store row.tree.text 0 scene.Placement { id = gid, x = i32 ((6+offset)*64+fraction), y = i32 ((34+offset)*64+fraction) }
  std.paint.begin g std.paint.Screen { 96,64,1 } norounds[0..0]
  draw g fonts row
  var pixels = arr 49152 byte
  assert std.paint.sdr.capture g gpu.targets[1] pixels
  let digits = "0123456789abcdef"
  for y in 0..48 {
    var hex = arr 800 byte
    for i in 0..400 {
      let b = pixels[768*y+i]
      hex[2*i] = digits[int (b >> 4)]
      hex[2*i+1] = digits[int (b & 15)]
    }
    print "sample " (if scrolled then u32 0 else gid) " " hex[0..800] "\n"
  }
}

fn overlap g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, name arr 32 byte = {
  use std.scene std.scene.store sys.desktop.gpu std.paint.emoji
  let node = scene.Node { kind = scene.GlyphRun, resource = name, w = 48, h = 64, em = 20, color = 0x3C00000000000000, textsize = u32 scene.PLACEMENT }
  var row = store.Placed { tree = store.TreeNode { node = node }, resource = store.resourceof 0 name, clip = std.paint.Clip { 0,0,48,64,0 } }
  std.paint.begin g std.paint.Screen { 96,64,1 } norounds[0..0]
  let count = emoji.preparations
  for pass in 0..3 {
    -- Disjoint masks and a viewport showing just the backdrop both stay cold.
    store row.tree.text 0 scene.Placement { id = (if pass == 0 then 40 else 39), y = 48*64 }
    row.tree.node.w = if pass == 1 then 6 else 48
    draw g fonts row
    assert emoji.preparations == count + (if pass == 2 then 1 else 0)
  }
  assert emoji.lookup name 40 < 0
  let slot = emoji.lookup name 39
  assert slot >= 0 && emoji.glyphs[slot].ink.box.left == 1024 && emoji.glyphs[slot].ink.box.right == 1536
  var pixels = arr 49152 byte
  assert std.paint.sdr.capture g gpu.targets[1] pixels
  assert load u64 pixels (38*768+12*8) >> 48 >= 0x3BFE
  assert load u64 pixels (38*768+5*8) == 0 && load u64 pixels (38*768+20*8) == 0
}

fn tiles g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, name arr 32 byte = {
  use std.scene std.scene.store sys.desktop.gpu std.paint.emoji
  gpu.maketarget g gpu.PictureTarget 576 576
  std.paint.begin g std.paint.Screen { 576,576,1 } norounds[0..0]
  let node = scene.Node { kind = scene.GlyphRun, resource = name, w = 576, h = 576, em = 128, color = 0x3C00000000000000, textsize = u32 scene.PLACEMENT }
  var row = store.Placed { tree = store.TreeNode { node = node }, resource = store.resourceof 0 name, clip = std.paint.Clip { 0,0,576,576,0 } }
  store row.tree.text 0 scene.Placement { id = 38, x = -64*64, y = 800*64 }
  draw g fonts row
  let memory = try memcreate 2654208
  let pixels = try map memory
  assert std.paint.sdr.capture g gpu.targets[1] pixels
  for y in 0..576 {
    for x in 0..576 {
      let a = load u64 pixels (8*(576*y+x)) >> 48
      if a < 0x3BFE then { print "tile pixel " x "," y " alpha bits " a " scratch " emoji.capacity "\n"; assert false }
    }
  }
  assert emoji.capacity <= 1048576
  print "color cache: large glyph covered every tile within 1 MiB scratch\n"
}

fn main = std.wgpu.runsurface { g _ =>
  use std.scene.host std.scene.store std.scene std.wgpu sys.desktop.gpu std.paint.emoji
  host.mode = host.Mode { w = 96, h = 64, period = 16666667 }
  store.period = host.mode.period
  host.clients[0] = host.Client { used = true, gen = 1 }
  store.stamps[0] = store.Stamp { gen = 1 }
  store.make 0
  let fwd, _ = channel host.Fwd
  var peers = host.PeerCaps { fwdtx = fwd }
  var fonts = emoji.Fonts { }
  let noto = register peers std.text.noto.FONT
  var second = arr fixture.SIZE byte
  fixture.bytes second
  if let _ = std.text.color.open std.text.inter.FONT then panic "Inter has no COLR table"
  var face = try std.text.color.open second
  assert std.text.color.paint.compile second face 40 std.text.color.Clip { }
  let square = register peers second
  assert !scene.samename noto square
  let adapter = try wgpu.requestadapter g
  gpu.scene.device = try wgpu.adapter.requestdevice g adapter
  std.paint.start g gpu.scene.device (wgpu.device.getqueue g gpu.scene.device) wgpu.FORMAT_RGBA16FLOAT
  gpu.maketarget g gpu.PictureTarget 96 64
  store.syncfonts fonts peers.res
  var firstleft = 0
  var firstright = 0
  for pass in 0..2 {
    let em = if pass == 0 then 20 else 40
    std.paint.begin g std.paint.Screen { 96,64,1 } norounds[0..0]
    for j in 0..2 {
      let hash = if j == 0 then noto else square
      let packet = encode scene.Placement { id = 37, x = 0, y = 48*64 }
      let node = scene.Node { kind = scene.GlyphRun, id = u32 (j+1), resource = hash, w = 48, h = 64, em = f32 em, color = 0x3C00000000000000, textsize = u32 scene.PLACEMENT }
      let accepted = store.put 0 node packet 0 scene.NoReason
      if accepted != scene.NoReason then print "glyph run refused " (u32 accepted) "\n"
      assert accepted == scene.NoReason
      var row = store.Placed { tree = store.TreeNode { node = node, x = f32 (j*48) }, resource = store.resourceof 0 hash, clip = std.paint.Clip { 0,0,96,64,0 } }
      store row.tree.text 0 scene.Placement { id = 37, x = 0, y = 48*64 }
      if pass == 0 then {
        store row.tree.text 0 scene.Placement { id = 37, x = -200*64, y = 48*64 }
        draw g fonts row
        assert emoji.preparations == j && emoji.uploads == j
        store row.tree.text 0 scene.Placement { id = 37, x = 0, y = 48*64 }
      }
      draw g fonts row
    }
    assert emoji.preparations == 2 && emoji.uploads == 2
    var pixels = arr 49152 byte
    assert std.paint.sdr.capture g gpu.targets[1] pixels
    var left = 0
    var right = 0
    for y in 0..64 {
      for x in 0..48 {
        if load u64 pixels (768*y+8*x) >> 48 != 0 then left = left+1
        if load u64 pixels (768*y+8*(x+48)) >> 48 != 0 then right = right+1
      }
    }
    let center = load u64 pixels (768*(48-em/2)+8*(48+em/2))
    let leftedge = load u64 pixels (768*(48-em/2)+8*48)
    let outside = load u64 pixels (768*(48-em/2)+8*(48+3*em/4+1))
    assert leftedge >> 48 >= 0x3BFE && outside == 0
    assert (center >> 48) >= 0x3BFE && ((center >> 16) & 65535) > (center & 65535)
    assert left > em && right >= em*em/2 && left != right
    if pass == 0 then { firstleft = left; firstright = right } else { assert left > 2*firstleft && right > 3*firstright }
    print "color cache: " em " px/em, ink " left " and " right ", preparations " emoji.preparations ", uploads " emoji.uploads "\n"
  }
  let index = store.resourceof 0 noto
  if let file = fonts.active[index] then {
    let f = ref emoji.activefaces[index]
    pressure g f file.bytes[0..f.size] fonts square
    fonts.active[index] = Some file
  } else assert false
  var ids = arr 17 u32
  ids[0] = 1743
  ids[1] = 3830
  ids[2] = 3766
  ids[3] = 37
  ids[4] = 41
  ids[5] = 42
  ids[6] = 43
  ids[7] = 45
  ids[8] = 46
  ids[9] = 47
  ids[10] = 48
  ids[11] = 49
  ids[12] = 50
  ids[13] = 51
  ids[14] = 52
  ids[15] = 53
  ids[16] = 37
  for i in 0..ids.len { reference g fonts (if i < 3 then noto else square) ids[i] (i == 16) }
  overlap g fonts square
  tiles g fonts square
  inventory std.text.noto.FONT
}

-- No rounded clip: what every frame here begins with.
global norounds arr 1 std.paint.Round
