-- An installed range with no backing must leave the program able to draw.
global before arr 16384 byte
global after arr 16384 byte

fn draw g ref std.wgpu.Gpu, target std.paint.sdr.Target, name arr 32 byte, id u32, weight u32, dst view byte = {
  use std.paint std.scene
  var rounds = arr 1 paint.Round
  var placements = arr 24 byte
  store placements 0 scene.Placement { id, 4*64, 19*64 }
  store placements 12 scene.Placement { id, 38*64, 26*64 }
  paint.begin g (paint.Screen { 64,32,1 }) rounds[0..0]
  scene.list.glyphrun g None (-1) name (paint.Clip { 0,0,64,32,0 }) 0 0 20 1 weight 0xFFFFFFFFFFFFFFFF 0 target.view { placements }
  paint.part g target.view
  assert paint.sdr.capture g target dst
}

-- A failed optional binding must leave the next local record free to use
-- the same extent-run slot and open its Spaces by their local IDs.
fn localrecord = {
  use sys.fs.blobs
  let key = sha256 "local extents after missing stock fonts"
  let last = blobs.HEADER + blobs.EXTENT
  assert recordedit 0 blobs.HEADER "a" == 0
  assert recordedit 0 last "z" == 0
  assert recordadopt 0 (last + 1) == 0 && recordfinish key >= 0
  let size, space = recordgrant key
  assert size == -(last + 1)
  let code, bytes = recordmap (try space) size
  assert code == 0 && bytes.len == blobs.EXTENT + 1
  assert bytes[0] == 97 && bytes[blobs.EXTENT] == 122
}

fn main gpu cap Mailbox = {
  use std.text std.wgpu std.paint
  var fonts = text.Fonts { }
  let weight = text.variation.coord 400
  let a = text.fallback "日本" weight (ref fonts)
  assert a.glyphs.len == 2
  for glyph in a.glyphs { assert glyph.font == text.Inter && glyph.id == 0 }
  let b = text.fallback "🍃" weight (ref fonts)
  assert b.glyphs.len == 1 && b.glyphs[0].font == text.Inter && b.glyphs[0].id == 0
  assert !text.cjk.ready () && text.noto.FONT.len == 0
  localrecord ()
  wgpu.run gpu { g =>
    let adapter = try wgpu.requestadapter g
    let d = try wgpu.adapter.requestdevice g adapter
    paint.start g d (wgpu.device.getqueue g d) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g 64 32
    draw g target text.fontname 0 (u32 (weight + text.variation.ONE)) before
    var ink = 0
    for i in 0..64*32 { if load u16 before (8*i+6) != 0 then ink = ink+1 }
    assert ink > 0
    for i in 0..2 {
      let name = if i == 0 then text.cjk.name () else text.noto.name ()
      draw g target name 37 (if i == 0 then u32 (weight + text.variation.ONE) else 0) after
      for j in 0..before.len { assert before[j] == after[j] }
    }
    print "fallback: missing Japanese and emoji shaped and drew both Inter missing glyphs\n"
  }
}
