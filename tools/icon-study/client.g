-- Each asset is held for one connection. Capture the third frame again unchanged.
const BLACK u64 = 0x3C00000000000000
const WHITE u64 = 0x3C003C003C003C00
const BLUE u64 = 0x3C003B0035002800

fn ns t int -> int = t * 1000000000 / cpuHz ()

global blocked int
global work int
global hashes int

fn main startup std.start.Grants = {
  use std.ui
  var grants = startup
  var w = ui.window (ref grants)
  for stage in 0..3 {
    let start = cpuTicks ()
    ui.frame (ref w) {
      ui.box { color = WHITE, w = ui.FILL, h = ui.FILL, pad = 8, gap = 4 } {
        if stage == 0 then ui.text "Documents" BLACK else sheet ()
      }
    }
    let elapsed = cpuTicks () - start
    let count = ui.assets.len
    while ui.inflight { ui.handle (try recv w.inbox) }
    let total = cpuTicks () - start
    print "client " stage " " count " " (ns work) " " (ns hashes) " " (ns elapsed) " " (ns total) " " (ns blocked) "\n"
  }
  print "finished\n"
}

fn pair i int, label str, color u64 = {
  use std.ui
  ui.box { row = true, gap = 3, across = ui.Center } {
    draw i 16 color
    ui.text label color
  }
}

fn sheet = {
  use std.ui
  for row in 0..3 {
    ui.box { row = true, gap = 8 } {
      for col in 0..12 { draw (row * 12 + col) 16 BLACK }
    }
  }
  ui.box { row = true, gap = 12, padx = 1 } {
    pair 11 "Documents" BLACK
    pair 20 "Copy" BLACK
    pair 25 "Done" BLACK
    pair 7 "More" BLACK
  }
  ui.box { row = true, gap = 16, pad = 2, w = 296, color = BLACK } {
    pair 13 "File" WHITE
    pair 33 "Circle" WHITE
    pair 16 "Table" WHITE
    pair 28 "Lock" WHITE
  }
  ui.box { row = true, gap = 8 } {
    draw 11 64 BLACK
    draw 20 64 BLACK
    draw 19 64 BLACK
    draw 25 64 BLUE
  }
}
