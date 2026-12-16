-- This client uses the same lines and two Inter weights as tests.text_feed.
global hold bool
global facename arr 32 byte

fn main startup std.start.Grants, mode int, frames int, changed bool = {
  use std.ui std.scene
  var grants = startup
  var w = ui.window (ref grants)
  if mode != 0 then {
    let font = std.text.noto.FONT
    var asset = tests.fontobject.color font
    if changed then {
      let bytes = try map asset.object
      revision.apply bytes
      asset.desc.hash = sha256 bytes[0..font.len]
    }
    facename = ui.sendasset (clone w.out) asset
  }
  let regular = std.text.variation.coord 400
  let bold = std.text.variation.coord 650
  var samples = arr 80 Sample
  for f in 0..frames {
    let start = cpuTicks ()
    ui.frame (ref w) {
      ui.box ui.Box { row = true, w = ui.FILL, h = ui.FILL, pad = 16, gap = 24, color = tests.text_feed.PAPER } {
        for col in 0..2 {
          ui.box ui.Box { w = ui.FILL, gap = 4, clip = true } {
            ui.latin.line (if col == 0 then "Build activity" else "Test results") tests.text_feed.INK ui.NOWRAP bold
            ui.rect ui.Box { h = 6 }
            for row in 0..tests.text_feed.ROWS {
              let n = col * tests.text_feed.ROWS + row
              let text = tests.text_feed.entry f n
              var line = buffer 128 byte
              if mode == 0 || n >= 4 then push line 42 else if n == 3 then {
                let cp = if mode == 2 then 0x1F600 + f else 0x1F600
                push line 240
                push line (byte (128 + (cp / 4096) % 64))
                push line (byte (128 + (cp / 64) % 64))
                push line (byte (128 + cp % 64))
              } else {
                let code = (f + n) % 3
                let icon = if mode == 3 then (if code == 0 then "🙂" else if code == 1 then "👍🏽" else "❤️") else (if code == 0 then "🔮" else if code == 1 then "🇸🇪" else "🇪🇨")
                for b in icon { push line b }
              }
              push line 32
              for b in text { push line b }
              let strong = (n + f / 24) % 5 == 0
              ui.latin.line line (if strong then tests.text_feed.EMPHASIS else tests.text_feed.INK) ui.NOWRAP (if strong then bold else regular)
            }
          }
        }
      }
    }
    let sent = cpuTicks ()
    var composite = 0
    while ui.inflight {
      let m = try recv w.inbox
      if let k = scene.kind m then if k == scene.MsgFrame then composite = int (try decode scene.Frame m).composite
      ui.handle m
    }
    let acknowledged = cpuTicks ()
    assert composite > 0 && ui.dropped == 0 && ui.lost == 0
    var glyphs = 0
    for i in 0..ui.nout {
      if ui.outs[i].n.kind == scene.GlyphRun then glyphs = glyphs + ui.outs[i].len / scene.PLACEMENT
    }
    samples[f] = Sample { ui.buildticks, sent - start, composite / 1000, acknowledged - start, glyphs }
  }
  assert ui.latin.shapes == 2 + 48 * frames
  for i in 0..frames {
    let s = samples[i]
    print "frame " i " " (us s.build) " " (us s.client) " " s.composite " " (us s.ack) " " s.glyphs "\n"
  }
  if hold then {
    print "resident probe ready\n"
    loop { ui.handle (try recv w.inbox) }
  }
}

type Sample = rec build int, client int, composite int, ack int, glyphs int
fn us t int -> int = t * 1000000 / cpuHz ()
