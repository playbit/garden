-- North Beach is an illustration, with two sample high tides per UTC day.
-- Read the clock once per minute. The bars show the next eighteen hours.
fn main startup std.start.Grants = {
  use std.ui
  var grants = startup
  var w = ui.window (ref grants)
  loop {
    let now = walltime ()
    let minute = now / 60000000000 % 1440
    if ui.due () then {
      ui.frame (ref w) { face minute }
    } else select {
      recv w.inbox message => ui.handle (try message)
      until (monotime () + (60000000000 - now % 60000000000) * 1ns) => ui.again ()
    }
  }
}

fn caption -> str = "North Beach   ·   UTC"

fn next_high minute int -> int = {
  let high = 6 * 60 + 37
  (minute + 720 - (minute + 720 - high) % 720) % 1440
}

fn stamp minute int -> arr 5 byte = {
  let hour = minute / 60
  var t = arr 5 byte
  t[0] = digit (hour / 10)
  t[1] = digit (hour % 10)
  t[2] = 58
  t[3] = digit (minute % 60 / 10)
  t[4] = digit (minute % 10)
  t
}

fn face minute int = {
  use std.ui
  let black = u64 0x3C00210021002100
  let grey = u64 0x3C00320032003200
  let teal = u64 0x3C00339030D00000
  let next = next_high minute
  let width = ui.min 350 (ui.winw - 24)
  ui.box { w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, gap = (if ui.winh > 250 then 20 else 8), color = 0x3C003AB63AB63AB6 } {
    ui.label (caption ()) grey 12 false
    ui.label (stamp minute) black (if ui.winw >= 260 && ui.winh >= 180 then 66 else 36) false
    ui.box { row = true, gap = 5 } {
      ui.label "Next high tide at" black 15 false
      ui.label (stamp next) black 15 false
    }
    if width >= 100 && ui.winh >= 215 then ui.box { row = true, h = 48, gap = 2, across = ui.End } {
      for i in 0..50 {
        let _, level = std.math.sincos (std.math.PI * float (minute - next) / 360 + float i * 3 * std.math.PI / 50)
        ui.rect { w = (width + 2) / 50 - 2, h = 28 + int (19 * level), color = teal, radius = 2 }
      }
    }
    ui.label "Sample tides" grey 11 false
  }
}
