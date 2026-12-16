-- A changing activity log through the same Latin kit and desktop compositor
-- as Home. Each of the 48 rows has new contents for every presented frame.
const ROWS int = 24

const FRAMES int = 72
const INK u64 = 0x3C0030002D002A00
const EMPHASIS u64 = 0x3C00348032002A00
const PAPER u64 = 0x3C003B303BC03BC0

-- Count through the scene acknowledgement separately from work in the client.
fn main startup std.start.Grants = {
  use std.ui
  var grants = startup
  var w = ui.window (ref grants)
  let regular = std.text.variation.coord 400
  let bold = std.text.variation.coord 650
  var build = 0
  var reconcile = 0
  var preparation = 0
  var elapsed = 0
  var glyphs = 0
  var nodes = 0
  let warm = 8
  for f in 0..warm + FRAMES {
    let start = cpuTicks ()
    ui.frame (ref w) {
      ui.box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 24, row = true, color = PAPER } {
        for col in 0..2 {
          ui.box { w = ui.FILL, gap = 4, clip = true } {
            ui.latin.line (if col == 0 then "Build activity" else "Test results") INK ui.NOWRAP bold
            ui.rect { h = 6 }
            for row in 0..ROWS {
              let n = col * ROWS + row
              let message = entry f n
              let strong = (n + f / 24) % 5 == 0
              ui.latin.line message[0..message.len] (if strong then EMPHASIS else INK) ui.NOWRAP (if strong then bold else regular)
            }
          }
        }
      }
    }
    let sent = cpuTicks ()
    while ui.inflight { ui.handle (try recv w.inbox) }
    let shown = cpuTicks ()
    if f < warm then continue
    build = build + ui.buildticks
    reconcile = reconcile + ui.layoutticks + ui.reconcileticks
    preparation = preparation + sent - start
    elapsed = elapsed + shown - start
    nodes = nodes + ui.puts
    for i in 0..ui.nout {
      if ui.outs[i].n.kind == std.scene.GlyphRun then glyphs = glyphs + ui.outs[i].len / std.scene.PLACEMENT
    }
  }
  assert ui.latin.shapes == (warm + FRAMES) * ROWS * 2 + 2
  print "text_feed: " FRAMES " presented frames, " (ROWS * 2) " changed lines/frame, " glyphs " positioned glyphs, " nodes " puts\n"
  print "text_feed: mean build including shaping " (build * 1000000 / cpuHz () / FRAMES) " us, layout+reconcile " (reconcile * 1000000 / cpuHz () / FRAMES) " us, client frame " (preparation * 1000000 / cpuHz () / FRAMES) " us, frame through display acknowledgement " (elapsed * 1000000 / cpuHz () / FRAMES) " us\n"
}

-- A timestamp, a changing operation or result and a changing count. The
-- two columns advance independently, including pairs, ligatures and marks.
fn entry frame int, row int -> buffer 96 byte = {
  var out = buffer 96 byte
  let serial = frame + row * 13
  let minute = serial / 60 % 60
  let second = serial % 60
  push out (byte (48 + minute / 10))
  push out (byte (48 + minute % 10))
  push out 58
  push out (byte (48 + second / 10))
  push out (byte (48 + second % 10))
  let action = if row < ROWS then buildstep (serial % 4) else teststep (serial % 4)
  for c in action { push out c }
  let n = 100 + (frame * 17 + row * 37) % 900
  push out (byte (48 + n / 100))
  push out (byte (48 + n / 10 % 10))
  push out (byte (48 + n % 10))
  for c in " ms" { push out c }
  out
}

fn buildstep i int -> str = {
  if i == 0 then return "   Compile   src/text/latin.g   ->   "
  if i == 1 then return "   Link   compositor.g   ->   "
  if i == 2 then return "   Package   Garden image   ->   "
  "   Index   café assets   ->   "
}

fn teststep i int -> str = {
  if i == 0 then return "   Pass   AV pair positioning   in   "
  if i == 1 then return "   Pass   x́́ mark attachment   in   "
  if i == 2 then return "   Pass   ½ fraction metrics   in   "
  "   Pass   affine outline coverage   in   "
}
