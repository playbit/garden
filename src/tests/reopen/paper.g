-- Show the Sketch paper at one pixel per unit. The driver supplies
-- pointer samples in paper coordinates and waits for actual FRAMEs.
type Frame = rec lines int, name arr 32 byte, pen bool

type View = rec child cell, input wchan std.scene.Pointer, shown rchan Frame

fn open book ref sketch.drawing.Book, second bool -> View, wchan std.scene.Msg, rchan std.scene.host.Up = {
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel std.scene.host.Up 16
  let input, samples = channel std.scene.Pointer
  let report, shown = channel Frame 1
  let child = try spawn cell draw inbox out (sketch.drawing.open book second) samples report second
  View { child, input, shown }, down, up
}

fn draw inbox rchan std.scene.Msg, out wchan std.scene.host.Up, subscription sketch.drawing.Drawing, samples rchan std.scene.Pointer, report wchan Frame, second bool = {
  use sketch.client std.scene sketch_demo.viewer
  var w = viewer.Window { out, inbox }
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try send w.out scene.host.Up { kind = u32 scene.MsgRing, object = Some (clone ring) }
  var d = subscription
  client.side = sketch.drawing.SIDE
  if second then client.ink = 2
  client.begin (ref d)
  loop {
    if client.dirty then {
      viewer.publish (ref w)
      var n = scene.Node { id = 1, kind = scene.Box, paint = scene.ImagePaint, w = 512, h = 512, resource = client.image.name }
      n.source[2] = n.w
      n.source[3] = n.h
      scene.put bytes n ""
      try send w.out scene.host.Up { kind = u32 scene.MsgPresent }
      for msg in w.inbox {
        let kind = try scene.kind msg
        assert kind != scene.MsgRefused
        if kind == scene.MsgFrame then {
          try send report Frame { client.lines, client.image.name, client.pen }
          break
        }
      }
    }
    select {
      recv w.inbox msg => if let _ = msg then { } else return
      recv samples p => client.point (ref d) (try p)
      recv d.updates edit => client.update (try edit)
    }
  }
}

fn shown v ref View, lines int, pen bool -> arr 32 byte = {
  let f = try recv v.shown
  assert f.lines == lines && f.pen == pen
  f.name
}

fn stroke v ref View, x f32, y f32, lines int -> arr 32 byte = {
  try send v.input std.scene.Pointer { kind = std.scene.MsgPointer, what = std.scene.PointerDown, button = std.scene.BUTTON_LEFT, x = x, y = y }
  let _ = shown v (lines - 1) true
  move v (x + 100) y
  shown v lines true
}

fn move v ref View, x f32, y f32 = {
  try send v.input std.scene.Pointer { kind = std.scene.MsgPointer, what = std.scene.PointerMove, buttons = u32 1 << std.scene.BUTTON_LEFT, x = x, y = y }
}
