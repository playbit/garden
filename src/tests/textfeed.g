-- A changing activity log through the same Latin kit and desktop compositor
-- as Home. Each of the 48 rows has new contents for every presented frame.
const ROWS int = 24

const FRAMES int = 72
const INK u64 = 0x3C0030002D002A00
const EMPHASIS u64 = 0x3C00348032002A00
const PAPER u64 = 0x3C003B303BC03BC0

-- Count through the scene acknowledgement separately from work in the client.
fn main = {
  var w = std.ui.window ()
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
    let start = ticks ()
    std.ui.frame (ref w) {
      std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, pad = 16, gap = 24, row = true, color = PAPER }
      for col in 0..2 {
        std.ui.open std.ui.Box { w = std.ui.FILL, gap = 4, clip = true }
        let title = std.ui.latin.line (if col == 0 then "Build activity" else "Test results") INK std.ui.NOWRAP bold
        std.ui.box std.ui.Box { h = 6 }
        for row in 0..ROWS {
          let n = col * ROWS + row
          let message = entry f n
          let strong = (n + f / 24) % 5 == 0
          let line = std.ui.latin.line message[0..message.len] (if strong then EMPHASIS else INK) std.ui.NOWRAP (if strong then bold else regular)
        }
        std.ui.close ()
      }
      std.ui.close ()
    }
    let sent = ticks ()
    while std.ui.inflight { std.ui.handle (try recv w.inbox) }
    let shown = ticks ()
    if f < warm then continue
    build = build + std.ui.buildticks
    reconcile = reconcile + std.ui.layoutticks + std.ui.reconcileticks
    preparation = preparation + sent - start
    elapsed = elapsed + shown - start
    nodes = nodes + std.ui.puts
    for i in 0..std.ui.nout {
      if std.ui.outs[i].n.kind == std.scene.GlyphRun then glyphs = glyphs + std.ui.outs[i].len / std.scene.PLACEMENT
    }
  }
  assert std.ui.latin.shapes == (warm + FRAMES) * ROWS * 2 + 2
  print "textfeed: " FRAMES " presented frames, " (ROWS * 2) " changed lines/frame, " glyphs " positioned glyphs, " nodes " puts\n"
  print "textfeed: mean build including shaping " (build * 1000000 / hz () / FRAMES) " us, layout+reconcile " (reconcile * 1000000 / hz () / FRAMES) " us, client frame " (preparation * 1000000 / hz () / FRAMES) " us, frame through display acknowledgement " (elapsed * 1000000 / hz () / FRAMES) " us\n"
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
